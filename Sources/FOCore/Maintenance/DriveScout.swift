import Foundation

/// A folder on a connected disk that looks like unorganised media work.
public struct ScoutFinding: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public var path: String
    public var volume: String
    public var videos: Int
    public var audios: Int
    public var projects: Int
    public var photos: Int
    public var premiereProjects: Int
    public var bytes: Int64
    public var reason: String
    /// Best action: consolidate a Premiere project, or sort the folder.
    public var suggestsConsolidation: Bool { premiereProjects > 0 }
    public var name: String { (path as NSString).lastPathComponent }
}

/// Fast, read-only look at connected disks: walks a few levels, skips system and hidden folders,
/// stops after a time budget, and never opens file contents (names and sizes only).
public enum DriveScout {
    public struct Options: Sendable {
        public var maxDepth = 4
        public var timeBudget: TimeInterval = 10
        public var minMediaFiles = 6
        public var ignored: Set<String> = []
        /// A single folder read longer than this means the disk is not answering (bad sector, sleeping or failing disk).
        public var perFolderTimeout: TimeInterval = 8
        /// The first listing of a disk may wait for a sleeping hard drive to spin up.
        public var spinUpTimeout: TimeInterval = 20
        public init() {}
    }

    public struct Result: Sendable {
        public var findings: [ScoutFinding]
        public var unresponsive: [String]     // disks that stopped answering; skipped instead of freezing
    }

    /// Scans several disks in parallel; a stuck disk never blocks the others.
    public static func scanAll(_ volumes: [URL], structureNames: Set<String>, options: Options = Options()) -> Result {
        let lock = NSLock()
        var all: [ScoutFinding] = []; var stuck: [String] = []
        DispatchQueue.concurrentPerform(iterations: volumes.count) { i in
            var dead = false
            let f = scan(volume: volumes[i], structureNames: structureNames, options: options, stuck: &dead)
            lock.lock(); all += f; if dead { stuck.append(volumes[i].lastPathComponent) }; lock.unlock()
        }
        return Result(findings: all.sorted { $0.bytes > $1.bytes }, unresponsive: stuck.sorted())
    }

