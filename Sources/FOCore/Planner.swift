import Foundation

/// A request to take a file out of the working folders (goes to the review folder, never deleted).
public struct Removal: Sendable {
    public var source: String
    public var reason: OperationReason
    public var note: String
    public var partner: String?
    /// False for risky suggestions (cross-city duplicates, damaged file with no replacement): the user must tick them.
    public var enabledByDefault: Bool
    public init(source: String, reason: OperationReason, note: String = "", partner: String? = nil, enabledByDefault: Bool = true) {
        self.source = source.nfc; self.reason = reason; self.note = note; self.partner = partner?.nfc; self.enabledByDefault = enabledByDefault
    }
}

public struct PlannerInput {
    public var entries: [FileEntry]
    public var duplicates: [DuplicateGroup] = []
    public var projectChecks: [String: ProjectCheck] = [:]
    public var extraRemovals: [Removal] = []
    public init(entries: [FileEntry], duplicates: [DuplicateGroup] = [], projectChecks: [String: ProjectCheck] = [:], extraRemovals: [Removal] = []) {
        self.entries = entries; self.duplicates = duplicates; self.projectChecks = projectChecks; self.extraRemovals = extraRemovals
    }
}

public final class Planner {
    public let root: URL
    public let reviewRoot: URL
    public let profile: Profile
    private let classifier: Classifier

    public init(root: URL, reviewRoot: URL, profile: Profile) {
        self.root = root; self.reviewRoot = reviewRoot; self.profile = profile
        self.classifier = Classifier(profile: profile)
    }

    static let reviewFolderNames: [OperationReason: String] = [
        .cacheFile: "كاش وملفات مؤقتة",
        .exactDuplicate: "ملفات مكررة تماماً",
        .similarPhoto: "صور متشابهة",
        .lowQualityPhoto: "صور ضعيفة الجودة",
        .exceedsPhotoLimit: "صور فائضة عن الحد",
        .rawWithJpeg: "RAW لها JPG",
        .olderProjectVersion: "نسخ مشاريع أقدم وحفظ تلقائي",
        .corruptProject: "مشاريع تالفة",
        .olderRender: "فيديوهات مرندرة أقدم",
    ]

    // MARK: build

