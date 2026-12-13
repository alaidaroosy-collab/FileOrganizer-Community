import XCTest
@testable import FOCore

final class EngineTests: XCTestCase {
    var tmp: URL!
    var root: URL!
    var review: URL!
    let fm = FileManager.default

    override func setUpWithError() throws {
        tmp = fm.temporaryDirectory.appendingPathComponent("sorter-test-\(UUID().uuidString)")
        root = tmp.appendingPathComponent("مشاريع")
        review = tmp.appendingPathComponent("03 - ملفات مكررة للمراجعة")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? fm.removeItem(at: tmp) }

    @discardableResult
    func write(_ rel: String, _ content: String = "", size: Int? = nil, date: Date? = nil) throws -> URL {
        let u = root.appendingPathComponent(rel)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = size != nil ? Data(repeating: UInt8(ascii: "x"), count: size!) : Data(content.utf8)
        try data.write(to: u)
        if let d = date { try fm.setAttributes([.modificationDate: d], ofItemAtPath: u.path) }
        return u
    }
    func gz(_ rel: String, _ text: String, date: Date? = nil) throws {
        let u = try write(rel + ".txt", text)
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/gzip"); p.arguments = ["-f", u.path]
        try p.run(); p.waitUntilExit()
        let z = u.appendingPathExtension("gz")
        let final = root.appendingPathComponent(rel)
        try? fm.removeItem(at: final)
        try fm.moveItem(at: z, to: final)
        if let d = date { try fm.setAttributes([.modificationDate: d], ofItemAtPath: final.path) }
    }
    func files() -> Set<String> {
        var out = Set<String>()
        for base in [root!, review!] {
            guard let en = fm.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey]) else { continue }
            for case let u as URL in en where (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true && !u.path.contains(".fileorganizer") {
                out.insert((base == root ? "W:" : "R:") + u.path.replacingOccurrences(of: base.path + "/", with: ""))
            }
        }
        return out
    }
    func makeScene() throws {
        let old = Date(timeIntervalSinceNow: -86400 * 3)
        try write("الطائف/100MSDCF/DSC0001.JPG", "photo1")
        try write("الطائف/100MSDCF/DSC0001.ARW", "raw1")
        try write("الطائف/100MSDCF/DSC0001.xmp", "xmp1")
        try write("الطائف/فيديو/C0001.MP4", "clip1")
        try write("الطائف/فيديو/C0001M01.XML", "meta1")
        try write("الطائف/فيديو/يوم 2/C0002.MP4", "clip2")
        try write("الطائف/المخرج النهائي.mp4", "final render")
        try write("الطائف/THMBNL/t1.jpg", "thumb")
        try write("الطائف/audio/music.wav", "wave")
        try gz("الطائف/مشروع/الطائف.prproj", "<xml>new</xml>")
        try gz("الطائف/مشروع/Auto-Save/الطائف--12345678-aaaa-bbbb-cccc-1234567890ab-2026-01-01_10-00-00.prproj", "<xml>old</xml>", date: old)
        try write("الطائف/مشروع/broken--12345678-aaaa-bbbb-cccc-1234567890ab-2026-01-01_10-00-00.prproj", "not gzip at all")
        // duplicates: one inside the same city (auto), one in another city (needs the user)
        try write("الطائف/فيديو/C0001 copy.MP4", "clip1")
        try write("جدة/فيديو/C0055.MP4", "clip1")
        try write("جدة/فيديو/C0001.MP4", "jeddah own clip")
        try write("جدة/فيديو/C0099.MP4", "clip99")
        try write("جدة/.DS_Store", "junk")
    }
    func plan(_ profile: Profile = Profile(), checks: Bool = true) throws -> (Plan, Planner) {
        let scan = Scanner.scan(root: root, profile: profile)
        let dups = DuplicateFinder.find(root: root, entries: scan.entries)
        var pc: [String: ProjectCheck] = [:]
        for e in scan.entries where e.ext == "prproj" { pc[e.relPath] = ProjectChecker.check(url: root.appendingPathComponent(e.relPath)) }
        let planner = Planner(root: root, reviewRoot: review, profile: profile)
        return (planner.build(PlannerInput(entries: scan.entries, duplicates: dups, projectChecks: pc)), planner)
    }
    func op(_ p: Plan, _ src: String) -> FileOperation? { p.operations.first { $0.source == src.nfc } }

    // MARK: tests

    func testClassificationAndDestinations() throws {
        try makeScene()
        let (p, _) = try plan()
        XCTAssertEqual(op(p, "الطائف/100MSDCF/DSC0001.JPG")?.destination, "الطائف/02 - صور/100MSDCF/DSC0001.JPG".nfc, "photo keeps camera sub-folder and number")
        XCTAssertEqual(op(p, "الطائف/100MSDCF/DSC0001.xmp")?.destination, "الطائف/02 - صور/100MSDCF/DSC0001.xmp".nfc)
        XCTAssertEqual(op(p, "الطائف/فيديو/C0001.MP4")?.destination, "الطائف/01 - فيديو/C0001.MP4".nfc, "wrapper folder dropped")
        XCTAssertEqual(op(p, "الطائف/فيديو/C0001M01.XML")?.destination, "الطائف/01 - فيديو/C0001M01.XML".nfc, "sidecar follows its clip")
        XCTAssertEqual(op(p, "الطائف/فيديو/يوم 2/C0002.MP4")?.destination, "الطائف/01 - فيديو/يوم 2/C0002.MP4".nfc, "nested folder inside video is preserved")
        XCTAssertEqual(op(p, "الطائف/المخرج النهائي.mp4")?.destination, "الطائف/05 - الرندر/المخرج النهائي.mp4".nfc)
        XCTAssertEqual(op(p, "الطائف/audio/music.wav")?.destination, "الطائف/03 - صوت/audio/music.wav".nfc)
        XCTAssertEqual(op(p, "الطائف/مشروع/الطائف.prproj")?.destination, "الطائف/04 - مشروع/مشروع/الطائف.prproj".nfc)
    }

    func testCacheDuplicatesAndProjectsGoToReviewNeverDelete() throws {
        try makeScene()
        let (p, _) = try plan()
        XCTAssertEqual(op(p, "الطائف/THMBNL/t1.jpg")?.kind, .quarantine)
        XCTAssertEqual(op(p, "الطائف/THMBNL/t1.jpg")?.reason, .cacheFile)
        // exactly one of the two identical clips is quarantined; the one already in place is kept
        let dupOps = p.operations.filter { $0.reason == .exactDuplicate }
        XCTAssertEqual(dupOps.count, 2)
        XCTAssertEqual(dupOps.filter { $0.enabled }.count, 1, "same-city duplicate is enabled by default")
        XCTAssertEqual(dupOps.filter { !$0.enabled && $0.needsAttention }.count, 1, "cross-city duplicate needs the user")
        XCTAssertEqual(op(p, "الطائف/فيديو/C0001 copy.MP4")?.enabled, true)
        XCTAssertEqual(op(p, "جدة/فيديو/C0055.MP4")?.enabled, false)
        XCTAssertTrue(p.operations.allSatisfy { $0.kind != .trash }, "default policy never trashes")
        XCTAssertEqual(p.operations.filter { $0.reason == .olderProjectVersion }.count, 1)
        XCTAssertEqual(p.operations.filter { $0.reason == .corruptProject }.count, 1)
        XCTAssertEqual(p.operations.first { $0.reason == .corruptProject }?.enabled, false, "damaged project with no replacement is never auto-removed")
        XCTAssertNil(op(p, "الطائف/مشروع/الطائف.prproj").flatMap { $0.kind == .quarantine ? $0 : nil }, "newest valid project is kept")
        XCTAssertNil(op(p, "جدة/.DS_Store"), "junk is ignored, not moved")
    }

    func testApplyVerifyAndUndoRestoreTheExactTree() throws {
        try makeScene()
        let before = files()
        let (p, planner) = try plan()
        let store = ProjectStore(root: root)
        let ex = Executor(root: root, reviewRoot: review)
        XCTAssertEqual(ex.preflight(plan: p), [])
        let r = try ex.apply(plan: p, store: store)
        XCTAssertTrue(r.failed.isEmpty, "\(r.failed)")
        XCTAssertTrue(r.verification!.ok, "\(r.verification!.problems)")
        XCTAssertEqual(r.verification!.before.files, r.verification!.after.files, "no file lost")
        XCTAssertNotEqual(files(), before)
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("الطائف/01 - فيديو/يوم 2/C0002.MP4").path))
        // second run on the sorted tree must plan nothing (idempotent)
        let (p2, _) = try plan()
        XCTAssertEqual(p2.operations.filter { $0.kind == .move }.count, 0, "re-running is a no-op: \(p2.operations.map { $0.source + " -> " + $0.destination })")
        _ = planner
        let u = ex.undo(journalDir: r.journalDir!)
        XCTAssertTrue(u.problems.isEmpty, "\(u.problems)")
        XCTAssertEqual(files(), before, "undo brings back every file to its original place")
    }

    func testPreflightBlocksOverwriteAndChangedFiles() throws {
        try makeScene()
        var (p, _) = try plan()
        let ex = Executor(root: root, reviewRoot: review)
        // someone edits a file after the scan -> size mismatch is caught
        try write("الطائف/فيديو/C0001.MP4", "clip1 changed after scan")
        XCTAssertFalse(ex.preflight(plan: p).isEmpty)
        // a destination that already exists is refused
        (p, _) = try plan()
        try write("الطائف/01 - فيديو/C0002.MP4 ", "x")
        let i = p.operations.firstIndex { $0.source.hasSuffix("C0099.MP4") }!
        try write(p.operations[i].destination, "already here")
        XCTAssertTrue(ex.preflight(plan: p).contains { $0.contains("موجودة مسبقاً") })
    }

    func testRenameKeepsNumberingAndExtension() throws {
        try write("الطائف/DSC0100.JPG", "a"); try write("الطائف/DSC0101.JPG", "b")
        var prof = Profile(); prof.naming.enabled = true; prof.naming.template = "{المدينة} - {المبادرة} - {الاسم}"
        prof.schedule = [ScheduleEntry(month: 4, city: "الطائف", initiative: "اليوم العالمي للتوحد")]
        let (p, _) = try plan(prof)
        XCTAssertEqual(op(p, "الطائف/DSC0100.JPG")?.destination, "الطائف/02 - صور/الطائف - اليوم العالمي للتوحد - DSC0100.JPG".nfc)
        XCTAssertTrue(p.operations.allSatisfy { ($0.destination as NSString).pathExtension == "JPG" })
    }

    func testCollisionGetsSuffixInsteadOfOverwrite() throws {
        try write("جدة/a/IMG_0001.JPG", "one"); try write("جدة/b/IMG_0001.JPG", "two")
        var prof = Profile(); prof.photoLayout = .flat
        let (p, _) = try plan(prof)
        let dests = Set(p.operations.map { $0.destination })
        XCTAssertEqual(dests.count, 2)
        XCTAssertTrue(dests.contains("جدة/02 - صور/IMG_0001 (2).JPG".nfc) || dests.contains("جدة/02 - صور/IMG_0001.JPG".nfc))
    }

    func testProjectCheckerDetectsDamage() throws {
        try gz("ok.prproj", "<a>" + String(repeating: "x", count: 5000) + "</a>")
        XCTAssertEqual(ProjectChecker.check(url: root.appendingPathComponent("ok.prproj")), .ok)
        var d = try Data(contentsOf: root.appendingPathComponent("ok.prproj"))
        d.removeLast(20)                                   // truncated file
        try d.write(to: root.appendingPathComponent("cut.prproj"))
        if case .corrupt = ProjectChecker.check(url: root.appendingPathComponent("cut.prproj")) {} else { XCTFail("truncated project must be corrupt") }
    }
}
