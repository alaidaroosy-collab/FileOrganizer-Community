import Foundation

/// Deep Duplicate & Backup Cleaner — the duplicate half.
///
/// Finds files on the system disk that have a byte-identical copy inside an approved project on an external disk, and
/// proves it with a full SHA-256 before anything is called safe. Names are never used as evidence.
/// A duplicate is `safeDuplicate` only when ALL of these hold: the primary (external) copy exists on a mounted disk,
/// the full SHA-256 matches, no project file points at the system copy, and the system copy is not app data.
public enum DeepVerdict: String, Codable, Sendable {
    case safeDuplicate = "SAFE_DUPLICATE"
    case verifyFirst = "VERIFY_FIRST"
    case protected = "PROTECTED"
    case reviewRequired = "REVIEW_REQUIRED"
}

public struct DeepCopy: Codable, Sendable, Hashable {
    public var path: String
    public var size: Int64
    public var inode: UInt64
    public var mtime: Double
    public var owner: String?            // application that owns the folder this copy sits in (Containers / Application Support …)
}

public struct DeepDuplicate: Codable, Sendable, Identifiable {
    public var id: String { copy.path }
    public var copy: DeepCopy
    public var verdict: DeepVerdict
    public var reason: String
    public var category: String          // dashboard bucket
    /// Set for app-owned copies the user allowed to be removed, but only through the Trash (never permanently).
    public var trashOnly: Bool?
}

public struct DeepGroup: Codable, Sendable, Identifiable {
    public var id: String { sha256 }
    public var sha256: String
    public var size: Int64
    public var primary: DeepCopy?        // the approved copy on an external disk (nil → no safe verdict is possible)
    public var duplicates: [DeepDuplicate]
    public var safeBytes: Int64 { duplicates.filter { $0.verdict == .safeDuplicate }.reduce(0) { $0 + $1.copy.size } }
}

public struct DeepScanOptions: Sendable {
    public var systemRoots: [URL]
    public var externalRoots: [URL]
    public var minSize: Int64 = 1_000_000
    public var home: String = NSHomeDirectory()
    /// Application data folders whose copies may be removed once an identical approved copy exists — Trash only.
    public var trashOnlyOwners: Set<String> = ["com.Ababe.UnzipAnyFile"]
    public var referencedPaths: Set<String> = []          // paths that project files point at (never deleted)
    public var cancel: (@Sendable () -> Bool)?
    public init(systemRoots: [URL], externalRoots: [URL]) { self.systemRoots = systemRoots; self.externalRoots = externalRoots }

    /// Where the macOS system disk keeps what the user works with, plus app data that holds large leftovers.
    public static func defaultSystemRoots(home: URL = URL(fileURLWithPath: NSHomeDirectory())) -> [URL] {
        ["Downloads", "Documents", "Desktop", "Movies", "Pictures", "Music",
         "Library/Caches", "Library/Application Support", "Library/Containers", "Library/Group Containers",
         "Library/Autosave Information", "Library/Application Support/Adobe/Common/Media Cache Files"].map { home.appendingPathComponent($0) }
    }
    /// Mounted, writable, non-installer external volumes: where approved project copies live.
    public static func defaultExternalRoots() -> [URL] {
        ExternalTrash.mountedVolumes().filter { v in
            var st = statfs(); guard statfs(v.path, &st) == 0 else { return false }
            return (st.f_flags & UInt32(MNT_RDONLY)) == 0 && !v.path.contains("Installer")
        }.map { URL(fileURLWithPath: $0.path) }
    }
}

public struct DeepProtectedPath: Codable, Sendable { public var path: String; public var reason: String }

public struct DeepScanReport: Codable, Sendable {
    public var groups: [DeepGroup] = []
    public var protectedPaths: [DeepProtectedPath] = []
    public var filesSeen = 0
    public var seconds = 0.0
    public var cancelled = false
    public var safeBytes: Int64 { groups.reduce(0) { $0 + $1.safeBytes } }
    /// Dashboard: bytes per bucket, only counting what could actually be recovered (SAFE_DUPLICATE).
    public var safeByCategory: [String: Int64] {
        var d: [String: Int64] = [:]
        for g in groups { for x in g.duplicates where x.verdict == .safeDuplicate { d[x.category, default: 0] += x.copy.size } }
        return d
    }
    public func count(_ v: DeepVerdict) -> Int { groups.reduce(0) { $0 + $1.duplicates.filter { $0.verdict == v }.count } }
}

public enum DeepScanner {
    static let skipDirNames: Set<String> = [".Trashes", ".Spotlight-V100", ".fseventsd", ".TemporaryItems", ".DocumentRevisions-V100", "node_modules", ".git", ".Trash"]

    /// Canonical absolute path (`/var` and `/private/var`, symlinked folders and Unicode forms all compare equal).
    public static func canon(_ path: String) -> String {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        let r = realpath(path, &buf).map { String(cString: $0) } ?? path
        return r.precomposedStringWithCanonicalMapping
    }

