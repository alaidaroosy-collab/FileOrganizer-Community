import Foundation

public enum ConsolidationAction: String, Codable, Sendable { case move, copy, trash, delete }

/// What happens to Premiere's regenerable files (video/audio previews, peak files, media cache).
public enum CachePolicy: String, Codable, Sendable, CaseIterable { case keep, trash, delete }

public enum UsageState: String, Codable, Sendable { case usedOnTimeline, importedOnly, notInProject }

public struct ConsolidationItem: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var action: ConsolidationAction
    public var source: String          // absolute
    public var destination: String     // absolute
    public var size: Int64
    public var category: String        // human readable
    public var usage: UsageState
    public var note: String
    public var needsAttention: Bool
    public var enabled: Bool = true
    /// Paths the project files use for this file (so they can be rewritten to `destination`).
    public var referencedAs: [String] = []
}

public struct MissingMedia: Codable, Hashable, Sendable {
    public var referencedPath: String
    public var project: String
    public var usedOnTimeline: Bool
    public var candidates: [String]
    public var reason: String
}

public struct ProjectRewritePlan: Codable, Hashable, Sendable {
    public var original: String        // absolute path now
    public var destination: String     // where it will live
    public var backup: String          // untouched copy of the original
    public var mediaTotal: Int
    public var mediaUsed: Int
    public var isAutosave: Bool
    /// A project outside the folder that points at files being moved: it is relinked in place (after a backup).
    public var external: Bool? = nil
}

/// Colour tag to apply to a file at its final location.
public struct ConsolidationTag: Codable, Hashable, Sendable {
    public var path: String
    public var tag: FinderTag
}

public struct ConsolidationPlan: Codable, Sendable {
    public var folder: String
    public var createdAt = Date()
    public var items: [ConsolidationItem]
    public var projects: [ProjectRewritePlan]
    public var missing: [MissingMedia]
    public var warnings: [String]
    /// Every path written in a project → the real file it resolved to (before any move).
    public var resolved: [String: String] = [:]
    /// The category folders of the target structure (kept even when empty).
    public var targetFolders: [String] = []
    public var removeEmptyFolders = true
    public var tags: [ConsolidationTag]? = nil
    /// Independent projects inside the folder that this plan deliberately left alone.
    public var untouchedUnits: [String]? = nil
    public var copyBytes: Int64 { items.filter { $0.enabled && $0.action == .copy }.reduce(0) { $0 + $1.size } }
}

public struct ConsolidationOptions: Codable, Sendable {
    public var splitAudioUsage = false
    public var removeEmptyFolders = true
    public var searchRoots: [String] = []       // extra folders to look for missing media
    /// Group raw footage by camera/card (from the file name): "خام - C", "خام - life2"…
    public var groupByCamera = true
    /// true: unused footage goes to its own folder. false: it stays beside the used footage and is marked instead.
    public var separateUnusedFolder = true
    public var unusedTag: FinderTag? = nil
    public var usedTag: FinderTag? = nil
    /// Append " - غير مستخدم" to unused footage names (projects are relinked automatically).
    public var markUnusedInName = false
    public var premiereCache: CachePolicy = .trash
    /// Final Cut Pro XML exports from the editor: when given, THEY decide what is used on the timeline.
    public var timelineXMLs: [String] = []
    public static let unusedSuffix = " - غير مستخدم"
    /// Independent projects inside the folder that are handled separately (absolute paths).
    public var excludedSubfolders: [String] = []
    /// Look for other projects here that point at files being moved, and relink them too.
    public var relatedRoots: [String] = []
    public init() {}
}

/// Plans the "after editing" clean-up of one Premiere project folder:
/// every file goes to its category folder, videos split into used/unused (from the timelines),
/// media living elsewhere on the machine is *copied* in, and all project files get relinked.
public final class Consolidator {
    public let folder: URL
    public let profile: Profile
    public let options: ConsolidationOptions
    private let classifier: Classifier
    private let fm = FileManager.default

    public init(folder: URL, profile: Profile, options: ConsolidationOptions = ConsolidationOptions()) {
        self.folder = folder.standardizedFileURL; self.profile = profile; self.options = options
        self.classifier = Classifier(profile: profile)
    }

