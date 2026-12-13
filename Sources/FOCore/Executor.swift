import Foundation

public struct JournalHeader: Codable, Sendable {
    public var tool = "FileOrganizer"
    public var version = 1
    public var startedAt: Date
    public var rootPath: String
    public var reviewPath: String
}

public struct JournalEntry: Codable, Sendable {
    public enum Kind: String, Codable, Sendable { case move, quarantine, trash, delete, mkdir, rmdir }
    public var seq: Int
    public var kind: Kind
    /// Paths relative to root (`from`) and to root/review (`to`) according to kind; mkdir/rmdir use root-relative `from`.
    public var from: String
    public var to: String
    public var toIsReview: Bool
    public var size: Int64
    public var trashedTo: String?
    public var time: Date
}

public struct SnapshotCount: Codable, Sendable, Equatable {
    public var files: Int
    public var bytes: Int64
    public var byExt: [String: Int]
}

public struct VerificationReport: Codable, Sendable {
    public var ok: Bool
    public var before: SnapshotCount
    public var after: SnapshotCount
    public var problems: [String]
}

public struct ApplyResult: Sendable {
    public var applied: Int
    public var failed: [String]
    public var journalDir: URL?
    public var verification: VerificationReport?
    public var cancelled: Bool
    public var space: SpaceReport? = nil
}

public enum ExecutorError: Error, LocalizedError {
    case preflight([String])
    public var errorDescription: String? {
        if case .preflight(let p) = self { return "فشل الفحص قبل التنفيذ (\(p.count) مشكلة): " + p.prefix(5).joined(separator: " | ") }
        return nil
    }
}

public final class Executor {
    public let root: URL
    public let reviewRoot: URL
    private let fm = FileManager.default
    private let junkNames: Set<String>

    public init(root: URL, reviewRoot: URL, junkNames: Set<String> = [".DS_Store", "Thumbs.db", "desktop.ini"]) {
        self.root = root; self.reviewRoot = reviewRoot; self.junkNames = junkNames
    }

    // MARK: preflight

    /// Read-only checks. Anything reported here blocks `apply`.
    public func preflight(plan: Plan) -> [String] {
        var problems: [String] = []
        var isDir: ObjCBool = false
        if !fm.fileExists(atPath: root.path, isDirectory: &isDir) || !isDir.boolValue { return ["مجلد العمل غير موجود: \(root.path)"] }
        if !fm.isWritableFile(atPath: root.path) { problems.append("لا صلاحية كتابة على مجلد العمل") }
        let reviewParent = reviewRoot.deletingLastPathComponent()
        if !fm.fileExists(atPath: reviewParent.path) { problems.append("مجلد المراجعة الأب غير موجود: \(reviewParent.path)") }
        if let a = volumeID(root), let b = volumeID(reviewParent), a != b { problems.append("مجلد المراجعة على قرص مختلف: النقل بين الأقراص غير مسموح (لا ننسخ ولا نحذف)") }

        var dests = Set<String>()
        var sources = Set<String>()
        for op in plan.operations where op.enabled {
            let src = root.appendingPathComponent(op.source)
            var st = stat()
            if lstat(src.path, &st) != 0 { problems.append("المصدر غير موجود: \(op.source)"); continue }
            if (st.st_mode & S_IFMT) != S_IFREG { problems.append("المصدر ليس ملفاً عادياً: \(op.source)"); continue }
            if Int64(st.st_size) != op.size { problems.append("حجم المصدر تغيّر منذ الفحص: \(op.source)") }
            sources.insert(op.source.lowerNFC)
            if op.kind == .trash || op.kind == .delete { continue }
            let dest = destinationURL(op)
            let key = (op.kind == .quarantine ? "R:" : "W:") + op.destination.lowerNFC
            if !dests.insert(key).inserted { problems.append("وجهتان متطابقتان: \(op.destination)") }
            if fm.fileExists(atPath: dest.path), !sources.contains(op.destination.lowerNFC), op.source.lowerNFC != op.destination.lowerNFC {
                problems.append("الوجهة موجودة مسبقاً (لن يُكتب فوقها): \(op.destination)")
            }
            if op.destination.utf8.split(separator: 47).contains(where: { $0.count > 255 }) { problems.append("اسم أطول من 255 بايت: \(op.destination)") }
        }
        return problems
    }

    // MARK: apply

