import Foundation
import AppKit

/// Application Backup Cleaner — the backups / caches half of the deep cleaner.
///
/// Every item is judged by an explicit rule (a known folder of a known app). Nothing is guessed from "it sits in
/// Application Support": unknown folders are simply not listed. A backup that might be the only copy of unsaved
/// work, or that is recent, is never SAFE_TO_DELETE.
public enum BackupVerdict: String, Codable, Sendable { case safeToDelete = "SAFE_TO_DELETE", verifyFirst = "VERIFY_FIRST", protected = "PROTECTED" }

public enum BackupKind: String, Codable, Sendable, CaseIterable {
    case autoSave = "Auto Save", recovery = "Recovery", renderCache = "Render Cache", previewCache = "Preview Cache",
         proxy = "Proxy / Transcode", temporary = "Temporary Files", oldVersions = "Old Versions", appCache = "Application Cache", attachments = "Notification Attachments"
}

public struct BackupRule: Sendable {
    public var id: String
    public var kind: BackupKind
    public var title: String
    /// Home-relative path; a `*` segment matches every child at that level. Each match is one item.
    public var pattern: String
    /// Bundle ids of apps that must NOT be running (a running app may be writing to it). Empty → derived from the folder when it is a container.
    public var bundleIDs: [String] = []
    public var safeAfterDays: Double          // older than this → eligible for SAFE_TO_DELETE
    public var protectedWithinDays: Double    // newer than this → PROTECTED (recent work)
    public var alwaysVerify = false           // never safe: may be the only copy of something
    /// Container folders whose name starts with one of these are skipped entirely (macOS manages them itself).
    public var skipContainerPrefixes: [String] = []
    public var note: String
}

public struct BackupItem: Codable, Sendable, Identifiable {
    public var id: String { path }
    public var ruleID: String; public var kind: BackupKind; public var title: String
    public var path: String; public var bytes: Int64; public var files: Int
    public var newest: Date; public var verdict: BackupVerdict; public var reason: String
}

public struct BackupReport: Codable, Sendable {
    public var items: [BackupItem] = []
    public var seconds = 0.0
    public var safeBytes: Int64 { items.filter { $0.verdict == .safeToDelete }.reduce(0) { $0 + $1.bytes } }
    public func bytes(_ v: BackupVerdict) -> Int64 { items.filter { $0.verdict == v }.reduce(0) { $0 + $1.bytes } }
    public var safeByKind: [String: Int64] { var d: [String: Int64] = [:]; for i in items where i.verdict == .safeToDelete { d[i.kind.rawValue, default: 0] += i.bytes }; return d }
}

public enum AppBackupCleaner {
    static let adobeApps = ["com.adobe.PremierePro", "com.adobe.PremierePro.25", "com.adobe.PremierePro.26", "com.adobe.PremierePro.beta", "com.adobe.AfterEffects", "com.adobe.AfterEffects.beta", "com.adobe.mediaencoder", "com.adobe.AdobeMediaEncoder", "com.adobe.audition", "com.adobe.Photoshop", "com.adobe.illustrator"]

