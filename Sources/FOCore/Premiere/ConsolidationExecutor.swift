import Foundation

public struct ConsolidationJournalEntry: Codable, Sendable {
    public enum Kind: String, Codable, Sendable { case mkdir, backup, move, copy, rewrite, rmdir, tag, trash, delete }
    public var seq: Int
    public var kind: Kind
    public var from: String
    public var to: String
    public var size: Int64
    public var time: Date
}

public struct ConsolidationResult: Sendable {
    public var ok: Bool
    public var moved = 0, copied = 0, rewritten = 0, removed = 0
    public var problems: [String] = []
    public var journalDir: URL?
    public var filesBefore = 0, filesAfter = 0
    public var projectChecks: [String] = []
    public var space: SpaceReport? = nil
}

/// Applies a ConsolidationPlan. Order: back up every project → move/copy media (copies verified by SHA-256)
/// → rewrite and re-verify each project → remove emptied folders. Stops at the first error.
public final class ConsolidationExecutor {
    let plan: ConsolidationPlan
    let folder: URL
    let fm = FileManager.default
    public init(plan: ConsolidationPlan) { self.plan = plan; self.folder = URL(fileURLWithPath: plan.folder) }

    public func preflight() -> [String] {
        var p: [String] = []
        if !fm.isWritableFile(atPath: plan.folder) { p.append("لا صلاحية كتابة على المجلد") }
        var dests = Set<String>()
        for i in plan.items where i.enabled {
            guard let a = try? fm.attributesOfItem(atPath: i.source) else { p.append("المصدر غير موجود: \(i.source)"); continue }
            if (a[.size] as? Int64 ?? Int64(a[.size] as? Int ?? -1)) != i.size { p.append("حجم الملف تغيّر منذ الفحص: \(i.source)") }
            if i.action == .trash || i.action == .delete { continue }
            if fm.fileExists(atPath: i.destination) && i.destination.lowerNFC != i.source.lowerNFC { p.append("الوجهة موجودة (لن يُكتب فوقها): \(i.destination)") }
            if !dests.insert(i.destination.lowerNFC).inserted { p.append("وجهتان متطابقتان: \(i.destination)") }
            if i.destination.split(separator: "/").contains(where: { $0.utf8.count > 255 }) { p.append("اسم أطول من 255 بايت: \(i.destination)") }
        }
        for pr in plan.projects where ProjectChecker.check(url: URL(fileURLWithPath: pr.original)) != .ok { p.append("مشروع غير سليم قبل البدء: \(pr.original)") }
        let need = plan.copyBytes
        let free = Int64((try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? 0)
        if need > 0 && free < need + need / 20 { p.append("المساحة الحرة غير كافية للنسخ") }
        return p
    }

    public func apply(progress: ((String, Int, Int) -> Void)? = nil, cancel: (() -> Bool)? = nil) throws -> ConsolidationResult {
        let pre = preflight()
        if !pre.isEmpty { throw ExecutorError.preflight(pre) }
        var res = ConsolidationResult(ok: false)
        res.filesBefore = countFiles()
        let freeBefore = SpaceReport.free(at: folder)
        var removedBytes: [ConsolidationAction: Int64] = [:]

        let store = ProjectStore(root: folder)
        let jdir = store.journalsDir.appendingPathComponent("تجميع-" + DateFormatter.stamp.string(from: Date()), isDirectory: true)
        try fm.createDirectory(at: jdir, withIntermediateDirectories: true)
        res.journalDir = jdir
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(plan).write(to: jdir.appendingPathComponent("consolidation-plan.json"))
        let logURL = jdir.appendingPathComponent("journal.jsonl")
        fm.createFile(atPath: logURL.path, contents: nil)
        let log = try FileHandle(forWritingTo: logURL)
        defer { try? log.close() }
        let le = JSONEncoder(); le.dateEncodingStrategy = .iso8601
        var seq = 0
        func journal(_ k: ConsolidationJournalEntry.Kind, _ from: String, _ to: String, _ size: Int64 = 0) throws {
            seq += 1
            var d = try le.encode(ConsolidationJournalEntry(seq: seq, kind: k, from: from, to: to, size: size, time: Date())); d.append(0x0A)
            try log.write(contentsOf: d); try log.synchronize()
        }
        func mkdirs(_ dir: String) throws {
            var chain: [String] = []; var cur = dir
            while !fm.fileExists(atPath: cur) && cur.count > plan.folder.count { chain.append(cur); cur = (cur as NSString).deletingLastPathComponent }
            for d in chain.reversed() { try fm.createDirectory(atPath: d, withIntermediateDirectories: false); try journal(.mkdir, d, "") }
        }

        for t in plan.targetFolders { try mkdirs(t) }

        // 1. backups of every project file, before anything moves
        for pr in plan.projects {
            try mkdirs((pr.backup as NSString).deletingLastPathComponent)
            try fm.copyItem(atPath: pr.original, toPath: pr.backup)
            try journal(.backup, pr.original, pr.backup)
        }

        // 2. media moves / verified copies
        let items = plan.items.filter { $0.enabled }
        var mapping: [String: String] = [:]
        for (i, it) in items.enumerated() {
            if cancel?() == true { res.problems.append("أُوقف بطلبك قبل الاكتمال — استخدم التراجع"); return finish(res) }
            progress?(it.action == .copy ? "نسخ وتحقق" : "نقل", i, items.count)
            do {
                if it.action == .trash || it.action == .delete {
                    if it.action == .delete {
                        try journal(.delete, it.source, "", it.size)                 // logged first: the log always says what was removed
                        try fm.removeItem(atPath: it.source)
                    } else {
                        var out: NSURL?
                        try fm.trashItem(at: URL(fileURLWithPath: it.source), resultingItemURL: &out)
                        try journal(.trash, it.source, (out as URL?)?.path ?? "", it.size)
                    }
                    res.removed += 1
                    removedBytes[it.action, default: 0] += it.size
                    continue
                }
                try mkdirs((it.destination as NSString).deletingLastPathComponent)
                switch it.action {
                case .trash, .delete: break
                case .move:
                    try fm.moveItem(atPath: it.source, toPath: it.destination)
                    try journal(.move, it.source, it.destination, it.size); res.moved += 1
                case .copy:
                    let tmp = (it.destination as NSString).deletingLastPathComponent + "/.fo-partial-" + UUID().uuidString
                    try fm.copyItem(atPath: it.source, toPath: tmp)
                    let a = try Hasher.sha256(of: URL(fileURLWithPath: it.source)), b = try Hasher.sha256(of: URL(fileURLWithPath: tmp))
                    guard a == b else { try? fm.removeItem(atPath: tmp); throw NSError(domain: "FO", code: 2, userInfo: [NSLocalizedDescriptionKey: "النسخة لا تطابق الأصل"]) }
                    if let md = try? fm.attributesOfItem(atPath: it.source)[.modificationDate] as? Date { try? fm.setAttributes([.modificationDate: md], ofItemAtPath: tmp) }
                    try fm.moveItem(atPath: tmp, toPath: it.destination)
                    try journal(.copy, it.source, it.destination, it.size); res.copied += 1
                }
                mapping[it.source.nfc] = it.destination
                for r in it.referencedAs { mapping[r.nfc] = it.destination }
            } catch {
                res.problems.append("\(it.source): \(error.localizedDescription)"); return finish(res)
            }
        }
        // colour tags on footage (used / unused), journaled with the previous value so undo restores it exactly
        for t in plan.tags ?? [] {
            guard fm.fileExists(atPath: t.path) else { continue }
            do {
                let previous = try FinderTags.add(t.tag, to: t.path)
                try journal(.tag, t.path, previous?.base64EncodedString() ?? "")
            } catch { res.projectChecks.append("ملاحظة: تعذّر وسم \((t.path as NSString).lastPathComponent) (\(error.localizedDescription))") }
        }

        // every reference → the file's final location (moved, copied, or found in place)
        for (ref, real) in plan.resolved {
            let final = mapping[real.nfc] ?? real
            if ref.nfc != final.nfc { mapping[ref.nfc] = final }
        }

        // 3. relink every project and verify it
        for (i, pr) in plan.projects.enumerated() {
            progress?("إعادة ربط المشاريع", i, plan.projects.count)
            let moved = items.contains { $0.source == pr.original }
            let now = moved ? pr.destination : pr.original
            do {
                let xml = try PremiereProject.readXML(URL(fileURLWithPath: now))
                let r = try PremiereRelinker.rewrite(xml: xml, mapping: mapping,
                                                     oldProjectDir: (pr.original as NSString).deletingLastPathComponent,
                                                     newProjectDir: (now as NSString).deletingLastPathComponent)
                let tmp = (now as NSString).deletingLastPathComponent + "/.fo-partial-" + UUID().uuidString + ".prproj"
                try PremiereProject.writeXML(r.xml, to: URL(fileURLWithPath: tmp))
                guard ProjectChecker.check(url: URL(fileURLWithPath: tmp)) == .ok else { try? fm.removeItem(atPath: tmp); throw NSError(domain: "FO", code: 3, userInfo: [NSLocalizedDescriptionKey: "المشروع الناتج غير سليم"]) }
                let before = try PremiereProject.analyze(url: URL(fileURLWithPath: pr.backup))
                let after = try PremiereProject.analyze(url: URL(fileURLWithPath: tmp))
                guard before.media.count == after.media.count, before.trackItems == after.trackItems else {
                    try? fm.removeItem(atPath: tmp); throw NSError(domain: "FO", code: 4, userInfo: [NSLocalizedDescriptionKey: "عدد العناصر تغيّر بعد إعادة الربط"])
                }
                _ = try fm.replaceItemAt(URL(fileURLWithPath: now), withItemAt: URL(fileURLWithPath: tmp))
                try journal(.rewrite, now, pr.backup)
                res.rewritten += 1
                let offline = after.media.compactMap { $0.path }.filter { !fm.fileExists(atPath: $0) && !isCache($0) }
                res.projectChecks.append("\((now as NSString).lastPathComponent): \(after.media.count) ملف، على التايملاين \(after.media.filter { $0.usedOnTimeline }.count)، غير متصل \(offline.count)")
            } catch {
                res.problems.append("مشروع \((pr.original as NSString).lastPathComponent): \(error.localizedDescription)"); return finish(res)
            }
        }

        // 4. remove every folder that is (now) empty, except the target structure and our own folder.
        //    Only folders with no files at all (junk like .DS_Store ignored) — each removal is journaled.
        var all: [String] = []
        if plan.removeEmptyFolders, let en = fm.enumerator(atPath: plan.folder) {
            while let rel = en.nextObject() as? String {
                if rel.hasPrefix(".fileorganizer") { en.skipDescendants(); continue }
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: plan.folder + "/" + rel, isDirectory: &isDir), isDir.boolValue { all.append(plan.folder + "/" + rel) }
            }
        }
        let keep = Set(plan.targetFolders.map { $0.nfc })
        for d in all.sorted(by: { $0.count > $1.count }) where !keep.contains(d.nfc) && removeIfEmpty(d) { try? journal(.rmdir, d, "") }

        res.ok = true
        return finish(res)

        func finish(_ r: ConsolidationResult) -> ConsolidationResult {
            var r = r
            r.filesAfter = countFiles()
            r.space = SpaceReport(volumeName: SpaceReport.volumeName(of: folder), freeBefore: freeBefore, freeAfter: SpaceReport.free(at: folder),
                                  deletedBytes: removedBytes[.delete] ?? 0, trashedBytes: removedBytes[.trash] ?? 0, reviewBytes: 0,
                                  copiedBytes: plan.items.filter { $0.enabled && $0.action == .copy }.reduce(0) { $0 + $1.size })
            let expected = r.filesBefore + r.copied + plan.projects.count - r.removed
            if r.problems.isEmpty && r.filesAfter != expected { r.problems.append("عدد الملفات بعد التنفيذ \(r.filesAfter) والمتوقع \(expected)"); r.ok = false }
            try? JSONSerialization.data(withJSONObject: ["ok": r.ok, "problems": r.problems, "before": r.filesBefore, "after": r.filesAfter,
                                                         "moved": r.moved, "copied": r.copied, "rewritten": r.rewritten, "projects": r.projectChecks], options: .prettyPrinted)
                .write(to: jdir.appendingPathComponent("verification.json"))
            return r
        }
    }

