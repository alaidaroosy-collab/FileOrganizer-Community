import Foundation

/// Reliable trash emptying for internal and external disks (exFAT / FAT / NTFS / APFS), on any Mac.
///
/// Why Finder's "Empty Trash" fails on such disks, and what this does about it:
///  * it stops at the first error → every error is isolated, logged, and the rest continues;
///  * `._*` AppleDouble files left without their main file are "in use" for Finder → deleted like any file;
///  * immutable flags / read-only folders → cleared for that one item, then retried;
///  * tens of thousands of small files make a single pass crawl → fd-relative `unlinkat`, no path re-resolving;
///  * directory entries that are listed but can never be opened by name (corrupt exFAT names) → reported as
///    `unreachable`, which means the disk needs `fsck_exfat` (see `repairCommand`).
/// It can only ever touch the contents of `~/.Trash` or `<volume>/.Trashes/<uid>`; it never follows symlinks
/// and never crosses into another mounted volume.
public enum TrashPurger {
    public struct Target: Identifiable, Sendable, Equatable {
        public var id: String { path }
        public var path: String          // the trash folder itself
        public var volume: String        // mount point ("/" for the home trash)
        public var isExternal: Bool
    }

    public struct Item: Identifiable, Sendable {
        public var id: String { name }
        public var name: String
        public var files: Int            // real files (AppleDouble `._` counted separately)
        public var appleDouble: Int
        public var folders: Int
        public var bytes: Int64
        public var onlyMetadata: Bool    // nothing but `._` files → an empty husk
    }

    public struct Failure: Sendable { public var path: String; public var code: Int32 }

    public struct Report: Sendable {
        public var removedFiles = 0
        public var removedFolders = 0
        public var bytesFreed: Int64 = 0
        public var failures: [Failure] = []
        public var unreachable: [String] = []   // listed by the disk but cannot be opened by name
        public var remaining = 0                // entries still in the trash folder afterwards
        public var seconds = 0.0
        public var cancelled = false
        public var needsFullDiskAccess: Bool { failures.contains { $0.code == EPERM && $0.path.contains("/.Trash") } && removedFiles + removedFolders == 0 }
        public var needsDiskRepair: Bool { !unreachable.isEmpty }
        public var isEmpty: Bool { remaining == 0 && failures.isEmpty && unreachable.isEmpty }
    }

    /// Tests only (reachable through `@testable`): lets the safety check accept a throw-away folder.
    nonisolated(unsafe) static var testSandboxRoot: String?

    // MARK: targets