    public func apply(plan: Plan, store: ProjectStore, progress: ((Int, Int) -> Void)? = nil, cancel: (() -> Bool)? = nil) throws -> ApplyResult {
        let problems = preflight(plan: plan)
        if !problems.isEmpty { throw ExecutorError.preflight(problems) }

        let stamp = DateFormatter.stamp.string(from: Date())
        let jdir = store.journalsDir.appendingPathComponent(stamp, isDirectory: true)
        try fm.createDirectory(at: jdir, withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(plan).write(to: jdir.appendingPathComponent("plan.json"))
        let header = JournalHeader(startedAt: Date(), rootPath: root.path, reviewPath: reviewRoot.path)
        try enc.encode(header).write(to: jdir.appendingPathComponent("header.json"))
        let logURL = jdir.appendingPathComponent("journal.jsonl")
        fm.createFile(atPath: logURL.path, contents: nil)
        let log = try FileHandle(forWritingTo: logURL)
        defer { try? log.close() }
        let line = JSONEncoder(); line.dateEncodingStrategy = .iso8601
        var seq = 0
        func write(_ e: JournalEntry) throws {
            var d = try line.encode(e); d.append(0x0A)
            try log.write(contentsOf: d)
            try log.synchronize()
        }

        let before = snapshot()
        let freeBefore = SpaceReport.free(at: root)
        let ops = plan.operations.filter { $0.enabled }
        var applied = 0, failed: [String] = []
        var cancelled = false
        var madeDirs = Set<String>()

        func ensureDir(_ url: URL, base: URL, isReview: Bool) throws {
            // create missing parents one by one so each created folder is journaled (and undoable)
            var chain: [URL] = []
            var cur = url
            while !fm.fileExists(atPath: cur.path) && cur.path.count > base.path.count { chain.append(cur); cur.deleteLastPathComponent() }
            for d in chain.reversed() {
                try fm.createDirectory(at: d, withIntermediateDirectories: false)
                seq += 1
                let rel = relative(d, to: base)
                try write(JournalEntry(seq: seq, kind: .mkdir, from: rel, to: "", toIsReview: isReview, size: 0, trashedTo: nil, time: Date()))
                madeDirs.insert(d.path)
            }
        }
        for f in plan.foldersToCreate {
            let u = root.appendingPathComponent(f)
            if !fm.fileExists(atPath: u.path) { try? ensureDir(u, base: root, isReview: false) }
        }

        for (i, op) in ops.enumerated() {
            if cancel?() == true { cancelled = true; break }
            progress?(i, ops.count)
            let src = root.appendingPathComponent(op.source)
            do {
                switch op.kind {
                case .move, .quarantine:
                    let isReview = op.kind == .quarantine
                    let dest = destinationURL(op)
                    if src.path.lowerNFC == dest.path.lowerNFC && src.path == dest.path { continue }
                    try ensureDir(dest.deletingLastPathComponent(), base: isReview ? reviewRoot.deletingLastPathComponent() : root, isReview: isReview)
                    if fm.fileExists(atPath: dest.path) && src.path.lowerNFC != dest.path.lowerNFC { throw NSError(domain: "Sorter", code: 1, userInfo: [NSLocalizedDescriptionKey: "الوجهة موجودة"]) }
                    if src.path.lowerNFC == dest.path.lowerNFC {
                        // case-only / normalisation-only rename: go through a temp name
                        let tmp = src.deletingLastPathComponent().appendingPathComponent(".sorter-tmp-\(UUID().uuidString)")
                        try fm.moveItem(at: src, to: tmp); try fm.moveItem(at: tmp, to: dest)
                    } else {
                        try fm.moveItem(at: src, to: dest)
                    }
                    seq += 1
                    try write(JournalEntry(seq: seq, kind: isReview ? .quarantine : .move, from: op.source, to: op.destination, toIsReview: isReview, size: op.size, trashedTo: nil, time: Date()))
                case .delete:
                    // journal first: if we crash right after, the log still says what was removed
                    seq += 1
                    try write(JournalEntry(seq: seq, kind: .delete, from: op.source, to: "", toIsReview: false, size: op.size, trashedTo: nil, time: Date()))
                    try fm.removeItem(at: src)
                case .trash:
                    var out: NSURL?
                    try fm.trashItem(at: src, resultingItemURL: &out)
                    seq += 1
                    try write(JournalEntry(seq: seq, kind: .trash, from: op.source, to: "", toIsReview: false, size: op.size, trashedTo: (out as URL?)?.path, time: Date()))
                }
                applied += 1
            } catch {
                failed.append("\(op.source): \(error.localizedDescription)")
                break            // fail-fast: never continue after an unexpected error
            }
        }
        progress?(ops.count, ops.count)

        // remove folders that became empty (only truly empty ones; junk files inside are ignorable)
        if failed.isEmpty && !cancelled {
            for d in emptiedDirectories(after: ops) {
                if removeIfEmpty(d) { seq += 1; try? write(JournalEntry(seq: seq, kind: .rmdir, from: relative(d, to: root), to: "", toIsReview: false, size: 0, trashedTo: nil, time: Date())) }
            }
        }

        let after = snapshot()
        let ver = verify(ops: ops, before: before, after: after, applied: failed.isEmpty && !cancelled)
        try enc.encode(ver).write(to: jdir.appendingPathComponent("verification.json"))
        // bytes by what really happened: only operations that were applied count (fail-fast may stop half-way)
        let done = Set(ops.prefix(applied).map { $0.id })
        func total(_ k: OperationKind) -> Int64 { ops.filter { done.contains($0.id) && $0.kind == k }.reduce(0) { $0 + $1.size } }
        let space = SpaceReport(volumeName: SpaceReport.volumeName(of: root), freeBefore: freeBefore, freeAfter: SpaceReport.free(at: root),
                                deletedBytes: total(.delete), trashedBytes: total(.trash), reviewBytes: total(.quarantine))
        return ApplyResult(applied: applied, failed: failed, journalDir: jdir, verification: ver, cancelled: cancelled, space: space)
    }

    // MARK: undo

    /// Reverse a journal. Only moves a file back when its current location holds it and the original
    /// location is free — anything unexpected is reported, never overwritten.
    public func undo(journalDir: URL, progress: ((Int, Int) -> Void)? = nil) -> (restored: Int, problems: [String]) {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        guard let raw = try? String(contentsOf: journalDir.appendingPathComponent("journal.jsonl"), encoding: .utf8) else { return (0, ["تعذّر قراءة السجل"]) }
        let entries = raw.split(separator: "\n").compactMap { try? dec.decode(JournalEntry.self, from: Data($0.utf8)) }
        var restored = 0; var problems: [String] = []
        for (i, e) in entries.reversed().enumerated() {
            progress?(i, entries.count)
            switch e.kind {
            case .move, .quarantine:
                let cur = (e.toIsReview ? reviewRoot : root).appendingPathComponent(e.to)
                let orig = root.appendingPathComponent(e.from)
                guard fm.fileExists(atPath: cur.path) else { problems.append("غير موجود للاسترجاع: \(e.to)"); continue }
                if fm.fileExists(atPath: orig.path) && orig.path.lowerNFC != cur.path.lowerNFC { problems.append("المكان الأصلي مشغول: \(e.from)"); continue }
                do {
                    try fm.createDirectory(at: orig.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if orig.path.lowerNFC == cur.path.lowerNFC {
                        let tmp = cur.deletingLastPathComponent().appendingPathComponent(".sorter-tmp-\(UUID().uuidString)")
                        try fm.moveItem(at: cur, to: tmp); try fm.moveItem(at: tmp, to: orig)
                    } else { try fm.moveItem(at: cur, to: orig) }
                    restored += 1
                } catch { problems.append("\(e.to): \(error.localizedDescription)") }
            case .delete:
                problems.append("حُذف نهائياً ولا يمكن استرجاعه: \(e.from)")
            case .trash:
                if let t = e.trashedTo, fm.fileExists(atPath: t) {
                    let orig = root.appendingPathComponent(e.from)
                    do { try fm.createDirectory(at: orig.deletingLastPathComponent(), withIntermediateDirectories: true); try fm.moveItem(atPath: t, toPath: orig.path); restored += 1 }
                    catch { problems.append("\(e.from): \(error.localizedDescription)") }
                } else { problems.append("لم يعد في سلة المحذوفات: \(e.from)") }
            case .mkdir:
                let d = (e.toIsReview ? reviewRoot.deletingLastPathComponent() : root).appendingPathComponent(e.from)
                _ = removeIfEmpty(d)
            case .rmdir:
                try? fm.createDirectory(at: root.appendingPathComponent(e.from), withIntermediateDirectories: true)
            }
        }
        return (restored, problems)
    }

    // MARK: verification

    public func snapshot() -> SnapshotCount {
        var files = 0; var bytes: Int64 = 0; var byExt: [String: Int] = [:]
        for base in [root, reviewRoot] {
            guard let en = fm.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .isDirectoryKey], options: []) else { continue }
            for case let u as URL in en {
                let n = u.lastPathComponent
                if n == ".fileorganizer" { en.skipDescendants(); continue }
                guard let v = try? u.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), v.isRegularFile == true else { continue }
                if junkNames.contains(n) || n.hasPrefix("._") { continue }
                files += 1; bytes += Int64(v.fileSize ?? 0)
                byExt[(n as NSString).pathExtension.lowercased(), default: 0] += 1
            }
        }
        return SnapshotCount(files: files, bytes: bytes, byExt: byExt)
    }

    func verify(ops: [FileOperation], before: SnapshotCount, after: SnapshotCount, applied: Bool) -> VerificationReport {
        var problems: [String] = []
        let trashed = ops.filter { $0.kind == .trash || $0.kind == .delete }
        let expectedFiles = before.files - (applied ? trashed.count : 0)
        if applied {
            if after.files != expectedFiles { problems.append("عدد الملفات تغيّر: قبل \(before.files) بعد \(after.files) (المتوقع \(expectedFiles))") }
            let expBytes = before.bytes - trashed.reduce(0) { $0 + $1.size }
            if after.bytes != expBytes { problems.append("الحجم الإجمالي تغيّر: \(before.bytes) → \(after.bytes)") }
            for (ext, n) in before.byExt {
                let removed = trashed.filter { ($0.source as NSString).pathExtension.lowercased() == ext }.count
                if (after.byExt[ext] ?? 0) != n - removed { problems.append("عدد ملفات .\(ext) تغيّر: \(n) → \(after.byExt[ext] ?? 0)") }
            }
            for op in ops where op.kind != .trash && op.kind != .delete {
                let d = destinationURL(op)
                var st = stat()
                if lstat(d.path, &st) != 0 { problems.append("الوجهة مفقودة بعد التنفيذ: \(op.destination)"); continue }
                if Int64(st.st_size) != op.size { problems.append("الحجم اختلف بعد النقل: \(op.destination)") }
                if let p = op.partner, op.reason == .rawWithJpeg, !partnerExists(p, ops: ops) { problems.append("الملف المقابل (JPG) غير موجود: \(p)") }
            }
        }
        return VerificationReport(ok: problems.isEmpty, before: before, after: after, problems: problems)
    }

    /// The partner may itself have been moved by the same plan, so accept it at its planned location too.
    private func partnerExists(_ rel: String, ops: [FileOperation]) -> Bool {
        if fm.fileExists(atPath: root.appendingPathComponent(rel).path) { return true }
        if let m = ops.first(where: { $0.source.lowerNFC == rel.lowerNFC }), m.kind != .trash { return fm.fileExists(atPath: destinationURL(m).path) }
        return false
    }

    // MARK: helpers

    func destinationURL(_ op: FileOperation) -> URL {
        op.kind == .quarantine ? reviewRoot.appendingPathComponent(op.destination) : root.appendingPathComponent(op.destination)
    }
    private func relative(_ u: URL, to base: URL) -> String {
        var p = u.standardizedFileURL.path; let b = base.standardizedFileURL.path
        if p.hasPrefix(b) { p.removeFirst(b.count) }
        while p.hasPrefix("/") { p.removeFirst() }
        return p
    }
    private func volumeID(_ u: URL) -> String? {
        guard let v = try? u.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier else { return nil }
        return "\(v)"
    }
    private func emptiedDirectories(after ops: [FileOperation]) -> [URL] {
        var dirs = Set<String>()
        for op in ops {
            var d = (op.source as NSString).deletingLastPathComponent
            while !d.isEmpty { dirs.insert(d); d = (d as NSString).deletingLastPathComponent }
        }
        return dirs.sorted { $0.count > $1.count }.map { root.appendingPathComponent($0) }
    }
    private func removeIfEmpty(_ dir: URL) -> Bool {
        guard let items = try? fm.contentsOfDirectory(atPath: dir.path) else { return false }
        let real = items.filter { !junkNames.contains($0) && !$0.hasPrefix("._") }
        guard real.isEmpty else { return false }
        for j in items { try? fm.removeItem(at: dir.appendingPathComponent(j)) }
        return (try? fm.removeItem(at: dir)) != nil
    }
}

extension DateFormatter {
    public static let stamp: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"; f.locale = Locale(identifier: "en_US_POSIX"); return f
    }()
}