    public static let rules: [BackupRule] = [
        .init(id: "autosave.system", kind: .autoSave, title: "حفظ تلقائي (macOS)", pattern: "Library/Autosave Information/*", safeAfterDays: 30, protectedWithinDays: 7, note: "قد يحمل عملاً غير محفوظ"),
        .init(id: "autosave.containers", kind: .autoSave, title: "حفظ تلقائي (تطبيقات)", pattern: "Library/Containers/*/Data/Library/Autosave Information/*", safeAfterDays: 30, protectedWithinDays: 7, note: "قد يحمل عملاً غير محفوظ"),
        .init(id: "recovery.office", kind: .recovery, title: "استعادة Office", pattern: "Library/Containers/com.microsoft.*/Data/Library/Preferences/AutoRecovery/*", safeAfterDays: 30, protectedWithinDays: 7, note: "ملفات استعادة مستندات غير محفوظة"),
        .init(id: "adobe.mediacache", kind: .renderCache, title: "Adobe Media Cache", pattern: "Library/Application Support/Adobe/Common/Media Cache Files", bundleIDs: adobeApps, safeAfterDays: 0, protectedWithinDays: 0, note: "يُعاد بناؤه تلقائياً"),
        .init(id: "adobe.mediacachedb", kind: .renderCache, title: "Adobe Media Cache Database", pattern: "Library/Application Support/Adobe/Common/Media Cache", bundleIDs: adobeApps, safeAfterDays: 0, protectedWithinDays: 0, note: "يُعاد بناؤه تلقائياً"),
        .init(id: "adobe.peaks", kind: .previewCache, title: "Adobe Peak Files", pattern: "Library/Application Support/Adobe/Common/Peak Files", bundleIDs: adobeApps, safeAfterDays: 0, protectedWithinDays: 0, note: "ملفات موجات الصوت، تُعاد"),
        .init(id: "chrome.optguide", kind: .appCache, title: "Chrome — نموذج ذكاء على الجهاز", pattern: "Library/Application Support/Google/Chrome/OptGuideOnDeviceModel", bundleIDs: ["com.google.Chrome"], safeAfterDays: 0, protectedWithinDays: 0, note: "يعيد Chrome تنزيله عند الحاجة"),
        .init(id: "cursor.snapshots", kind: .oldVersions, title: "Cursor — نقاط رجوع قديمة", pattern: "Library/Application Support/Cursor/snapshots/*", bundleIDs: ["com.todesktop.230313mzl4w4u92"], safeAfterDays: 0, protectedWithinDays: 0, alwaysVerify: true, note: "مخزن نقاط الرجوع يُكتب يومياً؛ حذفه يفقد كل النقاط. قرارك بعد إغلاق Cursor"),
        .init(id: "claude.vmbundles", kind: .appCache, title: "Claude — حزم الآلة الافتراضية", pattern: "Library/Application Support/Claude/vm_bundles", bundleIDs: ["com.anthropic.claudefordesktop"], safeAfterDays: 0, protectedWithinDays: 0, note: "تُعاد تنزيلاً عند استخدام Cowork"),
        .init(id: "container.tmp", kind: .temporary, title: "ملفات مؤقتة للتطبيقات", pattern: "Library/Containers/*/Data/tmp/*", safeAfterDays: 3, protectedWithinDays: 1, skipContainerPrefixes: ["com.apple."], note: "نسخ مؤقتة صنعتها التطبيقات"),
        .init(id: "notif.attachments", kind: .attachments, title: "مرفقات الإشعارات", pattern: "Library/Group Containers/group.com.apple.UserNotifications/Library/UserNotifications/Remote/*/Attachments", safeAfterDays: 0, protectedWithinDays: 0, alwaysVerify: true, note: "قد تكون النسخة الوحيدة لصورة وصلتك — راجعها قبل الحذف"),
    ]