    /// Reverses a consolidation journal: projects restored from backups, moves reversed, copies removed
    /// (only when the original still exists and is identical in size), created folders removed if empty.
    public static func undo(journalDir: URL) -> (restored: Int, problems: [String]) {
        let fm = FileManager.default
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        guard let raw = try? String(contentsOf: journalDir.appendingPathComponent("journal.jsonl"), encoding: .utf8) else { return (0, ["تعذّرت قراءة السجل"]) }
        let entries = raw.split(separator: "\n").compactMap { try? dec.decode(ConsolidationJournalEntry.self, from: Data($0.utf8)) }
        var n = 0; var problems: [String] = []
        for e in entries.reversed() {
            do {
                switch e.kind {
                case .rewrite:
                    let tmp = e.from + ".fo-undo"
                    try fm.copyItem(atPath: e.to, toPath: tmp)
                    _ = try fm.replaceItemAt(URL(fileURLWithPath: e.from), withItemAt: URL(fileURLWithPath: tmp)); n += 1
                case .move:
                    if fm.fileExists(atPath: e.from) { problems.append("المكان الأصلي مشغول: \(e.from)"); continue }
                    try fm.createDirectory(atPath: (e.from as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                    try fm.moveItem(atPath: e.to, toPath: e.from); n += 1
                case .copy:
                    let a = try? fm.attributesOfItem(atPath: e.from), b = try? fm.attributesOfItem(atPath: e.to)
                    if a != nil, let bs = b?[.size] as? NSNumber, (a?[.size] as? NSNumber) == bs { try fm.removeItem(atPath: e.to); n += 1 }
                    else { problems.append("لم تُحذف النسخة لأن الأصل غير موجود أو مختلف: \(e.to)") }
                case .backup:
                    if fm.fileExists(atPath: e.from) { try fm.removeItem(atPath: e.to) }
                case .mkdir:
                    if let items = try? fm.contentsOfDirectory(atPath: e.from), items.allSatisfy({ $0 == ".DS_Store" }) { try? fm.removeItem(atPath: e.from) }
                case .rmdir:
                    try? fm.createDirectory(atPath: e.from, withIntermediateDirectories: true)
                case .trash:
                    if fm.fileExists(atPath: e.to), !fm.fileExists(atPath: e.from) {
                        try fm.createDirectory(atPath: (e.from as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                        try fm.moveItem(atPath: e.to, toPath: e.from); n += 1
                    } else { problems.append("لم يعد في سلة المحذوفات: \(e.from)") }
                case .delete:
                    problems.append("حُذف نهائياً ولا يمكن استرجاعه (ملف مؤقت يُعاد إنشاؤه): \((e.from as NSString).lastPathComponent)")
                case .tag:
                    if fm.fileExists(atPath: e.from) { try FinderTags.restore(e.to.isEmpty ? nil : Data(base64Encoded: e.to), on: e.from); n += 1 }
                }
            } catch { problems.append("\(e.from): \(error.localizedDescription)") }
        }
        return (n, problems)
    }

    func countFiles() -> Int {
        var n = 0
        guard let en = fm.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) else { return 0 }
        for case let u as URL in en {
            if u.lastPathComponent == ".fileorganizer" { en.skipDescendants(); continue }
            if u.lastPathComponent == ".DS_Store" || u.lastPathComponent.hasPrefix("._") { continue }
            if (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { n += 1 }
        }
        return n
    }
    func removeIfEmpty(_ d: String) -> Bool {
        guard let items = try? fm.contentsOfDirectory(atPath: d), items.allSatisfy({ $0 == ".DS_Store" || $0.hasPrefix("._") }) else { return false }
        for i in items { try? fm.removeItem(atPath: d + "/" + i) }
        return (try? fm.removeItem(atPath: d)) != nil
    }
    func isCache(_ p: String) -> Bool { let l = p.lowercased(); return l.hasSuffix(".cfa") || l.hasSuffix(".pek") || l.contains("media cache") || l.contains("previews") }
}