    /// A system-disk copy that lives inside a project working tree (a git repository, or Adobe's project folders) is part
    /// of that project, not a stray duplicate: it can be a fixture, a relative-linked asset, a build input.
    public static func projectContainer(of path: String) -> String? {
        if path.contains("/Documents/Adobe/") { return "داخل مجلد Adobe (مشاريع Premiere وAfter Effects)" }
        var dir = (path as NSString).deletingLastPathComponent
        for _ in 0..<20 {
            if FileManager.default.fileExists(atPath: dir + "/.git") { return "داخل مستودع git (ملف تابع لمشروع)" }
            let parent = (dir as NSString).deletingLastPathComponent
            if parent == dir || parent.isEmpty { break }
            dir = parent
        }
        return nil
    }

    /// Which application owns a path, when it sits inside app data. Used only to be careful, never to authorise.
    public static func owner(of path: String) -> String? {
        let comps = path.split(separator: "/").map(String.init)
        for (i, c) in comps.enumerated() where i + 1 < comps.count {
            switch c {
            case "Containers", "Group Containers": return comps[i + 1]
            case "Application Support": if i > 0, comps[i - 1] == "Library" { return comps[i + 1] }
            case "Caches": if i > 0, comps[i - 1] == "Library" { return comps[i + 1] }
            default: continue
            }
        }
        return nil
    }

    static func category(path: String, ext: String, home: String) -> String {
        if owner(of: path) != nil { return "Application Data" }
        let e = ext.lowercased()
        let media: Set<String> = ["mov", "mp4", "mxf", "m4v", "avi", "mkv", "wav", "aiff", "aif", "mp3", "psd", "psb", "tif", "tiff", "png", "jpg", "jpeg", "heic", "cr2", "cr3", "nef", "arw", "dng", "raf"]
        if path.hasPrefix(home + "/Downloads/") { return "Downloads Duplicates" }
        if media.contains(e) { return "Media Duplicates" }
        return "Other Duplicates"
    }

    struct Raw { var url: URL; var size: Int64; var inode: UInt64; var mtime: Double }