    /// `*` expands to every child at that level.
    static func expand(_ pattern: String, home: URL) -> [URL] {
        var current = [home]
        for seg in pattern.split(separator: "/").map(String.init) {
            var next: [URL] = []
            for base in current {
                if seg.contains("*") {
                    let prefix = seg.replacingOccurrences(of: "*", with: "")
                    for n in (try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? [] where !n.hasPrefix(".") && (seg == "*" || n.hasPrefix(prefix) || n.hasSuffix(prefix)) {
                        next.append(base.appendingPathComponent(n))
                    }
                } else { let u = base.appendingPathComponent(seg); if FileManager.default.fileExists(atPath: u.path) { next.append(u) } }
            }
            current = next
        }
        return current
    }

    struct Measure { var bytes: Int64 = 0; var files = 0; var newest = Date.distantPast }
    static func measure(_ u: URL, cap: Int = 300_000) -> Measure {
        var m = Measure(); let fm = FileManager.default
        var st = stat(); guard lstat(u.path, &st) == 0 else { return m }
        if (st.st_mode & S_IFMT) == S_IFLNK { return m }
        m.newest = Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec))
        if (st.st_mode & S_IFMT) != S_IFDIR { m.bytes = Int64(st.st_size); m.files = 1; return m }
        guard let en = fm.enumerator(at: u, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey], options: []) else { return m }
        var n = 0
        for case let f as URL in en {
            n += 1; if n > cap { break }
            guard let rv = try? f.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]), rv.isSymbolicLink != true, rv.isRegularFile == true else { continue }
            m.bytes += Int64(rv.fileSize ?? 0); m.files += 1
            if let d = rv.contentModificationDate, d > m.newest { m.newest = d }
        }
        return m
    }

    public static func runningBundleIDs() -> Set<String> { Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)) }

    static func judge(_ r: BackupRule, path: String, newest: Date, now: Date, running: Set<String>, home: URL) -> (BackupVerdict, String) {
        if r.alwaysVerify { return (.verifyFirst, r.note) }
        var ids = r.bundleIDs
        if ids.isEmpty, let c = path.split(separator: "/").drop(while: { $0 != "Containers" }).dropFirst().first { ids = [String(c)] }
        if let hit = ids.first(where: { id in running.contains { $0 == id || $0.hasPrefix(id + ".") } }) { return (.verifyFirst, "التطبيق يعمل الآن (\(hit)) — أغلقه أولاً") }
        let age = now.timeIntervalSince(newest) / 86400
        if r.protectedWithinDays > 0 && age < r.protectedWithinDays { return (.protected, "حديث (\(Int(age)) يوم): قد يكون عملاً غير محفوظ") }
        if r.safeAfterDays > 0 && age < r.safeAfterDays { return (.verifyFirst, "عمره \(Int(age)) يوم، يصبح آمناً بعد \(Int(r.safeAfterDays)) يوماً — \(r.note)") }
        if r.kind == .autoSave || r.kind == .recovery { return (.verifyFirst, "نسخة استعادة قديمة: تأكد أن العمل محفوظ في مكان آخر قبل حذفها") }
        return (.safeToDelete, r.note)
    }

    public static func scan(home: URL = URL(fileURLWithPath: NSHomeDirectory()), running: Set<String> = runningBundleIDs(), now: Date = Date(), rules: [BackupRule] = rules) -> BackupReport {
        var rep = BackupReport(); let t0 = Date()
        for r in rules {
            for u in expand(r.pattern, home: home) {
                if !r.skipContainerPrefixes.isEmpty, let c = u.path.split(separator: "/").drop(while: { $0 != "Containers" }).dropFirst().first, r.skipContainerPrefixes.contains(where: { c.hasPrefix($0) }) { continue }
                let m = measure(u); guard m.bytes > 0 else { continue }
                let (v, why) = judge(r, path: u.path, newest: m.newest, now: now, running: running, home: home)
                rep.items.append(BackupItem(ruleID: r.id, kind: r.kind, title: r.title, path: u.path, bytes: m.bytes, files: m.files, newest: m.newest, verdict: v, reason: why))
            }
        }
        rep.items.sort { $0.bytes > $1.bytes }
        rep.seconds = Date().timeIntervalSince(t0)
        return rep
    }
}

public enum AppBackupExecutor {
    public struct Outcome: Sendable {
        public var removed = 0; public var bytes: Int64 = 0
        public var refused: [(path: String, reason: String)] = []
        public var freeBefore: Int64 = 0, freeAfter: Int64 = 0
        public var actuallyRecovered: Int64 { max(0, freeAfter - freeBefore) }
    }

