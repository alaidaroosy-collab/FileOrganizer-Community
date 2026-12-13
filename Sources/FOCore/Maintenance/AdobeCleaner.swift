import Foundation

/// How safe it is to remove an Adobe location.
public enum CacheLevel: String, Codable, Sendable, CaseIterable {
    /// Regenerated automatically by the app, no user work inside. Proposed and ticked by default.
    case safe
    /// Regenerated, but it costs time (previews, downloaded AI models). Proposed, NOT ticked.
    case optional
    /// User work or settings (auto-saves, catalogs, templates, plugins data, your own folders). Shown only, never removable here.
    case protected

    public var title: String {
        switch self {
        case .safe: return "كاش آمن (يُعاد إنشاؤه تلقائياً)"
        case .optional: return "اختياري (يُعاد إنشاؤه لكن يأخذ وقتاً)"
        case .protected: return "محمي (عمل أو إعدادات — للعرض فقط)"
        }
    }
}

public struct AdobeItem: Codable, Identifiable, Hashable, Sendable {
    public var id: String { path }
    public var path: String
    public var title: String
    public var level: CacheLevel
    public var note: String
    public var size: Int64
    public var files: Int
    public var images: Int            // image files found inside (copies of pictures)
    public var blockingApps: [String] // bundle-id prefixes that must be closed
    public var external: Bool         // on an external disk → goes to a review folder, not the Trash
    public var enabled: Bool
}

/// Finds Adobe caches and leftovers — only in locations on an explicit allow-list.
/// Anything not on the list is never proposed for removal.
public enum AdobeCleaner {
    struct Rule { var path: String; var title: String; var level: CacheLevel; var apps: [String]; var note: String }

    static let premiere = ["com.adobe.premierepro", "com.adobe.aftereffects", "com.adobe.ame", "com.adobe.audition"]
    static let lightroom = ["com.adobe.lightroomclassic", "com.adobe.lightroom"]
    static let cameraRaw = ["com.adobe.photoshop", "com.adobe.lightroomclassic", "com.adobe.bridge"]

