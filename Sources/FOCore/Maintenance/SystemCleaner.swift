import Foundation
import AppKit

/// Leftovers of apps and old installers in the *user's* space. Rules:
/// - never touches macOS itself (/System, /usr, /private, SIP areas) nor Apple's own caches (macOS manages them);
/// - never needs an administrator password;
/// - an item whose app is running is excluded automatically;
/// - everything goes to the Trash (restorable), with a journal for undo.
public enum SystemCleaner {
    /// Caches that belong to macOS itself even though their names do not start with com.apple.
    static let appleNames: Set<String> = ["geoservices", "passkit", "animoji", "cloudkit", "familycircle", "log", "metadata", "com.crashlytics",
                                          "ssu", "applepay", "siri", "mapkit", "askpermission", "vtdecoderxpcservice", "icloud", "safari"]

    public static func scan(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                            installedApps: [AppInfo]? = nil,
                            installedBundleIDs: Set<String>? = nil,
                            runningBundleIDs: Set<String> = []) -> [AdobeItem] {
        let installedBundleIDs = installedBundleIDs ?? Set((installedApps ?? AppUsage.installedApps(computeSize: false)).map { $0.bundleID.lowercased() })
        var out: [AdobeItem] = []
        let fm = FileManager.default
        let lib = home.appendingPathComponent("Library")
        func add(_ u: URL, _ title: String, _ level: CacheLevel, _ note: String, apps: [String] = []) {
            let st = AdobeCleaner.stats(u)
            guard st.size > 0 || st.files > 0 else { return }
            let running = apps.contains { a in runningBundleIDs.contains { $0.lowercased().hasPrefix(a.lowercased()) } }
            out.append(AdobeItem(path: u.path, title: title, level: level, note: running ? "مستثنى: البرنامج يعمل الآن" : note, size: st.size, files: st.files,
                                 images: st.images, blockingApps: apps, external: false, enabled: level == .safe && !running))
        }
        func isAppleOrAdobe(_ n: String) -> Bool { let l = n.lowercased(); return l.hasPrefix("com.apple.") || l.hasPrefix("com.adobe.") || l.hasPrefix("adobe") || l.hasPrefix("group.com.apple") }
        func looksLikeBundleID(_ n: String) -> Bool { n.range(of: "^[A-Za-z0-9-]+(\\.[A-Za-z0-9-]+){2,}$", options: .regularExpression) != nil }

        // 1. caches of third-party apps (Apple & Adobe excluded here)
        //    safe  = the folder belongs to a known app (bundle id or app name) or a known developer tool
        //    optional (not ticked) = we cannot tell which program owns it
        let caches = lib.appendingPathComponent("Caches")
        let apps = installedApps ?? AppUsage.installedApps(computeSize: false)
        let devTools: Set<String> = ["pip", "homebrew", "node-gyp", "npm", "yarn", "pnpm", "org.swift.swiftpm", "cocoapods", "go-build", "typescript"]
        for n in ((try? fm.contentsOfDirectory(atPath: caches.path)) ?? []).sorted()
        where !n.hasPrefix(".") && !isAppleOrAdobe(n) && !appleNames.contains(n.lowercased()) && !n.lowercased().contains("fileorganizer") {
            let u = caches.appendingPathComponent(n)
            if looksLikeBundleID(n) {
                add(u, "كاش: \(n)", .safe, "ملفات مؤقتة يعيد البرنامج إنشاءها", apps: [n])
            } else if n.count >= 4, let owner = apps.first(where: { $0.name.lowercased().contains(n.lowercased()) }) {
                // strong match: the cache name is part of the app name ("Google" → "Google Chrome")
                add(u, "كاش: \(n) (\(owner.name))", .safe, "ملفات مؤقتة يعيد البرنامج إنشاءها", apps: [owner.bundleID])
            } else if let owner = apps.first(where: { a in
                let tokens = Set(n.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
                return a.name.count >= 4 && tokens.contains(a.name.lowercased()) }) {
                // weak match (a word of the name equals an app name): shown, but not ticked
                add(u, "كاش: \(n) (ربما \(owner.name))", .optional, "قد يخص أداة أخرى تعمل الآن — راجعه قبل النقل", apps: [owner.bundleID])
            } else if devTools.contains(n.lowercased()) {
                add(u, "كاش أداة برمجة: \(n)", .safe, "تنزيلات مؤقتة تُعاد عند الحاجة")
            } else {
                add(u, "كاش: \(n)", .optional, "لا نعرف البرنامج المالك بدقة — راجعه قبل النقل")
            }
        }
        // 2. logs & crash reports of the user
        for n in ((try? fm.contentsOfDirectory(atPath: lib.appendingPathComponent("Logs").path)) ?? []).sorted() where !n.hasPrefix(".") && !isAppleOrAdobe(n) && n != "Adobe" {
            add(lib.appendingPathComponent("Logs/\(n)"), "سجلات: \(n)", .safe, "ملفات سجل فقط")
        }
        add(lib.appendingPathComponent("Logs/DiagnosticReports"), "تقارير الأعطال القديمة", .safe, "تقارير انهيار البرامج — لا يحتاجها النظام")
        // 3. developer leftovers (Xcode) — regenerated on the next build
        add(lib.appendingPathComponent("Developer/Xcode/DerivedData"), "Xcode: ملفات البناء المؤقتة (DerivedData)", .safe, "تُعاد عند البناء التالي")
        add(lib.appendingPathComponent("Developer/CoreSimulator/Caches"), "Xcode: كاش المحاكي", .safe, "يُعاد تلقائياً")
        add(lib.appendingPathComponent("Developer/Xcode/iOS DeviceSupport"), "Xcode: ملفات دعم أجهزة iOS قديمة", .optional, "تُنزَّل من جديد عند توصيل الجهاز")
        add(lib.appendingPathComponent("Developer/Xcode/Archives"), "Xcode: أرشيفات التطبيقات", .protected, "قد تحتاجها لنشر نسخة — لا تُمس من هنا")
        // 4. leftovers of apps that are no longer installed (preferences, saved state, containers, support)
        let places: [(String, String)] = [("Saved Application State", "حالة نوافذ محفوظة"), ("Preferences", "إعدادات"), ("Containers", "بيانات"), ("Application Support", "ملفات دعم"), ("HTTPStorages", "بيانات تصفح")]
        for (dir, label) in places {
            let base = lib.appendingPathComponent(dir)
            for n in ((try? fm.contentsOfDirectory(atPath: base.path)) ?? []).sorted() where !n.hasPrefix(".") && !isAppleOrAdobe(n) {
                var id = n
                for suffix in [".savedState", ".plist", ".binarycookies"] where id.hasSuffix(suffix) { id = String(id.dropLast(suffix.count)) }
                guard looksLikeBundleID(id), !id.lowercased().hasPrefix("group."), !installedBundleIDs.contains(id.lowercased()) else { continue }
                // helpers/updaters have their own ids: skip if any installed app comes from the same vendor,
                // or if Launch Services still knows an app with this id anywhere on the Mac
                let vendor = id.lowercased().split(separator: ".").prefix(2).joined(separator: ".")
                if installedBundleIDs.contains(where: { $0.hasPrefix(vendor + ".") }) { continue }
                if NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil { continue }
                add(base.appendingPathComponent(n), "مخلفات برنامج محذوف: \(id)", .optional, "\(label) لبرنامج لم يعد مثبّتاً — راجعها قبل النقل")
            }
        }
        // 5. old macOS installers (big, re-downloadable from the App Store)
        for n in ((try? fm.contentsOfDirectory(atPath: "/Applications")) ?? []) where n.hasPrefix("Install macOS") && n.hasSuffix(".app") {
            add(URL(fileURLWithPath: "/Applications/\(n)"), "مثبّت نظام قديم: \(n)", .optional, "يُنزَّل من App Store عند الحاجة")
        }
        // 6. installers left in Downloads for more than 30 days
        let dl = home.appendingPathComponent("Downloads")
        let month = Date().addingTimeInterval(-30 * 86400)
        for n in ((try? fm.contentsOfDirectory(atPath: dl.path)) ?? []).sorted() where ["dmg", "pkg", "mpkg"].contains((n as NSString).pathExtension.lowercased()) {
            let u = dl.appendingPathComponent(n)
            if let d = try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, d < month {
                add(u, "ملف تثبيت قديم في التنزيلات: \(n)", .optional, "ملف تثبيت عمره أكثر من شهر")
            }
        }
        return out.sorted { ($0.level.order, -$0.size) < ($1.level.order, -$1.size) }
    }

    /// Bundle identifiers of every installed app (lower-cased), from the standard application folders.
    public static func installedBundleIDs() -> Set<String> {
        var ids = Set<String>()
        for a in AppUsage.installedApps(computeSize: false) { ids.insert(a.bundleID.lowercased()) }
        return ids
    }
}

// MARK: - apps not used for a long time

public struct AppInfo: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public var path: String
    public var name: String
    public var bundleID: String
    public var lastUsed: Date?
    public var added: Date?
    public var size: Int64
    public var isAdobe: Bool
    public var isApple: Bool
    public var daysUnused: Int? {
        guard let d = lastUsed ?? added else { return nil }
        return Int(Date().timeIntervalSince(d) / 86400)
    }
}