    public static func targets() -> [Target] {
        var out: [Target] = []
        let home = NSHomeDirectory() + "/.Trash"
        if FileManager.default.fileExists(atPath: home) { out.append(Target(path: home, volume: "/", isExternal: false)) }
        let uid = getuid()
        for v in ExternalTrash.mountedVolumes() {
            let t = v.path + "/.Trashes/\(uid)"
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: t, isDirectory: &isDir), isDir.boolValue {
                out.append(Target(path: t, volume: v.path, isExternal: true))
            }
        }
        return out
    }

    /// The only shapes this code will ever delete inside: `~/.Trash` and `/Volumes/<x>/.Trashes/<uid>`.
    public static func isSafeTarget(_ path: String) -> Bool {
        let p = (path as NSString).standardizingPath
        if let root = testSandboxRoot, p.hasPrefix(root + "/"), p.hasSuffix("/.Trashes/\(getuid())") || p.hasSuffix("/.Trash") { return true }
        if p == NSHomeDirectory() + "/.Trash" { return true }
        let comps = p.split(separator: "/").map(String.init)
        guard comps.count == 4, comps[0] == "Volumes", comps[2] == ".Trashes", comps[3] == String(getuid()) else { return false }
        return !comps[1].isEmpty && comps[1] != "." && comps[1] != ".."
    }

    // MARK: inventory (read-only)

    public static func inventory(_ t: Target) -> [Item] {
        guard isSafeTarget(t.path) else { return [] }
        let rootFD = open(t.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard rootFD >= 0 else { return [] }
        defer { close(rootFD) }
        var rootStat = stat(); fstat(rootFD, &rootStat)
        let names = listNames(rootFD).filter { $0 != ".DS_Store" }
        var items: [Item] = []
        for n in names.sorted() where !n.hasPrefix("._") || !names.contains(String(n.dropFirst(2))) {
            var it = Item(name: n, files: 0, appleDouble: 0, folders: 0, bytes: 0, onlyMetadata: false)
            var st = stat()
            if fstatat(rootFD, n, &st, AT_SYMLINK_NOFOLLOW) == 0 {
                if (st.st_mode & S_IFMT) == S_IFDIR {
                    it.folders = 1
                    let fd = openat(rootFD, n, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                    if fd >= 0 { countTree(fd, dev: rootStat.st_dev, into: &it, depth: 0); close(fd) }
                } else if n.hasPrefix("._") { it.appleDouble = 1 }
                else { it.files = 1; it.bytes = Int64(st.st_size) }
            }
            it.onlyMetadata = it.files == 0
            items.append(it)
        }
        return items
    }

    private static func countTree(_ fd: Int32, dev: dev_t, into it: inout Item, depth: Int) {
        guard depth < 256 else { return }
        for n in listNames(fd) {
            var st = stat()
            guard fstatat(fd, n, &st, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            if (st.st_mode & S_IFMT) == S_IFDIR {
                guard st.st_dev == dev else { continue }
                it.folders += 1
                let c = openat(fd, n, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                if c >= 0 { countTree(c, dev: dev, into: &it, depth: depth + 1); close(c) }
            } else if n.hasPrefix("._") { it.appleDouble += 1 }
            else { it.files += 1; it.bytes += Int64(st.st_size) }
        }
    }

    // MARK: purge

    /// Permanently deletes what is inside `target`. `only` limits it to those top-level names (used when the app
    /// empties just what it put there itself). `dryRun` counts without deleting.
    public static func purge(_ target: Target, only: Set<String>? = nil, dryRun: Bool = false,
                             isCancelled: @escaping () -> Bool = { false },
                             progress: ((Report, String) -> Void)? = nil) -> Report {
        var rep = Report()
        let t0 = Date()
        guard isSafeTarget(target.path) else { rep.failures.append(Failure(path: target.path, code: EINVAL)); return rep }
        let rootFD = open(target.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard rootFD >= 0 else { rep.failures.append(Failure(path: target.path, code: errno)); return rep }
        defer { close(rootFD) }
        var rootStat = stat()
        fstat(rootFD, &rootStat)

        var ctx = Ctx(dev: rootStat.st_dev, dryRun: dryRun, isCancelled: isCancelled, progress: progress)
        for name in listNames(rootFD) {
            if let only, !only.contains(name) { continue }
            if isCancelled() { rep.cancelled = true; break }
            ctx.current = name
            removeEntry(dirFD: rootFD, name: name, displayPath: target.path + "/" + name, depth: 0, rep: &rep, ctx: &ctx)
        }
        // what is left at the top level (ignoring Finder's own .DS_Store)
        let left = listNames(rootFD).filter { $0 != ".DS_Store" && (only == nil || only!.contains($0)) }
        rep.remaining = dryRun ? 0 : left.count
        rep.seconds = Date().timeIntervalSince(t0)
        return rep
    }

    private struct Ctx {
        var dev: dev_t
        var dryRun: Bool
        var isCancelled: () -> Bool
        var progress: ((Report, String) -> Void)?
        var current = ""
        var tick = 0
    }

    private static func listNames(_ fd: Int32) -> [String] {
        let dupFD = dup(fd)
        guard dupFD >= 0, let d = fdopendir(dupFD) else { return [] }
        defer { closedir(d) }
        rewinddir(d)
        var out: [String] = []
        while let e = readdir(d) {
            let name = withUnsafePointer(to: &e.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { String(cString: $0) } }
            if name != "." && name != ".." { out.append(name) }
        }
        return out
    }

    /// Removes one entry (file, symlink or folder with everything inside). Post-order, fd-relative, error-isolated.
    private static func removeEntry(dirFD: Int32, name: String, displayPath: String, depth: Int, rep: inout Report, ctx: inout Ctx) {
        if ctx.isCancelled() { rep.cancelled = true; return }
        var st = stat()
        if fstatat(dirFD, name, &st, AT_SYMLINK_NOFOLLOW) != 0 {
            // listed by the disk but cannot be looked up by name → corrupt directory entry
            if errno == ENOENT || errno == EILSEQ || errno == EINVAL { rep.unreachable.append(displayPath) }
            else { rep.failures.append(Failure(path: displayPath, code: errno)) }
            return
        }
        let isDir = (st.st_mode & S_IFMT) == S_IFDIR
        if isDir {
            guard st.st_dev == ctx.dev else { rep.failures.append(Failure(path: displayPath, code: EXDEV)); return }   // another volume mounted inside
            guard depth < 256 else { rep.failures.append(Failure(path: displayPath, code: ELOOP)); return }
            var fd = openat(dirFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            if fd < 0, errno == EACCES || errno == EPERM {
                _ = fchmodat(dirFD, name, 0o700, 0); fd = openat(dirFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            }
            if fd < 0 { rep.failures.append(Failure(path: displayPath, code: errno)); return }
            var ds = stat()
            if fstat(fd, &ds) == 0, ds.st_mode & 0o700 != 0o700 { _ = fchmod(fd, (ds.st_mode & 0o7777) | 0o700) }   // read-only folder: its content could not be removed
            for child in listNames(fd) {
                removeEntry(dirFD: fd, name: child, displayPath: displayPath + "/" + child, depth: depth + 1, rep: &rep, ctx: &ctx)
                if rep.cancelled { break }
            }
            close(fd)
            if rep.cancelled { return }
        }
        if ctx.dryRun {
            if isDir { rep.removedFolders += 1 } else { rep.removedFiles += 1; rep.bytesFreed += Int64(st.st_size) }
            return
        }
        var rc = unlinkat(dirFD, name, isDir ? AT_REMOVEDIR : 0)
        if rc != 0, [EPERM, EACCES, EBUSY, ENOTEMPTY].contains(errno) {
            clearProtection(dirFD: dirFD, name: name, isDir: isDir)
            rc = unlinkat(dirFD, name, isDir ? AT_REMOVEDIR : 0)
            if rc != 0, errno == EBUSY { usleep(200_000); rc = unlinkat(dirFD, name, isDir ? AT_REMOVEDIR : 0) }
        }
        if rc == 0 {
            if isDir { rep.removedFolders += 1 } else { rep.removedFiles += 1; rep.bytesFreed += Int64(st.st_size) }
            ctx.tick += 1
            if ctx.tick % 250 == 0 { ctx.progress?(rep, ctx.current) }
        } else if errno == ENOENT {
            rep.unreachable.append(displayPath)
        } else {
            rep.failures.append(Failure(path: displayPath, code: errno))
        }
    }

    /// Clears the "locked" flag and makes the item writable — only for this one item, only right before deleting it.
    private static func clearProtection(dirFD: Int32, name: String, isDir: Bool) {
        let fd = openat(dirFD, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | (isDir ? O_DIRECTORY : 0))
        guard fd >= 0 else { return }
        defer { close(fd) }
        var st = stat()
        if fstat(fd, &st) == 0 {
            let locked = UInt32(UF_IMMUTABLE | UF_APPEND)
            if st.st_flags & locked != 0 { _ = fchflags(fd, st.st_flags & ~locked) }
            if isDir { _ = fchmod(fd, 0o700) }
        }
    }

    // MARK: disk repair (only for corrupt entries)

    /// The exact steps for a disk that has unreachable entries. The app runs them only after the user confirms and
    /// enters the password in the macOS window; `diskutil` unmounts the disk first, so nothing may be using it.
    public static func repairCommand(volume: String) -> String? {
        guard volume.hasPrefix("/Volumes/"), let v = ExternalTrash.mountedVolumes().first(where: { $0.path == volume }),
              ["exfat", "msdos"].contains(v.fs.lowercased()) else { return nil }
        var s = statfs()
        guard statfs(volume, &s) == 0 else { return nil }
        let dev = withUnsafePointer(to: &s.f_mntfromname) { $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) } }
        guard dev.hasPrefix("/dev/disk") else { return nil }
        let fsck = v.fs.lowercased() == "exfat" ? "/sbin/fsck_exfat" : "/sbin/fsck_msdos"
        return "/usr/sbin/diskutil unmount '\(volume.replacingOccurrences(of: "'", with: "'\\''"))' && \(fsck) -y \(dev); /usr/sbin/diskutil mount \(dev)"
    }
}
