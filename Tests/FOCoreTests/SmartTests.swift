import XCTest
@testable import FOCore

final class SmartTests: XCTestCase {
    var root: URL!
    let fm = FileManager.default
    override func setUpWithError() throws { root = fm.temporaryDirectory.appendingPathComponent("fo-smart-\(UUID())"); try fm.createDirectory(at: root, withIntermediateDirectories: true) }
    override func tearDownWithError() throws { try? fm.removeItem(at: root) }
    func put(_ rel: String, _ n: Int = 100) throws { let u = root.appendingPathComponent(rel); try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try Data(repeating: 1, count: n).write(to: u) }

    func testScoutFindsMessyFoldersOnly() throws {
        try put("عميل/مشروع إعلان/Ad.prproj"); try put("عميل/مشروع إعلان/C0001.MP4"); try put("عميل/مشروع إعلان/music.wav")
        for i in 1...8 { try put("خليط/IMG_\(i).JPG"); try put("خليط/clip\(i).mp4") }
        try put("مرتب/01 - فيديو/C1.MP4"); try put("مرتب/02 - صور/a.jpg"); try put("مرتب/03 - صوت/a.wav")
        for i in 1...3 { try put("قليل/a\(i).mp4") }
        for i in 1...30 { try put("رحلة/C\(i).MP4") }                                 // one type only: already sorted by type
        for i in 1...9 { try put("01 - الصور/a\(i).jpg"); try put("01 - الصور/b\(i).mp4") }   // category-named folder
        let f = DriveScout.scan(volume: root, structureNames: StructureTemplate.standard.allNames)
        let names = Set(f.map { $0.name })
        XCTAssertTrue(names.contains("مشروع إعلان")); XCTAssertTrue(f.first { $0.name == "مشروع إعلان" }!.suggestsConsolidation)
        XCTAssertTrue(names.contains("خليط"))
        XCTAssertFalse(names.contains("مرتب"), "already organised folders are left alone")
        XCTAssertFalse(names.contains("قليل"), "a few files are not a mess")
        XCTAssertFalse(names.contains("رحلة"), "a single-type folder is not flagged")
        XCTAssertFalse(names.contains("01 - الصور"), "a folder named after its type is organised")
        var o = DriveScout.Options(); o.ignored = [root.appendingPathComponent("خليط").path]
        XCTAssertFalse(DriveScout.scan(volume: root, structureNames: [], options: o).contains { $0.name == "خليط" }, "ignored folders stay ignored")
    }

    func testSystemCleanerNeverProposesAppleOrUnknownAsSafe() throws {
        try put("Library/Caches/com.apple.Safari/x"); try put("Library/Caches/GeoServices/x"); try put("Library/Caches/com.example.editor/x")
        try put("Library/Caches/MysteryTool/x"); try put("Library/Caches/Google/x")
        try put("Library/Preferences/com.gone.app.plist"); try put("Library/Preferences/com.example.helper.plist")
        try put("Library/Developer/Xcode/Archives/a.xcarchive/x")
        let apps = [AppInfo(path: "/Applications/Google Chrome.app", name: "Google Chrome", bundleID: "com.google.Chrome", lastUsed: Date(), added: nil, size: 0, isAdobe: false, isApple: false),
                    AppInfo(path: "/Applications/Editor.app", name: "Editor", bundleID: "com.example.editor", lastUsed: Date(), added: nil, size: 0, isAdobe: false, isApple: false)]
        let items = SystemCleaner.scan(home: root, installedApps: apps, runningBundleIDs: ["com.google.chrome"])
        func item(_ s: String) -> AdobeItem? { items.first { $0.path.contains(s) } }
        XCTAssertNil(item("com.apple.Safari")); XCTAssertNil(item("GeoServices"), "Apple caches are never touched")
        XCTAssertEqual(item("com.example.editor")?.level, .safe)
        XCTAssertEqual(item("MysteryTool")?.level, .optional); XCTAssertEqual(item("MysteryTool")?.enabled, false, "unknown owner is not ticked")
        XCTAssertEqual(item("Caches/Google")?.enabled, false, "the app is running: excluded")
        XCTAssertEqual(item("com.gone.app")?.level, .optional, "leftover of an uninstalled app")
        XCTAssertNil(item("com.example.helper"), "same vendor as an installed app: kept")
        XCTAssertEqual(item("Archives")?.level, .protected)
        XCTAssertTrue(AdobeCleanupExecutor.preflight(items.filter { $0.level == .protected }.map { var x = $0; x.enabled = true; return x }, running: []).allSatisfy { $0.contains("محمي") })
    }

    func testStaleAppsExcludeAppleAndSortBySize() {
        let old = Date().addingTimeInterval(-200 * 86400)
        let a = [AppInfo(path: "/a", name: "A", bundleID: "com.x.a", lastUsed: old, added: nil, size: 10, isAdobe: false, isApple: false),
                 AppInfo(path: "/b", name: "B", bundleID: "com.apple.b", lastUsed: old, added: nil, size: 99, isAdobe: false, isApple: true),
                 AppInfo(path: "/c", name: "C", bundleID: "com.adobe.c", lastUsed: old, added: nil, size: 50, isAdobe: true, isApple: false),
                 AppInfo(path: "/d", name: "D", bundleID: "com.x.d", lastUsed: Date(), added: nil, size: 70, isAdobe: false, isApple: false)]
        XCTAssertEqual(AppUsage.stale(a, days: 90).map { $0.name }, ["C", "A"])
        XCTAssertEqual(AppUsage.stale(a, days: 365).count, 0)
    }
}