    public func build(_ input: PlannerInput) -> Plan {
        var warnings: [String] = []
        let entries = input.entries
        let byPath = Dictionary(uniqueKeysWithValues: entries.map { ($0.relPath, $0) })

        // 1. classification (+ sidecars follow the media that shares their stem)
        var cls: [String: Classification] = [:]
        for e in entries { cls[e.relPath] = classifier.classify(e) }
        var mediaByDirStem: [String: Classification] = [:]
        for e in entries {
            let c = cls[e.relPath]!
            if (c.category == .video || c.category == .render) && !profile.sidecarExtensions.contains(e.ext) {
                mediaByDirStem[dirStemKey(e, stem: e.stem)] = c
            }
        }
        for e in entries where profile.sidecarExtensions.contains(e.ext) && profile.videoExtensions.contains(e.ext) {
            let base = e.stem.replacingOccurrences(of: "M\\d{2}$", with: "", options: .regularExpression)
            if let m = mediaByDirStem[dirStemKey(e, stem: base)] ?? mediaByDirStem[dirStemKey(e, stem: e.stem)] {
                cls[e.relPath] = Classification(category: m.category, needsReview: m.needsReview, note: "ملف مرافق لفيديو")
            } else {
                cls[e.relPath] = Classification(category: .other, needsReview: true, note: "xml بلا فيديو مطابق: يبقى في مكانه")
            }
        }

        // 2. removals, first claim wins
        var removals: [String: Removal] = [:]
        func claim(_ r: Removal) { if byPath[r.source] != nil && removals[r.source] == nil { removals[r.source] = r } }

        for e in entries where cls[e.relPath]?.category == .cache {
            claim(Removal(source: e.relPath, reason: .cacheFile, note: cls[e.relPath]!.note))
        }
        for r in input.extraRemovals { claim(r) }
        for g in input.duplicates {
            let live = g.paths.filter { removals[$0] == nil && byPath[$0] != nil }
            guard live.count > 1 else { continue }
            let keeper = chooseKeeper(live, byPath: byPath, cls: cls)
            let keeperUnit = unitOf(keeper)
            for p in live where p != keeper {
                let same = unitOf(p) == keeperUnit
                claim(Removal(source: p, reason: .exactDuplicate,
                              note: "نسخة مطابقة (SHA-256) لـ \(keeper)" + (same ? "" : " — في مدينة/وحدة أخرى: راجع قبل التفعيل"),
                              partner: keeper, enabledByDefault: same))
            }
        }
        for r in projectVersionRemovals(entries: entries, cls: cls, checks: input.projectChecks) { claim(r) }

        // sidecars follow a removed media file
        var stemIndex: [String: [FileEntry]] = [:]
        for e in entries { stemIndex[dirStemKey(e, stem: e.stem), default: []].append(e) }
        for r in Array(removals.values) {
            guard let e = byPath[r.source], profile.photoExtensions.contains(e.ext) || profile.videoExtensions.contains(e.ext) else { continue }
            for other in stemIndex[dirStemKey(e, stem: e.stem)] ?? [] where other.relPath != e.relPath && profile.sidecarExtensions.contains(other.ext) {
                claim(Removal(source: other.relPath, reason: r.reason, note: "مرافق لـ \(e.name)", partner: r.partner))
            }
        }

        // 3. final position of every surviving file
        struct Placement { var entry: FileEntry; var dest: String; var attention: Bool; var note: String; var renamed: Bool }
        var placements: [Placement] = []
        for e in entries where removals[e.relPath] == nil {
            let c = cls[e.relPath]!
            guard let cat = Optional(c.category), profile.folder(for: cat) != nil else {
                if c.category == .other { warnings.append("بقي في مكانه (غير مصنّف): \(e.relPath)") }
                continue
            }
            let (dest, renamed) = destination(for: e, category: cat)
            placements.append(Placement(entry: e, dest: dest, attention: c.needsReview, note: c.note, renamed: renamed))
        }

        // 4. collision resolution: files that already sit at their final path keep it.
        var taken: [String: String] = [:]            // lowerNFC(dest) -> source
        for e in entries where cls[e.relPath]?.category == .other { taken[e.relPath.lowerNFC] = e.relPath }
        let staying = placements.filter { $0.dest.lowerNFC == $0.entry.relPath.lowerNFC }
        let moving = placements.filter { $0.dest.lowerNFC != $0.entry.relPath.lowerNFC }.sorted { $0.entry.relPath < $1.entry.relPath }
        for p in staying { taken[p.dest.lowerNFC] = p.entry.relPath }
        var ops: [FileOperation] = []
        for p in moving {
            var dest = p.dest
            var n = 2
            var collided = false
            while let owner = taken[dest.lowerNFC], owner != p.entry.relPath {
                collided = true
                dest = addSuffix(p.dest, n); n += 1
            }
            taken[dest.lowerNFC] = p.entry.relPath
            var note = p.note
            if collided { note += (note.isEmpty ? "" : " — ") + "تعارض اسم: أُضيفت لاحقة"; warnings.append("تعارض اسم حُلّ بلاحقة: \(dest)") }
            let reason: OperationReason = collided ? .nameCollision : (p.renamed ? .rename : .sortIntoCategory)
            ops.append(FileOperation(kind: .move, reason: reason, source: p.entry.relPath, destination: dest, size: p.entry.size,
                                 note: note, needsAttention: p.attention || collided))
        }
        // 5. quarantine operations
        for r in removals.values.sorted(by: { $0.source < $1.source }) {
            guard let e = byPath[r.source] else { continue }
            let folder = Planner.reviewFolderNames[r.reason] ?? "أخرى"
            ops.append(FileOperation(kind: profile.deletionPolicy == .delete ? .delete : (profile.deletionPolicy == .trash ? .trash : .quarantine), reason: r.reason, source: r.source,
                                 destination: profile.deletionPolicy == .quarantine ? folder + "/" + r.source : "",
                                 size: e.size, note: r.note, partner: r.partner, needsAttention: !r.enabledByDefault, enabled: r.enabledByDefault))
        }
        ops.sort { ($0.kind == .move ? 0 : 1, $0.source) < ($1.kind == .move ? 0 : 1, $1.source) }
        return Plan(rootPath: root.path, reviewPath: reviewRoot.path, operations: ops,
                    foldersToCreate: scheduleFolders(), warnings: warnings)
    }

