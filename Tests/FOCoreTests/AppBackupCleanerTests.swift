import XCTest
@testable import FOCore

final class AppBackupCleanerTests: XCTestCase {
    var home: URL!, log: URL!
    let fm = FileManager.default
    override func setUpWithError() throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fo-bk-\(UUID().uuidString)")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        let b = URL(fileURLWithPath: DeepScanner.canon(base.path)); home = b.appendingPathComponent("home"); log = b.appendingPathComponent("log/bk.jsonl")
        try fm.createDirectory(at: home, withIntermediateDirectories: true); try fm.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? fm.removeItem(at: home.deletingLastPathComponent()) }

    /// Creates `rel` as a folder with one file of `bytes`, last modified `ageDays` ago (folder and file).
    @discardableResult func make(_ rel: String, ageDays: Double, bytes: Int = 4096) throws -> URL {
        let d = home.appendingPathComponent(rel); try fm.createDirectory(at: d, withIntermediateDirectories: true)
        let f = d.appendingPathComponent("data.bin"); try Data(count: bytes).write(to: f)
        let when = Date().addingTimeInterval(-ageDays * 86400)
        try fm.setAttributes([.modificationDate: when], ofItemAtPath: f.path); try fm.setAttributes([.modificationDate: when], ofItemAtPath: d.path)
        return d
    }
    func item(_ r: BackupReport, _ id: String) -> BackupItem? { r.items.first { $0.ruleID == id } }

    func testRulesGiveTheRightVerdicts() throws {
        try make("Library/Application Support/Adobe/Common/Media Cache Files", ageDays: 0.01)
        try make("Library/Autosave Information/Doc-recent", ageDays: 2)
        try make("Library/Autosave Information/Doc-old", ageDays: 90)
        try make("Library/Application Support/Cursor/snapshots/stores", ageDays: 10)
        try make("Library/Application Support/Google/Chrome/OptGuideOnDeviceModel", ageDays: 1)
        try make("Library/Group Containers/group.com.apple.UserNotifications/Library/UserNotifications/Remote/default/Attachments", ageDays: 100)
        try make("Library/Application Support/SomeUnknownApp/Data", ageDays: 400)          // unknown → never listed
        let r = AppBackupCleaner.scan(home: home, running: [])
        XCTAssertEqual(item(r, "adobe.mediacache")?.verdict, .safeToDelete, "recreatable cache, app closed")
        XCTAssertEqual(r.items.first { $0.path.hasSuffix("Doc-recent") }?.verdict, .protected, "recent autosave = maybe unsaved work")
        XCTAssertEqual(r.items.first { $0.path.hasSuffix("Doc-old") }?.verdict, .verifyFirst, "an old autosave still needs a human check")
        XCTAssertEqual(item(r, "cursor.snapshots")?.verdict, .verifyFirst, "always the user's decision")
        XCTAssertEqual(item(r, "chrome.optguide")?.verdict, .safeToDelete)
        XCTAssertEqual(item(r, "notif.attachments")?.verdict, .verifyFirst, "may be the only copy")
        XCTAssertFalse(r.items.contains { $0.path.contains("SomeUnknownApp") }, "Application Support is not all cache")
        XCTAssertEqual(r.safeByKind["Render Cache"], 4096)
    }
    func testAppleSystemContainersAreSkipped() throws {
        try make("Library/Containers/com.apple.geod/Data/tmp/AAA", ageDays: 30); try make("Library/Containers/com.some.app/Data/tmp/BBB", ageDays: 30)
        let r = AppBackupCleaner.scan(home: home, running: [])
        XCTAssertFalse(r.items.contains { $0.path.contains("com.apple.geod") }); XCTAssertTrue(r.items.contains { $0.path.contains("com.some.app") })
    }
    func testRunningAppMakesItVerifyFirst() throws {
        try make("Library/Application Support/Adobe/Common/Media Cache Files", ageDays: 1)
        let r = AppBackupCleaner.scan(home: home, running: ["com.adobe.PremierePro.beta"])
        XCTAssertEqual(item(r, "adobe.mediacache")?.verdict, .verifyFirst); XCTAssertTrue(item(r, "adobe.mediacache")?.reason.contains("يعمل") ?? false)
    }
    func testCursorSnapshotsNeedTheUsersDecision_andOnlyWithCursorClosed() throws {
        let c = try make("Library/Application Support/Cursor/snapshots/stores", ageDays: 20)
        let r = AppBackupCleaner.scan(home: home, running: [])
        XCTAssertEqual(item(r, "cursor.snapshots")?.verdict, .verifyFirst, "never automatic")
        var o = AppBackupExecutor.clean(r.items, policy: .delete, home: home, running: [], log: log)
        XCTAssertEqual(o.removed, 0); XCTAssertTrue(fm.fileExists(atPath: c.path))
        o = AppBackupExecutor.clean(r.items, policy: .delete, approvedVerify: [c.path], home: home, running: ["com.todesktop.230313mzl4w4u92"], log: log)
        XCTAssertEqual(o.removed, 0, "approved, but Cursor is open"); XCTAssertTrue(fm.fileExists(atPath: c.path))
        o = AppBackupExecutor.clean(r.items, policy: .delete, approvedVerify: [c.path], home: home, running: [], log: log)
        XCTAssertEqual(o.removed, 1); XCTAssertFalse(fm.fileExists(atPath: c.path))
    }
    func testRecentAutosaveCannotBeApprovedAway() throws {
        let a = try make("Library/Autosave Information/Doc-recent", ageDays: 1)
        let r = AppBackupCleaner.scan(home: home, running: [])
        let o = AppBackupExecutor.clean(r.items, policy: .delete, approvedVerify: [a.path], home: home, running: [], log: log)
        XCTAssertEqual(o.removed, 0); XCTAssertTrue(fm.fileExists(atPath: a.path), "PROTECTED items are never removed")
    }
    func testExecutorRemovesOnlySafeItems_rechecksAtRemovalTime_andLogs() throws {
        let cache = try make("Library/Application Support/Adobe/Common/Media Cache Files", ageDays: 1)
        let auto = try make("Library/Autosave Information/Doc-old", ageDays: 90)
        let r = AppBackupCleaner.scan(home: home, running: [])
        // Premiere gets launched between the scan and the cleanup → refuse
        var o = AppBackupExecutor.clean(r.items, policy: .delete, home: home, running: ["com.adobe.PremierePro"], log: log)
        XCTAssertEqual(o.removed, 0); XCTAssertTrue(fm.fileExists(atPath: cache.path))
        // changed after the scan → refuse
        try Data(count: 10).write(to: cache.appendingPathComponent("new.bin"))
        o = AppBackupExecutor.clean(r.items, policy: .delete, home: home, running: [], log: log)
        XCTAssertEqual(o.removed, 0); XCTAssertTrue(fm.fileExists(atPath: cache.path))
        // fresh scan, nothing changed → removed; the autosave (VERIFY_FIRST) is never touched
        let r2 = AppBackupCleaner.scan(home: home, running: [])
        o = AppBackupExecutor.clean(r2.items, policy: .delete, home: home, running: [], log: log)
        XCTAssertEqual(o.removed, 1); XCTAssertFalse(fm.fileExists(atPath: cache.path)); XCTAssertTrue(fm.fileExists(atPath: auto.path))
        let lines = (try String(contentsOf: log)).split(separator: "\n"); XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines.last!.contains("\"result\":\"deleted\"") && lines.last!.contains("adobe.mediacache"))
    }
    func testExecutorRefusesForgedItemsOutsideTheRules() throws {
        let victim = try make("Documents/Important", ageDays: 400)
        let forged = BackupItem(ruleID: "adobe.mediacache", kind: .renderCache, title: "x", path: victim.path, bytes: 1, files: 1, newest: .distantPast, verdict: .safeToDelete, reason: "forged")
        let o = AppBackupExecutor.clean([forged], policy: .delete, home: home, running: [], log: log)
        XCTAssertEqual(o.removed, 0); XCTAssertTrue(fm.fileExists(atPath: victim.path), "a path that does not match its rule is refused")
    }
    func testTrashPolicyAndQuarantine() throws {
        let c = try make("Library/Application Support/Google/Chrome/OptGuideOnDeviceModel", ageDays: 5)
        let r = AppBackupCleaner.scan(home: home, running: []); var t: [URL] = []
        var o = AppBackupExecutor.clean(r.items, policy: .trash, home: home, running: [], log: log, trasher: { u in t.append(u); try FileManager.default.removeItem(at: u) })
        XCTAssertEqual(o.removed, 1); XCTAssertEqual(t.count, 1)
        let c2 = try make("Library/Application Support/Google/Chrome/OptGuideOnDeviceModel", ageDays: 5); _ = c2
        let review = home.deletingLastPathComponent().appendingPathComponent("review")
        o = AppBackupExecutor.clean(AppBackupCleaner.scan(home: home, running: []).items, policy: .quarantine, reviewFolder: review, home: home, running: [], log: log)
        XCTAssertEqual(o.removed, 1); XCTAssertTrue(fm.fileExists(atPath: review.appendingPathComponent("OptGuideOnDeviceModel").path)); XCTAssertFalse(fm.fileExists(atPath: c.path))
    }
}