    /// Only SAFE_TO_DELETE items; each is re-judged at the moment of removal (the app may have been launched, the file
    /// may have changed). SAFE caches may be removed permanently; the chosen policy decides.
    public static func clean(_ items: [BackupItem], policy: DeletionPolicy, approvedVerify: Set<String> = [], reviewFolder: URL? = nil, home: URL = URL(fileURLWithPath: NSHomeDirectory()),
                             running: @autoclosure () -> Set<String> = AppBackupCleaner.runningBundleIDs(), now: () -> Date = Date.init,
                             log: URL = DeepExecutor.defaultLogURL, trasher: ((URL) throws -> Void)? = nil) -> Outcome {
        var out = Outcome(); out.freeBefore = FreeSpace.available()
        let fm = FileManager.default; let homePath = DeepScanner.canon(home.path) + "/"
        for it in items where it.verdict == .safeToDelete || (it.verdict == .verifyFirst && approvedVerify.contains(it.path)) {
            func refuse(_ why: String) {
                out.refused.append((it.path, why))
                DeepExecutor.append(.init(at: now(), path: it.path, size: it.bytes, sha256: "", verdict: it.verdict.rawValue, reason: "\(it.ruleID): \(it.reason)", primaryPath: nil, policy: policy.rawValue, result: "refused: " + why), to: log)
            }
            let path = DeepScanner.canon(it.path)
            guard path.hasPrefix(homePath) else { refuse("خارج مجلد المستخدم"); continue }
            guard let rule = AppBackupCleaner.rules.first(where: { $0.id == it.ruleID }) else { refuse("القاعدة غير معروفة"); continue }
            guard AppBackupCleaner.expand(rule.pattern, home: home).contains(where: { DeepScanner.canon($0.path) == path }) else { refuse("المسار لم يعد مطابقاً للقاعدة"); continue }
            var st = stat(); guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) != S_IFLNK else { refuse("غير موجود أو رابط رمزي"); continue }
            let m = AppBackupCleaner.measure(URL(fileURLWithPath: path))
            if m.newest > it.newest { refuse("تغيّر منذ الفحص"); continue }
            let approved = it.verdict == .verifyFirst && approvedVerify.contains(it.path)
            if approved {
                // the user took the decision, but a running app or a PROTECTED (recent) item still blocks it
                let run = running(); let ids = rule.bundleIDs
                if let hit = ids.first(where: { id in run.contains { $0 == id || $0.hasPrefix(id + ".") } }) { refuse("التطبيق يعمل الآن (\(hit))"); continue }
                if rule.protectedWithinDays > 0, now().timeIntervalSince(m.newest) / 86400 < rule.protectedWithinDays { refuse("حديث: قد يكون عملاً غير محفوظ"); continue }
            } else {
                let (v, why) = AppBackupCleaner.judge(rule, path: path, newest: m.newest, now: now(), running: running(), home: home)
                guard v == .safeToDelete else { refuse("لم يعد آمناً: " + why); continue }
            }
            var result = ""
            do {
                switch policy {
                case .delete: try fm.removeItem(atPath: path); result = "deleted"
                case .trash: if let t = trasher { try t(URL(fileURLWithPath: path)) } else { try fm.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil) }; result = "trashed"
                case .quarantine:
                    guard let rf = reviewFolder else { refuse("لم يُحدَّد مجلد المراجعة"); continue }
                    try fm.createDirectory(at: rf, withIntermediateDirectories: true)
                    var dest = rf.appendingPathComponent((path as NSString).lastPathComponent); var i = 2
                    while fm.fileExists(atPath: dest.path) { dest = rf.appendingPathComponent("\(i) - " + (path as NSString).lastPathComponent); i += 1 }
                    try fm.moveItem(atPath: path, toPath: dest.path); result = "quarantined → " + dest.path
                }
            } catch { refuse("فشل التنفيذ: \(error.localizedDescription)"); continue }
            out.removed += 1; out.bytes += it.bytes
            DeepExecutor.append(.init(at: now(), path: it.path, size: it.bytes, sha256: "", verdict: it.verdict.rawValue, reason: "\(it.ruleID): \(it.reason)", primaryPath: nil, policy: policy.rawValue, result: result), to: log)
        }
        out.freeAfter = FreeSpace.available()
        return out
    }
}