public enum AppUsage {
    /// Apps in /Applications and ~/Applications (one level of sub-folders, e.g. "Adobe Premiere Pro 2026/…app").
    public static func installedApps(computeSize: Bool = true) -> [AppInfo] {
        let fm = FileManager.default
        var roots = [URL(fileURLWithPath: "/Applications")]
        roots.append(fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications"))
        var apps: [URL] = []
        for r in roots {
            for n in (try? fm.contentsOfDirectory(atPath: r.path)) ?? [] {
                let u = r.appendingPathComponent(n)
                if n.hasSuffix(".app") { apps.append(u); continue }
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue {
                    for m in (try? fm.contentsOfDirectory(atPath: u.path)) ?? [] where m.hasSuffix(".app") { apps.append(u.appendingPathComponent(m)) }
                }
            }
        }
        var out = [AppInfo?](repeating: nil, count: apps.count)
        DispatchQueue.concurrentPerform(iterations: apps.count) { i in
            let u = apps[i]
            guard let b = Bundle(url: u), let id = b.bundleIdentifier else { return }
            let md = MDItemCreateWithURL(nil, u as CFURL)
            let last = md.flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date }
            let added = md.flatMap { MDItemCopyAttribute($0, kMDItemDateAdded) as? Date }
            let size = computeSize ? AdobeCleaner.stats(u).size : 0
            let name = (b.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ?? (b.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? u.deletingPathExtension().lastPathComponent
            out[i] = AppInfo(path: u.path, name: name, bundleID: id, lastUsed: last, added: added, size: size,
                             isAdobe: id.lowercased().hasPrefix("com.adobe."), isApple: id.lowercased().hasPrefix("com.apple."))
        }
        return out.compactMap { $0 }.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
    }

    /// Apps unused for at least `days` (never Apple's own apps, never this app).
    public static func stale(_ apps: [AppInfo], days: Int) -> [AppInfo] {
        apps.filter { !$0.isApple && !$0.bundleID.lowercased().contains("fileorganizer") && ($0.daysUnused ?? 0) >= days }
            .sorted { $0.size > $1.size }
    }
}