    // MARK: destination

    func destination(for e: FileEntry, category: FileCategory) -> (String, Bool) {
        let catFolder = profile.folder(for: category)!
        var comps = e.parentComponents
        var unit: String? = nil
        if profile.unitDepth >= 1, let first = comps.first { unit = first; comps.removeFirst() }
        let ours = profile.structure.allNames
        while let f = comps.first, ours.contains(f) { comps.removeFirst() }
        if [.video, .audio, .render].contains(category), let f = comps.first, profile.wrapperFolderNames.contains(f) { comps.removeFirst() }
        if category == .photo && profile.photoLayout == .flat { comps = [] }
        var name = e.name
        var renamed = false
        if let n = profile.naming.render(name: name, values: namingValues(unit: unit, entry: e)), n.utf8.count <= profile.maxNameBytes, n != name {
            name = n; renamed = true
        }
        let parts = (unit.map { [$0] } ?? []) + [catFolder] + comps + [name]
        return (parts.joined(separator: "/").nfc, renamed)
    }

    /// Values for the naming tokens of one file.
    func namingValues(unit: String?, entry e: FileEntry) -> [String: String] {
        var v: [String: String] = [:]
        let plain = (unit ?? "").replacingOccurrences(of: "^\\d+\\s*-\\s*", with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        v["{المجلد}"] = plain
        v["{الأب}"] = root.lastPathComponent.replacingOccurrences(of: "^\\d+\\s*-\\s*", with: "", options: .regularExpression)
        if let m = profile.schedule.first(where: { !$0.city.isEmpty && !plain.isEmpty && (plain.contains($0.city) || $0.city.contains(plain)) }) {
            v["{المدينة}"] = m.city; v["{المبادرة}"] = m.initiative
        } else if !plain.isEmpty { v["{المدينة}"] = plain }
        if e.created != .distantPast { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); v["{التاريخ}"] = f.string(from: e.created) }
        return v
    }

    // MARK: helpers

    private func dirStemKey(_ e: FileEntry, stem: String) -> String {
        (e.parentComponents.joined(separator: "/") + "|" + stem).lowerNFC
    }

    func copyLike(_ path: String) -> Bool {
        let n = (path as NSString).lastPathComponent.lowercased()
        return n.contains("copy") || n.contains("نسخة") || n.range(of: "\\(\\d+\\)", options: .regularExpression) != nil
    }

    func unitOf(_ path: String) -> String {
        profile.unitDepth >= 1 ? ((path.split(separator: "/").count > 1 ? String(path.split(separator: "/")[0]) : "")) : ""
    }

    private func addSuffix(_ path: String, _ n: Int) -> String {
        let ns = path as NSString
        let ext = ns.pathExtension
        let base = (ns.deletingPathExtension) + " (\(n))"
        return ext.isEmpty ? base : base + "." + ext
    }

    private func chooseKeeper(_ paths: [String], byPath: [String: FileEntry], cls: [String: Classification]) -> String {
        func inPlace(_ p: String) -> Bool {
            guard let e = byPath[p], let c = cls[p], profile.folder(for: c.category) != nil else { return false }
            return destination(for: e, category: c.category).0.lowerNFC == p.lowerNFC
        }
        // the unit that already holds most copies wins, then "already in place", newest, shortest path
        var perUnit: [String: Int] = [:]
        for p in paths { perUnit[unitOf(p), default: 0] += 1 }
        return paths.sorted { a, b in
            let ua = perUnit[unitOf(a)]!, ub = perUnit[unitOf(b)]!
            if ua != ub { return ua > ub }
            let ia = inPlace(a), ib = inPlace(b)
            if ia != ib { return ia }
            // identical bytes: keep the cleanest name (no "copy" / "(1)"), then the shortest name, then the oldest (the original)
            let ca = copyLike(a), cb = copyLike(b)
            if ca != cb { return !ca }
            let na = (a as NSString).lastPathComponent.count, nb = (b as NSString).lastPathComponent.count
            if na != nb { return na < nb }
            let ma = byPath[a]!.modified, mb = byPath[b]!.modified
            if ma != mb { return ma < mb }
            return a < b
        }[0]
    }

