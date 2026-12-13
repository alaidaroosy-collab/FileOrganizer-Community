import Foundation

public struct DeepDeleteRecord: Codable, Sendable {
    public var at: Date
    public var path: String
    public var size: Int64
    public var sha256: String
    public var verdict: String
    public var reason: String
    public var primaryPath: String?
    public var policy: String
    public var result: String            // deleted | trashed | quarantined | refused: <why>
}

/// Removes SAFE_DUPLICATE copies from the system disk. Nothing is trusted from the scan: every item is re-proved at the
/// moment of removal, and every outcome (including refusals) is written to a permanent, append-only log.
public enum DeepExecutor {
    public struct Outcome: Sendable {
        public var removed = 0
        public var bytesRemoved: Int64 = 0
        public var refused: [(path: String, reason: String)] = []
        public var freeBefore: Int64 = 0
        public var freeAfter: Int64 = 0
        public var actuallyRecovered: Int64 { max(0, freeAfter - freeBefore) }
    }

    public static var defaultLogURL: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FileOrganizer/Logs")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("deep-cleanup.jsonl")
    }

    /// The primary copy must sit on a disk that is mounted right now.
    public static func volumeMounted(for path: String) -> Bool {
        guard path.hasPrefix("/Volumes/") else { return true }
        let comps = path.split(separator: "/")
        guard comps.count >= 2 else { return false }
        let mount = "/Volumes/" + comps[1]
        return ExternalTrash.mountedVolumes().contains { $0.path == mount }
    }

    static func regular(_ path: String) -> (dev: Int32, ino: UInt64, size: Int64)? {
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        return (st.st_dev, UInt64(st.st_ino), Int64(st.st_size))
    }

    static func append(_ r: DeepDeleteRecord, to log: URL) {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        guard var data = try? enc.encode(r) else { return }
        data.append(0x0A)
        if !FileManager.default.fileExists(atPath: log.path) { FileManager.default.createFile(atPath: log.path, contents: nil) }
        guard let h = try? FileHandle(forWritingTo: log) else { return }
        defer { try? h.close() }
        _ = try? h.seekToEnd(); try? h.write(contentsOf: data); try? h.synchronize()
    }

    /// `allowedRoots`: the only folders this run may delete from (the system roots that were scanned).
    public static func clean(groups: [DeepGroup], policy: DeletionPolicy, reviewFolder: URL? = nil, allowedRoots: [URL],
                             referencedPaths: Set<String>, log: URL = defaultLogURL,
                             trashOnlyOwners: Set<String> = ["com.Ababe.UnzipAnyFile"],
                             isMounted: (String) -> Bool = volumeMounted(for:),
                             trasher: ((URL) throws -> Void)? = nil, now: () -> Date = Date.init) -> Outcome {
        var out = Outcome(); out.freeBefore = FreeSpace.available()
        let fm = FileManager.default
        let refs = Set(referencedPaths.map { DeepScanner.canon($0) })
        let roots = allowedRoots.map { DeepScanner.canon($0.path) + "/" }
        for g in groups {
            for d in g.duplicates where d.verdict == .safeDuplicate {
                let path = DeepScanner.canon(d.copy.path)
                func refuse(_ why: String) {
                    out.refused.append((path, why))
                    append(.init(at: now(), path: path, size: d.copy.size, sha256: g.sha256, verdict: d.verdict.rawValue, reason: d.reason, primaryPath: g.primary?.path, policy: policy.rawValue, result: "refused: " + why), to: log)
                }
                guard let primary = g.primary else { refuse("لا توجد نسخة معتمدة"); continue }
                guard roots.contains(where: { path.hasPrefix($0) }) else { refuse("خارج المجلدات المسموح بالحذف منها"); continue }
                guard isMounted(primary.path) else { refuse("القرص الخارجي غير متصل"); continue }
                guard let p = regular(primary.path) else { refuse("النسخة المعتمدة غير موجودة"); continue }
                guard let c = regular(path) else { refuse("الملف لم يعد موجوداً أو ليس ملفاً عادياً"); continue }
                if p.dev == c.dev && p.ino == c.ino { refuse("النسختان رابط صلب لنفس الملف: حذف إحداهما لا يوفّر شيئاً"); continue }
                guard p.size == g.size, c.size == g.size else { refuse("تغيّر الحجم منذ الفحص"); continue }
                if refs.contains(path) { refuse("مشروع يشير إلى هذه النسخة"); continue }
                let owner = DeepScanner.owner(of: path)
                let appCopyAllowed = d.trashOnly == true && owner.map { trashOnlyOwners.contains($0) } == true
                if owner != nil && !appCopyAllowed { refuse("داخل بيانات تطبيق"); continue }
                // app-owned copies may only ever go to the Trash, whatever policy was asked for
                let effective: DeletionPolicy = appCopyAllowed ? .trash : policy
                if let why = DeepScanner.projectContainer(of: path) { refuse(why); continue }
                guard let hp = try? Hasher.sha256(of: URL(fileURLWithPath: primary.path)), hp == g.sha256 else { refuse("SHA-256 للنسخة المعتمدة لا يطابق"); continue }
                guard let hc = try? Hasher.sha256(of: URL(fileURLWithPath: path)), hc == g.sha256 else { refuse("SHA-256 للنسخة المراد حذفها لا يطابق (تغيّرت)"); continue }
                // proved. act per the user's chosen policy.
                var result = ""
                do {
                    switch effective {
                    case .delete: try fm.removeItem(atPath: path); result = "deleted"
                    case .trash:
                        if let t = trasher { try t(URL(fileURLWithPath: path)) } else { try fm.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil) }
                        result = "trashed"
                    case .quarantine:
                        guard let rf = reviewFolder else { refuse("لم يُحدَّد مجلد المراجعة"); continue }
                        try fm.createDirectory(at: rf, withIntermediateDirectories: true)
                        var dest = rf.appendingPathComponent((path as NSString).lastPathComponent); var i = 2
                        while fm.fileExists(atPath: dest.path) { dest = rf.appendingPathComponent("\(i) - " + (path as NSString).lastPathComponent); i += 1 }
                        try fm.moveItem(atPath: path, toPath: dest.path); result = "quarantined → " + dest.path
                    }
                } catch { refuse("فشل التنفيذ: \(error.localizedDescription)"); continue }
                // the approved copy must still be there after the removal
                if regular(primary.path) == nil { result += " ⚠︎ النسخة المعتمدة اختفت بعد التنفيذ" }
                out.removed += 1; out.bytesRemoved += d.copy.size
                append(.init(at: now(), path: path, size: d.copy.size, sha256: g.sha256, verdict: d.verdict.rawValue, reason: d.reason, primaryPath: primary.path, policy: effective.rawValue, result: result), to: log)
            }
        }
        out.freeAfter = FreeSpace.available()
        return out
    }
}