    /// Paths relative to the home folder. `*` matches one path component.
    static let rules: [Rule] = [
        Rule(path: "Library/Application Support/Adobe/Common/Media Cache Files", title: "كاش الوسائط (Premiere/After Effects/Media Encoder)", level: .safe, apps: premiere, note: "نسخ مؤقتة من الصوت والصور لتسريع العرض — يُعاد إنشاؤها عند فتح المشروع"),
        Rule(path: "Library/Application Support/Adobe/Common/Media Cache", title: "قاعدة بيانات كاش الوسائط", level: .safe, apps: premiere, note: "فهرس الكاش — يُعاد إنشاؤه"),
        Rule(path: "Library/Application Support/Adobe/Common/Peak Files", title: "ملفات موجات الصوت (Peak)", level: .safe, apps: premiere, note: "رسم موجة الصوت — يُعاد إنشاؤه"),
        Rule(path: "Library/Application Support/Adobe/Common/Analyzer Cache Files", title: "كاش التحليل", level: .safe, apps: premiere, note: "نتائج تحليل المقاطع — يُعاد إنشاؤها"),
        Rule(path: "Library/Application Support/Adobe/Common/Metadata Cache", title: "كاش البيانات الوصفية", level: .optional, apps: premiere, note: "يُعاد إنشاؤه عند فتح الملفات"),
        Rule(path: "Library/Caches/Adobe/CCX Welcome", title: "صور وفيديوهات شاشة ترحيب Creative Cloud", level: .safe, apps: ["com.adobe.acc"], note: "مواد عرض تنزّلها أدوبي — تُعاد عند الحاجة"),
        Rule(path: "Library/Caches/Adobe/typequest", title: "كاش البحث عن الخطوط", level: .optional, apps: [], note: "يُعاد إنشاؤه"),
        Rule(path: "Library/Caches/Adobe/After Effects", title: "كاش After Effects", level: .safe, apps: ["com.adobe.aftereffects"], note: "Disk Cache — يُعاد إنشاؤه"),
        Rule(path: "Library/Caches/com.adobe.*", title: "كاش تطبيق أدوبي", level: .safe, apps: [], note: "كاش نظام خاص بالتطبيق"),
        Rule(path: "Library/Caches/Adobe Camera Raw*", title: "كاش Camera Raw", level: .safe, apps: cameraRaw, note: "يُعاد إنشاؤه"),
        Rule(path: "Library/Logs/Adobe", title: "سجلات أدوبي (Logs)", level: .safe, apps: [], note: "ملفات سجل فقط"),
        Rule(path: "Library/Application Support/Adobe/CameraRaw/ModelZoo", title: "نماذج الذكاء الاصطناعي لـ Camera Raw", level: .optional, apps: cameraRaw, note: "تُنزَّل من جديد عند استخدام ميزات AI"),
        Rule(path: "Pictures/Lightroom/*Previews.lrdata", title: "معاينات Lightroom", level: .optional, apps: lightroom, note: "تُعاد عند التصفح — الكتالوج نفسه لا يُمس"),
        Rule(path: "Pictures/*/*Previews.lrdata", title: "معاينات Lightroom", level: .optional, apps: lightroom, note: "تُعاد عند التصفح — الكتالوج نفسه لا يُمس"),
        // protected — shown so you know they exist, never removable from here
        Rule(path: "Documents/Adobe", title: "مجلد أدوبي في المستندات", level: .protected, apps: [], note: "حفظ تلقائي وإعدادات وملفاتك — لا يُمس"),
        Rule(path: "Pictures/Lightroom/*.lrcat*", title: "كتالوج Lightroom", level: .protected, apps: [], note: "كل تعديلاتك — لا يُمس"),
        Rule(path: "Pictures/Lightroom/Old Lightroom Catalogs", title: "نسخ كتالوجات Lightroom قديمة", level: .protected, apps: [], note: "نسخ احتياطية — راجعها يدوياً"),
        Rule(path: "Library/Application Support/Adobe/Common/Motion Graphics Templates", title: "قوالب الموشن جرافيك", level: .protected, apps: [], note: "قوالبك المثبّتة"),
        Rule(path: "Library/Application Support/Adobe/UXP/PluginsStorage", title: "بيانات الإضافات (Plugins)", level: .protected, apps: [], note: "قد تحوي صوراً أو إعدادات إضافات"),
        Rule(path: "Library/Application Support/Adobe/Creative Cloud Libraries", title: "مكتبات Creative Cloud", level: .protected, apps: [], note: "أصولك في المكتبات"),
        Rule(path: "Library/Application Support/Adobe/*/AutoRecover", title: "استرجاع Photoshop التلقائي", level: .protected, apps: [], note: "قد يحوي عملاً غير محفوظ"),
    ]

    /// Folder / file names that are Adobe caches wherever they appear on a project disk.
    public static let externalCacheFolders: Set<String> = ["Adobe Premiere Pro Video Previews", "Adobe Premiere Pro Audio Previews", "Media Cache Files", "Media Cache",
                                                           "Peak Files", "Adobe After Effects Disk Cache", "Analyzer Cache Files"]
    public static let externalCacheExt: Set<String> = ["pek", "cfa", "ims", "mcdb", "mfdc", "prmdc2"]
    public static let imageExt: Set<String> = ["jpg", "jpeg", "png", "tif", "tiff", "psd", "psb", "heic", "webp", "gif"]

    // MARK: scan