    static func walk(_ root: URL, minSize: Int64, wanted: ((Int64) -> Bool)?, protected: inout [DeepProtectedPath], seen: inout Int,
                     cancel: (() -> Bool)?, visit: (Raw) -> Void) {
        let fm = FileManager.default
        var errs: [DeepProtectedPath] = []
        guard let en = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .isPackageKey],
                                     options: [], errorHandler: { url, err in
            let ns = err as NSError
            if ns.code == NSFileReadNoPermissionError || (ns.domain == NSPOSIXErrorDomain && (ns.code == Int(EPERM) || ns.code == Int(EACCES))) {
                errs.append(DeepProtectedPath(path: url.path, reason: "macOS لم يسمح بالفحص (يحتاج صلاحية الوصول الكامل للقرص)"))
            }
            return true
        }) else {
            if !fm.fileExists(atPath: root.path) { return }
            protected.append(DeepProtectedPath(path: root.path, reason: "تعذّر فتح المجلد")); return
        }
        for case let u as URL in en {
            if cancel?() == true { break }
            let name = u.lastPathComponent
            if name.hasPrefix("._") { continue }
            if skipDirNames.contains(name) { en.skipDescendants(); continue }
            guard let rv = try? u.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]), rv.isSymbolicLink != true, rv.isRegularFile == true else { continue }
            seen += 1
            let size = Int64(rv.fileSize ?? 0)
            guard size >= minSize, wanted?(size) ?? true else { continue }
            var st = stat(); guard lstat(u.path, &st) == 0 else { continue }
            visit(Raw(url: u, size: size, inode: UInt64(st.st_ino), mtime: Double(st.st_mtimespec.tv_sec)))
        }
        protected += errs
    }

    public static func scan(_ o: DeepScanOptions, progress: ((String) -> Void)? = nil) -> DeepScanReport {
        var rep = DeepScanReport(); let t0 = Date()
        let home = DeepScanner.canon(o.home)
        let fm = FileManager.default
        // 1) every large file on the system side, indexed by size
        var sys: [Int64: [Raw]] = [:]
        for r0 in o.systemRoots where fm.fileExists(atPath: r0.path) {
            let r = URL(fileURLWithPath: canon(r0.path)); progress?("فحص \(r.path)")
            walk(r, minSize: o.minSize, wanted: nil, protected: &rep.protectedPaths, seen: &rep.filesSeen, cancel: o.cancel) { sys[$0.size, default: []].append($0) }
        }
        // 2) external files, but only those whose size equals some system file (cheap and exact)
        var ext: [Int64: [Raw]] = [:]
        var dummy = 0
        for r0 in o.externalRoots where fm.fileExists(atPath: r0.path) {
            let r = URL(fileURLWithPath: canon(r0.path)); progress?("فحص \(r.path)")
            walk(r, minSize: o.minSize, wanted: { sys[$0] != nil }, protected: &rep.protectedPaths, seen: &dummy, cancel: o.cancel) { ext[$0.size, default: []].append($0) }
        }
        rep.cancelled = o.cancel?() == true
        // 3) hash only sizes that can matter: a system file with an external twin, or two system files of equal size
        var bySha: [String: (size: Int64, sys: [Raw], ext: [Raw])] = [:]
        for (size, sysFiles) in sys {
            let extFiles = ext[size] ?? []
            guard !extFiles.isEmpty || sysFiles.count > 1 else { continue }
            var quick: [String: (sys: [Raw], ext: [Raw])] = [:]
            for f in sysFiles { if let q = try? Hasher.quickSignature(of: f.url, size: size) { quick[q, default: ([], [])].sys.append(f) } }
            for f in extFiles { if let q = try? Hasher.quickSignature(of: f.url, size: size) { quick[q, default: ([], [])].ext.append(f) } }
            for (_, g) in quick where (g.sys.count + g.ext.count) > 1 && !g.sys.isEmpty {
                if o.cancel?() == true { rep.cancelled = true; break }
                for f in g.sys { if let h = try? Hasher.sha256(of: f.url) { bySha[h, default: (size, [], [])].sys.append(f) } }
                for f in g.ext { if let h = try? Hasher.sha256(of: f.url) { bySha[h, default: (size, [], [])].ext.append(f) } }
            }
        }
        // 4) verdicts
        let refs = Set(o.referencedPaths.map { canon($0) })
        func copy(_ r: Raw) -> DeepCopy { DeepCopy(path: r.url.path, size: r.size, inode: r.inode, mtime: r.mtime, owner: owner(of: r.url.path)) }
        for (sha, g) in bySha {
            guard !g.sys.isEmpty, (g.sys.count + g.ext.count) > 1 else { continue }
            let primary = g.ext.min { $0.url.path.count < $1.url.path.count }
            var dups: [DeepDuplicate] = []
            let sortedSys = g.sys.sorted { $0.url.path < $1.url.path }
            for (i, f) in sortedSys.enumerated() {
                let c = copy(f); let cat = category(path: f.url.path, ext: f.url.pathExtension, home: home)
                var verdict: DeepVerdict, reason: String, trashOnly = false
                if refs.contains(f.url.path) { verdict = .protected; reason = "ملف مشروع يشير إلى هذه النسخة بالذات" }
                else if let p = primary {
                    if p.inode == f.inode && p.url.path == f.url.path { continue }
                    if let why = projectContainer(of: f.url.path) { verdict = .verifyFirst; reason = why }
                    else if let owner = c.owner, o.trashOnlyOwners.contains(owner) { verdict = .safeDuplicate; reason = "ملف فك ضغط مؤقت في «\(owner)» وله نسخة مطابقة معتمدة — إلى السلة فقط"; trashOnly = true }
                    else if let owner = c.owner { verdict = .verifyFirst; reason = "داخل بيانات التطبيق «\(owner)»: قد يعتمد عليها" }
                    else { verdict = .safeDuplicate; reason = "SHA-256 مطابق للنسخة المعتمدة على القرص الخارجي" }
                } else if i == 0 { continue }                                                   // keep one system copy as the original
                else { verdict = .reviewRequired; reason = "نسخ مكررة على قرص النظام بدون نسخة معتمدة خارجه" }
                dups.append(DeepDuplicate(copy: c, verdict: verdict, reason: reason, category: cat, trashOnly: trashOnly ? true : nil))
            }
            if !dups.isEmpty { rep.groups.append(DeepGroup(sha256: sha, size: g.size, primary: primary.map(copy), duplicates: dups)) }
        }
        rep.groups.sort { $0.size * Int64($0.duplicates.count) > $1.size * Int64($1.duplicates.count) }
        rep.seconds = Date().timeIntervalSince(t0)
        return rep
    }

    /// Media paths referenced by the Premiere projects found in `roots` — those files must never be removed.
    public static func projectReferences(in roots: [URL], cancel: (() -> Bool)? = nil) -> Set<String> {
        var out = Set<String>()
        for r in roots {
            guard let en = FileManager.default.enumerator(at: r, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for case let u as URL in en {
                if cancel?() == true { return out }
                if skipDirNames.contains(u.lastPathComponent) { en.skipDescendants(); continue }
                guard u.pathExtension.lowercased() == "prproj", let info = try? PremiereProject.analyze(url: u) else { continue }
                for m in info.media { for p in [m.actualPath, m.filePath] { if let p, !p.isEmpty { out.insert(p) } } }
            }
        }
        return out
    }
}

/// Real free space of the disk holding `path` (not a sum of file sizes): used for "Actually Recovered".
public enum FreeSpace {
    public static func available(at path: String = NSHomeDirectory()) -> Int64 {
        var s = statfs(); guard statfs(path, &s) == 0 else { return 0 }
        return Int64(s.f_bavail) * Int64(s.f_bsize)
    }
}