    func slot(_ s: Slot) -> [String] { profile.structure.path(for: s) ?? [s.title] }
    var backupFolderName: String { slot(.projectBackup).last ?? "نسخ احتياطية" }

    public func plan(progress: ((String) -> Void)? = nil) throws -> ConsolidationPlan {
        var warnings: [String] = []
        let root = folder.path
        progress?("فحص المجلد…")
        var prof = profile
        prof.ignoredFolderNames.insert(backupFolderName)          // our own backups are never re-planned
        let scan = Scanner.scan(root: folder, profile: prof)
        let excluded = options.excludedSubfolders.map { ProjectUnits.canon($0) + "/" }
        let rootCanon = ProjectUnits.canon(root)
        let entries = excluded.isEmpty ? scan.entries : scan.entries.filter { e in
            let a = rootCanon + "/" + e.relPath.nfc
            return !excluded.contains { a.hasPrefix($0) }
        }

        // ---- 1. projects
        let projectEntries = entries.filter { $0.ext == "prproj" }
        var infos: [(FileEntry, PremiereProjectInfo)] = []
        for e in projectEntries {
            progress?("قراءة مشروع \(e.name)…")
            do { infos.append((e, try PremiereProject.analyze(url: folder.appendingPathComponent(e.relPath)))) }
            catch { warnings.append("مشروع لا يمكن قراءته، لن يُعدَّل: \(e.relPath) — \(error.localizedDescription)") }
        }
        let isAuto: (FileEntry) -> Bool = { e in e.relPath.contains("Auto-Save") || ProjectUnits.isAutosaveName(e.stem) }
        // usage comes from the main projects; autosaves only count if there is no main project
        let mains = infos.filter { !isAuto($0.0) }
        let usageSources = mains.isEmpty ? Array(infos.sorted { $0.0.modified > $1.0.modified }.prefix(1)) : mains
        if infos.isEmpty { warnings.append("لا يوجد مشروع Premiere في المجلد: سيُرتَّب المجلد بدون تصنيف مستخدَم/غير مستخدَم") }

        // ---- 2. resolve every referenced path to a real file
        var locator: MediaLocator?
        func loc() -> MediaLocator {
            if let l = locator { return l }
            progress?("البحث عن الملفات المفقودة…")
            let l = MediaLocator(searchRoots: [folder] + options.searchRoots.map { URL(fileURLWithPath: $0) }); locator = l; return l
        }
        var insideLocator: MediaLocator?
        func insideLoc() -> MediaLocator { if let l = insideLocator { return l }; let l = MediaLocator(searchRoots: [folder]); insideLocator = l; return l }
        var resolved: [String: String] = [:]          // referenced path -> real absolute path
        var usedReal = Set<String>(), importedReal = Set<String>()
        var missing: [String: MissingMedia] = [:]
        for (e, info) in infos {
            let counts = usageSources.contains { $0.0.relPath == e.relPath }
            for m in info.media {
                guard let ref = m.path else { continue }
                if isPremiereCache(ref) { continue }
                var real: String?
                if let r = resolved[ref] { real = r }
                else if fm.fileExists(atPath: ref) {
                    real = URL(fileURLWithPath: ref).standardizedFileURL.path
                    // the project still points outside (e.g. the folder was copied to another disk): if an identical copy
                    // (same name + modification time) already sits inside the folder, use it instead of duplicating the file
                    if !ProjectUnits.canon(real!).hasPrefix(rootCanon + "/"), case .found(let u) = insideLoc().locate(originalPath: ref, modTime: m.modDate),
                       ProjectUnits.canon(u.path).hasPrefix(rootCanon + "/") {
                        real = u.standardizedFileURL.path
                    }
                }
                else {
                    switch loc().locate(originalPath: ref, modTime: m.modDate) {
                    case .found(let u): real = u.standardizedFileURL.path
                    case .ambiguous(let us):
                        real = us[0].standardizedFileURL.path
                        warnings.append("وُجدت نسخ متطابقة لـ \((ref as NSString).lastPathComponent)، اعتُمدت: \(us[0].path)")
                    case .nameOnly(let us):
                        if missing[ref] == nil { missing[ref] = MissingMedia(referencedPath: ref, project: e.name, usedOnTimeline: m.usedOnTimeline, candidates: us.map { $0.path }, reason: "وُجد بالاسم لكن تاريخ التعديل مختلف: لم يُربط تلقائياً") }
                    case .notFound:
                        if missing[ref] == nil { missing[ref] = MissingMedia(referencedPath: ref, project: e.name, usedOnTimeline: m.usedOnTimeline, candidates: [], reason: "غير موجود في المجلد ولا في أماكن البحث") }
                    }
                }
                guard let r = real else { continue }
                resolved[ref] = r
                if counts { importedReal.insert(r.nfc); if m.usedOnTimeline { usedReal.insert(r.nfc) } }
                else if m.usedOnTimeline && mains.isEmpty { usedReal.insert(r.nfc) }
            }
        }
        // ---- the editor's XML export (if any) is the authority on what is used
        var xmlSummary: String?
        if !options.timelineXMLs.isEmpty {
            progress?("قراءة XML المونتير…")
            let media = try FCPXML.parse(options.timelineXMLs.map { URL(fileURLWithPath: $0) })
            var xmlUsed = Set<String>(); var okCount = 0, missCount = 0
            for m in media {
                var real: String?
                if m.exists {
                    real = URL(fileURLWithPath: m.path).standardizedFileURL.path
                    if !ProjectUnits.canon(real!).hasPrefix(rootCanon + "/"),
                       let mt = try? fm.attributesOfItem(atPath: real!)[.modificationDate] as? Date,
                       case .found(let u) = insideLoc().locate(originalPath: m.path, modTime: mt), ProjectUnits.canon(u.path).hasPrefix(rootCanon + "/") { real = u.standardizedFileURL.path }
                } else if case .nameOnly(let us) = loc().locate(originalPath: m.path, modTime: nil), us.count == 1 {
                    real = us[0].standardizedFileURL.path
                    warnings.append("XML: \(m.name) غير موجود في مساره، وُجدت نسخة وحيدة بنفس الاسم: \(us[0].path)")
                }
                if let r = real { xmlUsed.insert(r.nfc); resolved[m.path] = r; okCount += 1 }
                else {
                    missCount += 1
                    if missing[m.path] == nil { missing[m.path] = MissingMedia(referencedPath: m.path, project: "XML المونتير", usedOnTimeline: true, candidates: [], reason: "مستخدم في التسلسل لكنه غير موجود — وُضع جانباً") }
                }
            }
            usedReal = xmlUsed                                           // the XML replaces the project-derived answer
            importedReal.formUnion(xmlUsed)
            xmlSummary = "XML المونتير: \(media.count) ملف على التسلسلات — موجود \(okCount)، مفقود \(missCount) (فيديو \(media.filter { $0.kind == .video }.count)، صوت \(media.filter { $0.kind == .audio }.count)، صور \(media.filter { $0.kind == .image }.count))"
        }
        if let x = xmlSummary { warnings.insert(x, at: 0) }

        var refsByReal: [String: [String]] = [:]
        for (ref, r) in resolved { refsByReal[r.nfc, default: []].append(ref) }

        // ---- 3. destination for every file in the folder + every external referenced file
        var items: [ConsolidationItem] = []
        var taken: [String: String] = [:]           // lower(dest) -> source
        let internalPaths = Set(entries.map { (root + "/" + $0.relPath).nfc })
        for e in entries { taken[(root + "/" + e.relPath).lowerNFC] = root + "/" + e.relPath }   // nothing may land on an existing file

        func usage(of abs: String) -> UsageState {
            usedReal.contains(abs.nfc) ? .usedOnTimeline : (importedReal.contains(abs.nfc) ? .importedOnly : .notInProject)
        }

        var projectPlans: [ProjectRewritePlan] = []
        var backupCount = 0
        // two different projects may share a file name ("AOT Campaign.prproj" in two folders): every backup gets its own number
        func uniqueBackup(_ name: String) -> String { backupCount += 1; return backupDir + "/" + stamp + "/" + String(format: "%03d - ", backupCount) + name }
        let stamp = DateFormatter.stamp.string(from: Date())
        let backupDir = root + "/" + slot(.projectBackup).joined(separator: "/")

        // the Trash is unreliable on exFAT/FAT/NTFS disks (silently fails): never plan it there
        var cachePolicy = options.premiereCache
        if cachePolicy == .trash, let v = ExternalTrash.mountedVolumes().filter({ rootCanon.hasPrefix(ProjectUnits.canon($0.path)) }).max(by: { $0.path.count < $1.path.count }),
           ExternalTrash.riskyFS.contains(v.fs.lowercased()) {
            cachePolicy = .keep
            warnings.append("سلة المحذوفات لا تعمل على هذا القرص (\(v.fs)): تُبقى ملفات Premiere المؤقتة في مجلد خاص. اختر «حذف نهائي» لإزالتها.")
        }
        var tagCandidates: [ConsolidationTag] = []
        let unusedSlot: Slot = options.separateUnusedFolder ? .videoUnused : .videoUsed
        func add(source: String, relSub: [String], size: Int64, external: Bool) {
            let name = (source as NSString).lastPathComponent
            var isFootage = false
            let ext = (name as NSString).pathExtension.lowercased()
            let u = usage(of: source)
            var cat = ""; var dir: [String] = []; var note = ""; var attention = false
            let relForClass = source.hasPrefix(root + "/") ? String(source.dropFirst(root.count + 1)) : name
            let entry = FileEntry(relPath: relForClass, size: size, created: .distantPast, modified: .distantPast)
            let c = classifier.classify(entry)
            let isProject = ext == "prproj"
            if isProject {
                let e = entries.first { root + "/" + $0.relPath == source }
                let auto = e.map(isAuto) ?? false
                dir = auto ? slot(.projectAutosave) : slot(.project)
                cat = auto ? "مشروع (حفظ تلقائي)" : "مشروع Premiere"
            } else if source.lowercased().contains("captured and generated") {
                // voice-over recordings and generated media live here: real content, kept with the project
                dir = slot(.project) + relSub; cat = "تسجيلات وملفات مولَّدة من Premiere"
            } else if c.category == .cache || isPremiereCache(source) {
                if cachePolicy != .keep {
                    items.append(ConsolidationItem(action: cachePolicy == .trash ? .trash : .delete, source: source, destination: "", size: size,
                                                   category: "ملف Premiere مؤقت", usage: u, note: "يُعاد إنشاؤه تلقائياً عند فتح المشروع", needsAttention: false))
                    return
                }
                dir = slot(.projectCache) + relSub; cat = "ملف Premiere مؤقت"
            } else {
                switch c.category {
                case .video, .render:
                    if u != .notInProject || external {
                        dir = slot(u == .usedOnTimeline ? .videoUsed : unusedSlot) + camera(name) + relSub
                        isFootage = !profile.sidecarExtensions.contains(ext)
                        cat = u == .usedOnTimeline ? "فيديو مستخدم" : "فيديو غير مستخدم"
                        if u == .importedOnly { note = "مستورد في المشروع لكنه ليس على التايملاين" }
                    } else if c.category == .render {
                        dir = slot(.render) + relSub; cat = "رندر"; note = "فيديو خارج المشروع ولا يشبه لقطة كاميرا: يُعدّ مخرَجاً نهائياً"; attention = true
                    } else {
                        dir = slot(unusedSlot) + camera(name) + relSub; cat = "فيديو غير مستخدم"
                        isFootage = !profile.sidecarExtensions.contains(ext)
                    }
                    if profile.sidecarExtensions.contains(ext) { cat += " (ملف مرافق)" }
                case .audio:
                    dir = (options.splitAudioUsage ? slot(u == .usedOnTimeline ? .audioUsed : .audioUnused) : slot(.audio)) + relSub
                    cat = "صوت"
                case .photo:
                    if ["arw", "cr2", "cr3", "nef", "dng", "raf", "orf", "rw2", "xmp", "acr"].contains(ext) {
                        dir = slot(.photoRaw) + relSub; cat = "صورة RAW"
                    } else {
                        let k = ImageClassifier.classify(URL(fileURLWithPath: source))
                        dir = slot(k.kind.slot); cat = "صورة: " + k.kind.slot.title; note = k.why; attention = !k.sure
                    }
                case .project:
                    let k = ImageClassifier.designExt.contains(ext)
                    dir = k ? slot(.photoDesign) : slot(.project) + relSub
                    cat = k ? "ملف تصميم" : "ملف مشروع مرتبط"
                default:
                    return   // unknown types stay where they are
                }
            }
            if u == .usedOnTimeline && !isProject { note = note.isEmpty ? "مستخدم على التايملاين" : note }
            var finalName = name
            if !isProject, !profile.sidecarExtensions.contains(ext), let n = profile.naming.render(name: name, values: namingValues(source)), n.utf8.count <= profile.maxNameBytes { finalName = n }
            if isFootage && options.markUnusedInName { finalName = markedName(finalName, unused: u != .usedOnTimeline) }
            var dest = ([root] + dir + [finalName]).joined(separator: "/").nfc
            func wantedTag() -> FinderTag? { isFootage ? (u == .usedOnTimeline ? options.usedTag : options.unusedTag) : nil }
            if dest.lowerNFC == source.lowerNFC {                             // already in place
                if let t = wantedTag() { tagCandidates.append(ConsolidationTag(path: source, tag: t)) }
                return
            }
            var n = 2
            while let owner = taken[dest.lowerNFC], owner != source {
                let base = (finalName as NSString).deletingPathExtension
                dest = ([root] + dir + ["\(base) (\(n)).\((finalName as NSString).pathExtension)"]).joined(separator: "/").nfc; n += 1
                attention = true; note += (note.isEmpty ? "" : " — ") + "تعارض اسم: أُضيفت لاحقة"
            }
            taken[dest.lowerNFC] = source
            if let t = wantedTag() { tagCandidates.append(ConsolidationTag(path: dest, tag: t)) }
            if isProject {
                projectPlans.append(ProjectRewritePlan(original: source, destination: dest,
                    backup: uniqueBackup(name),
                    mediaTotal: infos.first { root + "/" + $0.0.relPath == source }?.1.media.count ?? 0,
                    mediaUsed: infos.first { root + "/" + $0.0.relPath == source }?.1.media.filter { $0.usedOnTimeline }.count ?? 0,
                    isAutosave: cat.contains("تلقائي")))
            }
            items.append(ConsolidationItem(action: external ? .copy : .move, source: source, destination: dest, size: size, category: cat,
                                           usage: u, note: external ? ("من خارج المجلد: \((source as NSString).deletingLastPathComponent) — " + note) : note,
                                           needsAttention: attention, referencedAs: refsByReal[source.nfc] ?? []))
        }

        // projects that are already in place still need relinking (their media may move)
        for e in entries {
            let abs = root + "/" + e.relPath
            add(source: abs, relSub: subfolders(of: e), size: e.size, external: false)
        }
        for (e, _) in infos where !projectPlans.contains(where: { $0.original == root + "/" + e.relPath }) {
            let abs = root + "/" + e.relPath
            projectPlans.append(ProjectRewritePlan(original: abs, destination: abs, backup: uniqueBackup(e.name),
                                                   mediaTotal: infos.first { $0.0.relPath == e.relPath }!.1.media.count,
                                                   mediaUsed: infos.first { $0.0.relPath == e.relPath }!.1.media.filter { $0.usedOnTimeline }.count, isAutosave: isAuto(e)))
        }
        // external media (outside the folder) → copied in
        for real in Set(resolved.values.map { $0.nfc }) where !internalPaths.contains(real) && !real.hasPrefix(root + "/") {
            let size = Int64((try? fm.attributesOfItem(atPath: real)[.size] as? Int) ?? 0)
            add(source: real, relSub: [], size: size, external: true)
        }
        // relinked-in-folder files that were found by the locator under a different name are handled as internal moves above
        let referencedExternalAliases = resolved.filter { !fm.fileExists(atPath: $0.key) && $0.value.hasPrefix(root + "/") }
        if !referencedExternalAliases.isEmpty { warnings.append("أُعيد ربط \(referencedExternalAliases.count) ملفاً كان مفقوداً (وُجد بالاسم وتاريخ التعديل)") }
        for i in items.indices {
            // make sure moved internal files carry every reference that resolved to them
            items[i].referencedAs = refsByReal[items[i].source.nfc] ?? []
        }
        // sidecars (C0001M01.XML, DSC0001.xmp…) follow the media file they belong to
        let sidecarExt = profile.sidecarExtensions
        func key(_ path: String) -> String {
            let d = (path as NSString).deletingLastPathComponent
            var stem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            stem = stem.replacingOccurrences(of: "M\\d{2}$", with: "", options: .regularExpression)
            return (d + "|" + stem).lowerNFC
        }
        var mediaDest: [String: (String, UsageState)] = [:]
        let itemBySource = Dictionary(items.map { ($0.source, $0) }, uniquingKeysWith: { a, _ in a })
        for e in entries where !sidecarExt.contains(e.ext) {
            let src = root + "/" + e.relPath
            if let it = itemBySource[src] { mediaDest[key(src)] = ((it.destination as NSString).deletingLastPathComponent, it.usage) }
            else { mediaDest[key(src)] = ((src as NSString).deletingLastPathComponent, usage(of: src)) }   // already in place
        }
        for e in entries where sidecarExt.contains(e.ext) {
            let src = root + "/" + e.relPath
            guard let (dir, u) = mediaDest[key(src)] else { continue }
            let dest = (dir + "/" + e.name).nfc
            if let i = items.firstIndex(where: { $0.source == src }) {
                taken.removeValue(forKey: items[i].destination.lowerNFC)
                if taken[dest.lowerNFC] == nil || taken[dest.lowerNFC] == src { items[i].destination = dest; items[i].usage = u; taken[dest.lowerNFC] = src }
            } else if dest.lowerNFC != src.lowerNFC && taken[dest.lowerNFC] == nil {
                items.append(ConsolidationItem(action: .move, source: src, destination: dest, size: e.size, category: "ملف مرافق", usage: u, note: "يتبع لقطته", needsAttention: false))
                taken[dest.lowerNFC] = src
            }
        }
        items.removeAll { $0.source.lowerNFC == $0.destination.lowerNFC }

        if !missing.isEmpty { warnings.append("\(missing.count) ملفاً مفقوداً لم يُعثر عليه بثقة: سيبقى في المشروع كملف غير متصل (Offline)") }
        let free = (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? 0
        let need = items.filter { $0.action == .copy }.reduce(Int64(0)) { $0 + $1.size }
        if need > 0 && Int64(free) < need + need / 20 { warnings.append("المساحة الحرة غير كافية لنسخ الملفات الخارجية (\(ByteCountFormatter.string(fromByteCount: need, countStyle: .file)))") }

        // ---- other projects (outside this folder) that point at files being moved must follow them
        if !options.relatedRoots.isEmpty || !options.excludedSubfolders.isEmpty {
            progress?("البحث عن مشاريع أخرى تستخدم نفس الملفات…")
            let movedSources = Dictionary(items.filter { $0.action == .move }.map { ($0.source.nfc, $0.destination) }, uniquingKeysWith: { a, _ in a })
            var extIndex = 0
            var seenExternal = Set<String>()
            for pu in ProjectUnits.findProjects(in: (options.relatedRoots + options.excludedSubfolders).map { URL(fileURLWithPath: $0) }, excluding: folder,
                                                keeping: options.excludedSubfolders.map { URL(fileURLWithPath: $0) }) {
                guard seenExternal.insert(ProjectUnits.canon(pu.path)).inserted else { continue }      // reachable through two search paths
                guard let info = try? PremiereProject.analyze(url: pu) else { continue }
                let hits = info.media.compactMap { $0.path }.filter { movedSources[$0.nfc] != nil }
                guard !hits.isEmpty else { continue }
                extIndex += 1
                for h in hits { resolved[h] = h }                              // identity: the executor maps it to the new location
                projectPlans.append(ProjectRewritePlan(original: pu.path, destination: pu.path,
                    backup: backupDir + "/" + stamp + "/external/\(String(format: "%02d", extIndex)) - " + pu.lastPathComponent,
                    mediaTotal: info.media.count, mediaUsed: info.media.filter { $0.usedOnTimeline }.count, isAutosave: false, external: true))
                warnings.append("مشروع خارج المجلد يستخدم \(hits.count) من هذه الملفات وسيُعاد ربطه بعد نسخة احتياطية: \(pu.path)")
            }
        }

        items.sort { ($0.destination) < ($1.destination) }
        let targets = profile.structure.allPaths.filter { $0.last != backupFolderName }.map { root + "/" + $0.joined(separator: "/") }
        return ConsolidationPlan(folder: root, items: items, projects: projectPlans.sorted { $0.original < $1.original },
                                 missing: missing.values.sorted { $0.referencedPath < $1.referencedPath }, warnings: warnings, resolved: resolved, targetFolders: targets, removeEmptyFolders: options.removeEmptyFolders,
                                 tags: tagCandidates.isEmpty ? nil : tagCandidates,
                                 untouchedUnits: options.excludedSubfolders.isEmpty ? nil : options.excludedSubfolders)
    }

    /// Sub-folders kept below the category folder (camera folders, day folders…), without our own
    /// structure names or meaningless wrappers — so running twice never nests folders deeper.
    func subfolders(of e: FileEntry) -> [String] {
        let ours = profile.structure.allNames
        return e.parentComponents.filter { c in
            !ours.contains(c) && !profile.wrapperFolderNames.contains(c) && !profile.wrapperFolderNames.contains(c.lowercased())
                && !CameraGroup.isGroupFolder(c) && c != CameraGroup.otherName && !RawWrapper.matches(c)
        }
    }

    func camera(_ fileName: String) -> [String] {
        guard options.groupByCamera else { return [] }
        var stem = (fileName as NSString).deletingPathExtension
        stem = stem.replacingOccurrences(of: ConsolidationOptions.unusedSuffix, with: "")
        return [CameraGroup.folderName(stem: stem)]
    }

    /// "C0001.MP4" ⇄ "C0001 - غير مستخدم.MP4": the marker follows the file's real state, never stacks.
    func markedName(_ name: String, unused: Bool) -> String {
        let ext = (name as NSString).pathExtension
        var stem = (name as NSString).deletingPathExtension.replacingOccurrences(of: ConsolidationOptions.unusedSuffix, with: "")
        if unused { stem += ConsolidationOptions.unusedSuffix }
        return ext.isEmpty ? stem : stem + "." + ext
    }

    func namingValues(_ source: String) -> [String: String] {
        let plain = folder.lastPathComponent.replacingOccurrences(of: "^\\d+\\s*-\\s*", with: "", options: .regularExpression)
        var v = ["{المجلد}": plain, "{الأب}": folder.deletingLastPathComponent().lastPathComponent]
        if let m = profile.schedule.first(where: { plain.contains($0.city) }) { v["{المدينة}"] = m.city; v["{المبادرة}"] = m.initiative }
        if let d = try? FileManager.default.attributesOfItem(atPath: source)[.creationDate] as? Date {
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); v["{التاريخ}"] = f.string(from: d)
        }
        return v
    }

    func isPremiereCache(_ p: String) -> Bool {
        let l = p.lowercased()
        if p.split(separator: "/").contains(where: { c in
            let x = c.lowercased()
            return (x.hasPrefix("adobe premiere pro") || x.hasPrefix("adobe after effects") || x.hasPrefix("adobe media encoder")) && !x.contains("auto-save")
        }) { return true }
        return l.contains("/media cache") || l.contains("adobe premiere pro video previews") || l.contains("adobe premiere pro audio previews")
            || l.hasSuffix(".cfa") || l.hasSuffix(".pek") || l.contains("/peak files")
    }
}