    public static func scanSystem(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [AdobeItem] {
        var out: [AdobeItem] = []
        var seen = Set<String>()
        for r in rules {
            for u in expand(r.path, under: home) where !seen.contains(u.path) {
                // a protected rule never hides a more specific removable rule already listed, and vice versa
                seen.insert(u.path)
                let st = stats(u)
                if st.size == 0 && st.files == 0 && r.level != .protected { continue }
                var title = r.title
                if r.path.contains("*") { title += " — " + u.lastPathComponent }
                out.append(AdobeItem(path: u.path, title: title, level: r.level, note: r.note, size: st.size, files: st.files, images: st.images,
                                     blockingApps: r.apps.isEmpty && u.lastPathComponent.hasPrefix("com.adobe.") ? [appPrefix(u.lastPathComponent)] : r.apps,
                                     external: false, enabled: r.level == .safe))
            }
        }
        return out.sorted { ($0.level.order, -$0.size) < ($1.level.order, -$1.size) }
    }

    /// Adobe cache folders/files left on a project disk (previews, media cache, .pek/.cfa…).
    public static func scanExternal(root: URL) -> [AdobeItem] {
        var out: [AdobeItem] = []
        let fm = FileManager.default
        guard let en = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey], options: [.skipsPackageDescendants]) else { return [] }
        var looseCount = 0, looseSize: Int64 = 0
        for case let u as URL in en {
            let n = u.lastPathComponent
            if n == ".fileorganizer" || n == ".Trashes" || n == ".Spotlight-V100" || n == ".fseventsd" { en.skipDescendants(); continue }
            let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir, externalCacheFolders.contains(n) {
                let st = stats(u)
                out.append(AdobeItem(path: u.path, title: n, level: .safe, note: "مجلد كاش أدوبي داخل القرص — يُعاد إنشاؤه", size: st.size, files: st.files, images: st.images,
                                     blockingApps: premiere, external: true, enabled: true))
                en.skipDescendants(); continue
            }
            if !isDir, externalCacheExt.contains(u.pathExtension.lowercased()) {
                let s = Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                out.append(AdobeItem(path: u.path, title: n, level: .safe, note: "ملف كاش أدوبي (.\(u.pathExtension))", size: s, files: 1, images: 0,
                                     blockingApps: premiere, external: true, enabled: true))
                looseCount += 1; looseSize += s
            }
        }
        return out.sorted { $0.size > $1.size }
    }

    /// Image files sitting inside a location (to see the picture copies that apps keep).
    public static func images(in path: String, limit: Int = 400) -> [URL] {
        var out: [URL] = []
        guard let en = FileManager.default.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: [.fileSizeKey], options: [.skipsPackageDescendants]) else { return [] }
        for case let u as URL in en where imageExt.contains(u.pathExtension.lowercased()) {
            if ((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) < 20_000 { continue }   // icons / UI bits
            out.append(u); if out.count >= limit { break }
        }
        return out
    }

    // MARK: helpers

    static func appPrefix(_ cacheFolder: String) -> String {
        // com.adobe.PremiereProBeta.27 → com.adobe.premiereprobeta
        let parts = cacheFolder.lowercased().split(separator: ".")
        return parts.prefix(3).joined(separator: ".")
    }

    static func expand(_ pattern: String, under base: URL) -> [URL] {
        var cur = [base]
        for comp in pattern.split(separator: "/").map(String.init) {
            var next: [URL] = []
            for d in cur {
                if comp.contains("*") {
                    let re = "^" + NSRegularExpression.escapedPattern(for: comp).replacingOccurrences(of: "\\*", with: ".*") + "$"
                    let items = (try? FileManager.default.contentsOfDirectory(atPath: d.path)) ?? []
                    for i in items.sorted() where i.range(of: re, options: [.regularExpression, .caseInsensitive]) != nil { next.append(d.appendingPathComponent(i)) }
                } else {
                    let u = d.appendingPathComponent(comp)
                    if FileManager.default.fileExists(atPath: u.path) { next.append(u) }
                }
            }
            cur = next
        }
        return cur
    }

    static func stats(_ u: URL) -> (size: Int64, files: Int, images: Int) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir) else { return (0, 0, 0) }
        if !isDir.boolValue {
            let s = Int64((try? u.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
            return (s, 1, imageExt.contains(u.pathExtension.lowercased()) ? 1 : 0)
        }
        var size: Int64 = 0, files = 0, images = 0
        guard let en = FileManager.default.enumerator(at: u, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey]) else { return (0, 0, 0) }
        for case let f as URL in en {
            guard let v = try? f.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey]), v.isRegularFile == true else { continue }
            size += Int64(v.totalFileAllocatedSize ?? 0); files += 1
            if imageExt.contains(f.pathExtension.lowercased()) { images += 1 }
        }
        return (size, files, images)
    }

    /// Adobe creative apps that are running now (their caches must not be touched).
    public static func runningAdobeApps(bundleIDs: [String]) -> [String] {
        bundleIDs.filter { $0.lowercased().hasPrefix("com.adobe.") }
            .filter { id in !["com.adobe.acc", "com.adobe.coresync", "com.adobe.adobe", "com.adobe.ccx", "com.adobe.accmac"].contains(where: { id.lowercased().hasPrefix($0) }) }
    }
}

extension CacheLevel { var order: Int { self == .safe ? 0 : self == .optional ? 1 : 2 } }