    /// Premiere/AE: within one unit + family keep only the newest *valid* project; older autosaves and
    /// damaged files go to review. Nothing is removed if the newest file is not verified valid.
    func projectVersionRemovals(entries: [FileEntry], cls: [String: Classification], checks: [String: ProjectCheck]) -> [Removal] {
        var families: [String: [FileEntry]] = [:]
        for e in entries where ["prproj", "aep"].contains(e.ext) && cls[e.relPath]?.category == .project {
            let unit = profile.unitDepth >= 1 ? (e.components.first ?? "") : ""
            families[unit + "|" + familyName(e.stem), default: []].append(e)
        }
        var out: [Removal] = []
        for (_, list) in families where list.count == 1 {
            let e = list[0]
            if e.ext == "prproj", case .corrupt(let why)? = checks[e.relPath] {
                out.append(Removal(source: e.relPath, reason: .corruptProject, note: "مشروع تالف (\(why)) ولا توجد نسخة بديلة: لم يُفعَّل تلقائياً", enabledByDefault: false))
            }
        }
        for (_, list) in families where list.count > 1 {
            let valid = list.filter { e in
                if e.ext == "prproj" { return checks[e.relPath] == .ok }
                return e.size > 0
            }
            guard let keeper = valid.sorted(by: { ($0.modified, isAutosave($1.stem) ? 0 : 1) > ($1.modified, isAutosave($0.stem) ? 0 : 1) }).first else { continue }
            for e in list where e.relPath != keeper.relPath {
                if e.ext == "prproj", case .corrupt(let why)? = checks[e.relPath] {
                    out.append(Removal(source: e.relPath, reason: .corruptProject, note: "مشروع تالف: \(why)", partner: keeper.relPath))
                } else {
                    out.append(Removal(source: e.relPath, reason: .olderProjectVersion, note: "أقدم من المعتمد: \(keeper.name)", partner: keeper.relPath))
                }
            }
        }
        return out
    }

    func isAutosave(_ stem: String) -> Bool {
        stem.range(of: "--[0-9a-f]{8}-", options: .regularExpression) != nil || stem.lowercased().contains("auto-save")
    }

    func familyName(_ stem: String) -> String {
        var s = stem
        if let r = s.range(of: "--[0-9a-f]{8}-.*$", options: .regularExpression) { s.removeSubrange(r) }
        if let r = s.range(of: "\\s*auto-save\\s*\\d*$", options: [.regularExpression, .caseInsensitive]) { s.removeSubrange(r) }
        return s.trimmingCharacters(in: .whitespaces).lowerNFC
    }

    /// Empty month/city/category folders described by the schedule (ready for future months).
    func scheduleFolders() -> [String] {
        guard !profile.schedule.isEmpty else { return [] }
        var out: [String] = []
        let grouped = Dictionary(grouping: profile.schedule, by: { $0.month })
        for month in grouped.keys.sorted() {
            let mf = profile.monthFolderName(month)
            var cities: [String] = []
            for e in grouped[month]! { if !cities.contains(e.city) { cities.append(e.city) } }
            for (i, city) in cities.enumerated() {
                let cf = "\(mf)/" + String(format: "%02d - %@", i + 1, city)
                for cat in [FileCategory.video, .photo, .audio, .project, .render] { if let f = profile.folder(for: cat) { out.append(cf + "/" + f) } }
            }
            out.append("\(mf)/\(profile.montageFolderName)")
        }
        return out.map { $0.nfc }
    }
}