    /// Lists a folder on a worker thread; returns nil if the disk does not answer in time.
    /// (A blocked system call cannot be cancelled, so the worker is abandoned and the scan moves on.)
    static func list(_ dir: URL, timeout: TimeInterval) -> [URL]? {
        final class Box: @unchecked Sendable { var items: [URL]? }
        let box = Box(); let sem = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            box.items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .isPackageKey],
                                                                         options: [.skipsHiddenFiles])) ?? []
            sem.signal()
        }
        return sem.wait(timeout: .now() + timeout) == .success ? box.items : nil
    }

    static let skipNames: Set<String> = [".Trashes", ".Spotlight-V100", ".fseventsd", ".TemporaryItems", ".DocumentRevisions-V100", ".fileorganizer",
                                         "System", "Library", "Applications", "private", "usr", "bin", "sbin", "cores", "node_modules", ".git",
                                         "Backups.backupdb", "$RECYCLE.BIN", "System Volume Information"]
    /// Media-type words only: a project folder ("مشروع إعلان") must still be detected.
    static let categoryWords = ["فيديو", "الفديو", "صور", "صوت", "رندر", "موسيقى", "خام", "مخرجات",
                                "video", "photo", "image", "audio", "sound", "music", "render", "export", "footage", "raw", "clip"]
    static let videoExt: Set<String> = ["mp4", "mov", "m4v", "mxf", "mts", "m2ts", "avi", "mkv", "braw", "r3d"]
    static let audioExt: Set<String> = ["wav", "mp3", "aac", "m4a", "aif", "aiff", "flac"]
    static let projectExt: Set<String> = ["prproj", "aep", "drp", "fcpxml", "psd", "ai"]
    static let photoExt: Set<String> = ["jpg", "jpeg", "png", "heic", "arw", "cr2", "cr3", "nef", "dng", "tif", "tiff"]

    /// External disks currently mounted under /Volumes (the startup disk is not scanned).
    public static func connectedVolumes() -> [URL] {
        let keys: [URLResourceKey] = [.volumeIsBrowsableKey, .volumeIsRootFileSystemKey]
        return (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? [])
            .filter { u in
                let v = try? u.resourceValues(forKeys: Set(keys))
                return u.path.hasPrefix("/Volumes/") && v?.volumeIsRootFileSystem != true && v?.volumeIsBrowsable != false
            }
    }

    public static func scan(volume: URL, structureNames: Set<String>, options: Options = Options()) -> [ScoutFinding] {
        var dead = false
        return scan(volume: volume, structureNames: structureNames, options: options, stuck: &dead)
    }

    static func scan(volume: URL, structureNames: Set<String>, options: Options, stuck: inout Bool) -> [ScoutFinding] {
        let deadline = Date().addingTimeInterval(options.timeBudget)
        let fm = FileManager.default
        func norm(_ p: String) -> String { URL(fileURLWithPath: p).resolvingSymlinksInPath().standardizedFileURL.path.precomposedStringWithCanonicalMapping }
        let ignored = Set(options.ignored.map(norm))
        var out: [ScoutFinding] = []
        var queue: [(URL, Int)] = [(volume, 0)]
        while !queue.isEmpty, Date() < deadline {
            let (dir, depth) = queue.removeFirst()
            guard let items = list(dir, timeout: dir.path == volume.path ? options.spinUpTimeout : options.perFolderTimeout) else { stuck = true; break }   // disk not answering: stop this disk
            var v = 0, a = 0, p = 0, ph = 0, pr = 0
            var bytes: Int64 = 0
            var subdirs: [URL] = []
            var childNames = Set<String>()
            for u in items {
                let rv = try? u.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .isPackageKey])
                if rv?.isDirectory == true {
                    childNames.insert(u.lastPathComponent)
                    if rv?.isPackage == true || skipNames.contains(u.lastPathComponent) { continue }
                    subdirs.append(u); continue
                }
                let e = u.pathExtension.lowercased()
                if videoExt.contains(e) { v += 1 }
                else if audioExt.contains(e) { a += 1 }
                else if projectExt.contains(e) { p += 1; if e == "prproj" { pr += 1 } }
                else if photoExt.contains(e) { ph += 1 }
                else { continue }
                bytes += Int64(rv?.fileSize ?? 0)
            }
            // already organised: has our journal folder, or at least two of the structure's folder names
            let organised = fm.fileExists(atPath: dir.appendingPathComponent(".fileorganizer").path) || childNames.intersection(structureNames).count >= 2
            let media = v + a + ph
            let kinds = [v, a, p, ph].filter { $0 > 0 }.count
            // a folder whose name already states its type ("01 - الصور", "Render", "موسيقى") is organised by intent
            let lname = dir.lastPathComponent.lowercased()
            let categoryNamed = categoryWords.contains { lname.contains($0) }
            let messy = !organised && !categoryNamed && dir.path != volume.path && !ignored.contains(norm(dir.path)) &&
                ((pr > 0 && media >= 2) || (media >= options.minMediaFiles && kinds >= 2))
            if messy {
                var why: [String] = []
                if pr > 0 { why.append("مشروع Premiere مع ملفاته في مكان واحد") }
                if kinds >= 2 { why.append("أنواع مختلطة بلا مجلدات") }
                out.append(ScoutFinding(path: dir.path, volume: volume.lastPathComponent, videos: v, audios: a, projects: p, photos: ph,
                                        premiereProjects: pr, bytes: bytes, reason: why.joined(separator: "، ")))
                continue                                   // children are part of this finding
            }
            if organised || depth + 1 > options.maxDepth { continue }
            queue.append(contentsOf: subdirs.map { ($0, depth + 1) })
        }
        return out.sorted { $0.bytes > $1.bytes }
    }
}