// MARK: - removal (Trash for the system disk, review folder for external disks) with undo

public struct CleanupJournalEntry: Codable, Sendable { public var from: String; public var to: String; public var size: Int64; public var viaTrash: Bool }

public enum AdobeCleanupExecutor {
    public static var journalRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("FileOrganizer/journals", isDirectory: true)
    }

    /// Returns problems that block execution (running apps, protected items, paths gone).
    public static func preflight(_ items: [AdobeItem], running: [String]) -> [String] {
        var p: [String] = []
        for i in items where i.enabled {
            if i.level == .protected { p.append("عنصر محمي لا يُزال: \(i.title)") }
            if !FileManager.default.fileExists(atPath: i.path) { p.append("لم يعد موجوداً: \(i.path)") }
            let lowered = running.map { $0.lowercased() }
            if let app = i.blockingApps.first(where: { pre in lowered.contains { $0.hasPrefix(pre) } }) {
                p.append("أغلق \(app) قبل تنظيف: \(i.title)")
            }
        }
        return p
    }

    public static func apply(_ items: [AdobeItem], running: [String], reviewFolderName: String = "ملفات للمراجعة - كاش أدوبي", reviewBase: URL? = nil) throws -> (done: Int, freed: Int64, journal: URL, problems: [String]) {
        let pre = preflight(items, running: running)
        if !pre.isEmpty { throw ExecutorError.preflight(pre) }
        let fm = FileManager.default
        let dir = journalRoot.appendingPathComponent("adobe-" + DateFormatter.stamp.string(from: Date()), isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var log: [CleanupJournalEntry] = []; var problems: [String] = []; var freed: Int64 = 0
        for i in items where i.enabled {
            let src = URL(fileURLWithPath: i.path)
            do {
                if i.external {
                    // on exFAT disks the Trash is unreliable: move to a review folder at the disk root instead
                    guard let vol = try src.resourceValues(forKeys: [.volumeURLKey]).volume else { throw NSError(domain: "FO", code: 5) }
                    let base = reviewBase ?? vol
                    guard fm.isWritableFile(atPath: base.path) else {
                        throw NSError(domain: "FO", code: 6, userInfo: [NSLocalizedDescriptionKey: "لا يمكن إنشاء مجلد المراجعة في \(base.path)"])
                    }
                    let rel = String(src.path.dropFirst(vol.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    let dest = base.appendingPathComponent(reviewFolderName).appendingPathComponent(rel)
                    if fm.fileExists(atPath: dest.path) { problems.append("موجود مسبقاً في المراجعة: \(dest.path)"); continue }
                    try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.moveItem(at: src, to: dest)
                    log.append(CleanupJournalEntry(from: src.path, to: dest.path, size: i.size, viaTrash: false))
                } else {
                    var out: NSURL?
                    try fm.trashItem(at: src, resultingItemURL: &out)
                    log.append(CleanupJournalEntry(from: src.path, to: (out as URL?)?.path ?? "", size: i.size, viaTrash: true))
                }
                freed += i.size
                let e = JSONEncoder(); e.outputFormatting = .prettyPrinted
                try e.encode(log).write(to: dir.appendingPathComponent("journal.json"))
            } catch { problems.append("\(i.title): \(error.localizedDescription)"); break }
        }
        return (log.count, freed, dir, problems)
    }

    public static func undo(journal dir: URL) -> (restored: Int, problems: [String]) {
        guard let d = try? Data(contentsOf: dir.appendingPathComponent("journal.json")), let log = try? JSONDecoder().decode([CleanupJournalEntry].self, from: d) else { return (0, ["تعذّر قراءة السجل"]) }
        var n = 0; var p: [String] = []
        for e in log.reversed() {
            let fm = FileManager.default
            guard !e.to.isEmpty, fm.fileExists(atPath: e.to) else { p.append("لم يعد موجوداً (ربما أُفرغت السلة): \(e.from)"); continue }
            if fm.fileExists(atPath: e.from) { p.append("المكان الأصلي مشغول: \(e.from)"); continue }
            do { try fm.createDirectory(atPath: (e.from as NSString).deletingLastPathComponent, withIntermediateDirectories: true); try fm.moveItem(atPath: e.to, toPath: e.from); n += 1 }
            catch { p.append("\(e.from): \(error.localizedDescription)") }
        }
        return (n, p)
    }
}
