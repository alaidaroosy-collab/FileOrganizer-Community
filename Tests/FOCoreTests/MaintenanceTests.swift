import XCTest
@testable import FOCore

final class MaintenanceTests: XCTestCase {
    var home: URL!
    let fm = FileManager.default
    override func setUpWithError() throws { home = fm.temporaryDirectory.appendingPathComponent("fo-home-\(UUID())"); try fm.createDirectory(at: home, withIntermediateDirectories: true) }
    override func tearDownWithError() throws { try? fm.removeItem(at: home) }
    func put(_ rel: String, _ bytes: Int = 1000) throws {
        let u = home.appendingPathComponent(rel); try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: bytes).write(to: u)
    }

    func testAllowListNeverProposesUserWork() throws {
        try put("Library/Application Support/Adobe/Common/Media Cache Files/a.ims")
        try put("Library/Caches/com.adobe.PremiereProBeta.27/x.bin")
        try put("Pictures/Lightroom/Lightroom Catalog Previews.lrdata/p.lrprev")
        try put("Pictures/Lightroom/Lightroom Catalog.lrcat")
        try put("Documents/Adobe/Premiere Pro (Beta)/YA-AI-Engine/tests/app.js")          // your own project inside an Adobe folder
        try put("Documents/Adobe/Premiere Pro/26.0/Profile-x/Auto-Save.prproj")
        try put("Library/Application Support/Adobe/Common/Motion Graphics Templates/t.mogrt")
        let items = AdobeCleaner.scanSystem(home: home)
        func item(_ contains: String) -> AdobeItem? { items.first { $0.path.contains(contains) } }
        XCTAssertEqual(item("Media Cache Files")?.level, .safe); XCTAssertEqual(item("Media Cache Files")?.enabled, true)
        XCTAssertEqual(item("com.adobe.PremiereProBeta")?.level, .safe)
        XCTAssertEqual(item("Previews.lrdata")?.level, .optional); XCTAssertEqual(item("Previews.lrdata")?.enabled, false, "optional is not ticked")
        XCTAssertEqual(item("Documents/Adobe")?.level, .protected)
        XCTAssertEqual(item(".lrcat")?.level, .protected)
        XCTAssertEqual(item("Motion Graphics")?.level, .protected)
        XCTAssertFalse(items.contains { $0.path.contains("YA-AI-Engine") && $0.level != .protected }, "user folders are never removable")
        XCTAssertTrue(items.filter { $0.level == .protected }.allSatisfy { !$0.enabled })
        // a protected item forced on is still refused
        var forced = item("Documents/Adobe")!; forced.enabled = true
        XCTAssertTrue(AdobeCleanupExecutor.preflight([forced], running: []).contains { $0.contains("محمي") })
    }

    func testRunningAppBlocksItsCache() throws {
        try put("Library/Application Support/Adobe/Common/Media Cache Files/a.ims")
        try put("Library/Caches/com.adobe.Photoshop/c.bin")
        let items = AdobeCleaner.scanSystem(home: home).filter { $0.enabled }
        let p = AdobeCleanupExecutor.preflight(items, running: ["com.adobe.PremierePro.26"])
        XCTAssertTrue(p.contains { $0.contains("كاش الوسائط") }, "\(p)")
        XCTAssertFalse(p.contains { $0.contains("Photoshop") }, "only the running app's caches are blocked")
        XCTAssertEqual(AdobeCleaner.runningAdobeApps(bundleIDs: ["com.adobe.acc.AdobeCreativeCloud", "com.adobe.PremierePro.26", "com.apple.finder"]), ["com.adobe.PremierePro.26"])
    }

    func testExternalCacheGoesToReviewAndUndoRestores() throws {
        try put("Projects/إعلان/Adobe Premiere Pro Video Previews/p1.mov", 5000)
        try put("Projects/إعلان/music.mp3 44100.pek", 300)
        try put("Projects/إعلان/C0001.MP4", 9000)
        let items = AdobeCleaner.scanExternal(root: home.appendingPathComponent("Projects"))
        XCTAssertEqual(Set(items.map { URL(fileURLWithPath: $0.path).lastPathComponent }), ["Adobe Premiere Pro Video Previews", "music.mp3 44100.pek"], "footage is never a cache")
        let r = try AdobeCleanupExecutor.apply(items, running: [], reviewFolderName: "مراجعة-اختبار", reviewBase: home)
        XCTAssertEqual(r.done, 2); XCTAssertTrue(r.problems.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: home.appendingPathComponent("Projects/إعلان/music.mp3 44100.pek").path))
        XCTAssertTrue(fm.fileExists(atPath: home.appendingPathComponent("Projects/إعلان/C0001.MP4").path))
        let u = AdobeCleanupExecutor.undo(journal: r.journal)
        XCTAssertEqual(u.restored, 2); XCTAssertTrue(u.problems.isEmpty)
        XCTAssertTrue(fm.fileExists(atPath: home.appendingPathComponent("Projects/إعلان/Adobe Premiere Pro Video Previews/p1.mov").path))
        try? fm.removeItem(at: r.journal)
    }

    func testPurgeIsRefusedOutsideAtRiskMountedDisks() {
        let fake = VolumeTrashStatus(mountPoint: "/Volumes/لا يوجد", fileSystem: "exfat", noOwners: true, atRisk: true, stuckItems: ["x"], cleanCommand: nil)
        XCTAssertNil(ExternalTrash.purgeTarget(for: fake), "not mounted")
        let safe = VolumeTrashStatus(mountPoint: "/Volumes/x", fileSystem: "apfs", noOwners: false, atRisk: false, stuckItems: [], cleanCommand: nil)
        XCTAssertNil(ExternalTrash.purgeTarget(for: safe), "APFS disks are never purged")
        let sneaky = VolumeTrashStatus(mountPoint: "/Volumes/../Users", fileSystem: "exfat", noOwners: true, atRisk: true, stuckItems: [], cleanCommand: nil)
        XCTAssertNil(ExternalTrash.purgeTarget(for: sneaky))
        XCTAssertEqual(ExternalTrash.purge(fake), .refused("القرص ليس من النوع المعرّض أو لم يعد موجوداً"), "refused before any password prompt")
        if let real = ExternalTrash.mountedVolumes().first(where: { ["exfat", "msdos"].contains($0.fs) && $0.noOwners }) {
            let v = VolumeTrashStatus(mountPoint: real.path, fileSystem: real.fs, noOwners: true, atRisk: true, stuckItems: [], cleanCommand: nil)
            XCTAssertEqual(ExternalTrash.purgeTarget(for: v), real.path + "/.Trashes/\(getuid())", "only the disk's own trash folder")
        }
    }

    func testVolumeListingReadsFlags() {
        let v = ExternalTrash.mountedVolumes()
        XCTAssertTrue(v.allSatisfy { $0.path.hasPrefix("/Volumes/") })
    }
}
