import XCTest
@testable import FOCore

final class AutoOrganizerTests: XCTestCase {
    var home: URL!
    var offset: TimeInterval = 0
    let fm = FileManager.default
    var dl: URL { home.appendingPathComponent("Downloads") }
    var docs: URL { home.appendingPathComponent("Documents") }
    var desk: URL { home.appendingPathComponent("Desktop") }
    var trash: URL { home.appendingPathComponent(".Trash") }

    override func setUpWithError() throws {
        home = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fo-auto-\(UUID().uuidString)").resolvingSymlinksInPath()
        for d in [dl, docs, desk, trash] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
        TrashPurger.testSandboxRoot = home.path
        offset = 0
    }
    override func tearDownWithError() throws { TrashPurger.testSandboxRoot = nil; try? fm.removeItem(at: home) }

    func make(_ cfg: AutoConfig = AutoConfig(), notificationsOK: Bool? = true) -> AutoOrganizer {
        let o = AutoOrganizer(home: home, config: cfg, health: AutoHealth(notificationsAuthorized: notificationsOK), now: { [unowned self] in Date().addingTimeInterval(self.offset) })
        let t = trash
        o.trasher = { u in
            var dest = t.appendingPathComponent(u.lastPathComponent); var i = 2
            while FileManager.default.fileExists(atPath: dest.path) { dest = t.appendingPathComponent("\(i)-" + u.lastPathComponent); i += 1 }
            try FileManager.default.moveItem(at: u, to: dest); return dest
        }
        return o
    }
    @discardableResult func file(_ dir: URL, _ name: String, _ text: String = "x") throws -> URL {
        let u = dir.appendingPathComponent(name); try text.write(to: u, atomically: true, encoding: .utf8); return u
    }
    func screenshot(_ name: String) throws -> URL {
        let u = try file(desk, name); setxattr(u.path, "com.apple.metadata:kMDItemIsScreenCapture", "1", 1, 0, 0); return u
    }
    func exists(_ u: URL) -> Bool { fm.fileExists(atPath: u.path) }
    /// two ticks 20 simulated seconds apart: the first records, the second can move
    func settleTicks(_ o: AutoOrganizer) { o.tick(); offset += 20; o.tick() }

    // MARK: classification
    func testClassificationTable() {
        let cases: [(String, AutoSection)] = [("mp3", .audio), ("WAV", .audio), ("png", .image), ("JPG", .image), ("heic", .image), ("cr2", .image), ("mp4", .video), ("MOV", .video),
            ("pdf", .documents), ("docx", .documents), ("xlsx", .documents), ("pptx", .documents), ("txt", .documents), ("zip", .zip), ("ZIP", .zip),
            ("gz", .general), ("gzip", .general), ("dmg", .general), ("html", .general), ("gsx", .general), ("jsx", .general), ("xml", .general), ("rar", .general), ("7z", .general),
            ("xyz123", .general), ("skill", .general), ("", .general)]
        for (e, s) in cases { XCTAssertEqual(AutoClassifier.section(forExtension: e), s, e) }
    }

    // MARK: Downloads
    func testIncomingFilesRoutedToNumberedSectionsWithoutRenamingOrSubfolders() throws {
        let names = ["a.mp3", "b.png", "c.mp4", "d.pdf", "e.docx", "f.xlsx", "g.zip", "h.gz", "i.dmg", "j.html", "k.unknownext"]
        for n in names { try file(dl, n) }
        let o = make(); settleTicks(o)
        XCTAssertTrue(exists(dl.appendingPathComponent("01 - الصوت/a.mp3")))
        XCTAssertTrue(exists(dl.appendingPathComponent("02 - الصورة/b.png")))
        XCTAssertTrue(exists(dl.appendingPathComponent("03 - الفيديو/c.mp4")))
        XCTAssertTrue(exists(dl.appendingPathComponent("04 - مستندات/d.pdf")))
        XCTAssertTrue(exists(dl.appendingPathComponent("04 - مستندات/e.docx")))
        XCTAssertTrue(exists(dl.appendingPathComponent("04 - مستندات/f.xlsx")))
        XCTAssertTrue(exists(dl.appendingPathComponent("05 - ملفات ZIP/g.zip")))
        for n in ["h.gz", "i.dmg", "j.html", "k.unknownext"] { XCTAssertTrue(exists(dl.appendingPathComponent("06 - عام/" + n)), n) }
        let sub = (try fm.contentsOfDirectory(atPath: dl.appendingPathComponent("06 - عام").path))
        XCTAssertEqual(sub.count, 4, "no per-extension sub-folders")
    }
    func testFreshAndPartialFilesAreLeftAlone() throws {
        let part = try file(dl, "movie.mp4.crdownload"); let dir = dl.appendingPathComponent("Some Project"); try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try file(dir, "inside.png")
        let o = make(); o.tick()
        let fresh = try file(dl, "fresh.png")          // written "now"
        o.tick()
        XCTAssertTrue(exists(fresh), "still being written → wait")
        offset += 20; o.tick()
        XCTAssertTrue(exists(part)); XCTAssertTrue(exists(dir.appendingPathComponent("inside.png"))); XCTAssertFalse(exists(fresh))
    }
    func testNameConflictKeepsBothCopies() throws {
        let sec = dl.appendingPathComponent("02 - الصورة"); try fm.createDirectory(at: sec, withIntermediateDirectories: true)
        try file(sec, "photo.png", "OLD"); try file(dl, "photo.png", "NEW")
        settleTicks(make())
        XCTAssertEqual(try String(contentsOf: sec.appendingPathComponent("photo.png")), "OLD")
        XCTAssertEqual(try String(contentsOf: sec.appendingPathComponent("photo (2).png")), "NEW")
    }
    func testOldFolderNamesAreRenamedAndExtensionFoldersNeedApproval() throws {
        for (old, sub, f) in [("الصورة", "PNG", "a.png"), ("عام", "ZIP", "b.zip"), ("عام", "JSX", "c.jsx"), ("مستندات", "PDF", "d.pdf")] {
            let d = dl.appendingPathComponent("\(old)/\(sub)"); try fm.createDirectory(at: d, withIntermediateDirectories: true); try file(d, f)
        }
        let mine = dl.appendingPathComponent("الصورة/03 - مالية وعقود"); try fm.createDirectory(at: mine, withIntermediateDirectories: true); try file(mine, "keep.png")
        let o = make(); o.tick()
        XCTAssertTrue(exists(dl.appendingPathComponent("02 - الصورة/PNG/a.png")), "renamed, contents not flattened without approval")
        XCTAssertFalse(exists(dl.appendingPathComponent("الصورة")))
        XCTAssertTrue(o.plan().needsMigrationAnswer)
        var cfg = o.config; cfg.migrationApproved = true
        let o2 = make(cfg); o2.tick()
        XCTAssertTrue(exists(dl.appendingPathComponent("02 - الصورة/a.png")))
        XCTAssertTrue(exists(dl.appendingPathComponent("05 - ملفات ZIP/b.zip")), "ZIP leaves عام")
        XCTAssertTrue(exists(dl.appendingPathComponent("06 - عام/c.jsx")))
        XCTAssertTrue(exists(dl.appendingPathComponent("04 - مستندات/d.pdf")))
        XCTAssertTrue(exists(dl.appendingPathComponent("02 - الصورة/03 - مالية وعقود/keep.png")), "user-named folders are never flattened")
    }

    // MARK: Documents
    func testDocumentsAreOnlyProposedUntilAnswered_andProjectsNeverTouched() throws {
        try file(docs, "contract.pdf"); try file(docs, "sheet.xlsx")
        for p in ["Adobe", "Codex", "Premiere Projects"] { let d = docs.appendingPathComponent(p); try fm.createDirectory(at: d, withIntermediateDirectories: true); try file(d, "inside.pdf") }
        let o = make(); settleTicks(o)
        XCTAssertTrue(exists(docs.appendingPathComponent("contract.pdf")), "no destination answered yet")
        XCTAssertTrue(o.plan().needsDocumentsAnswer)
        var cfg = o.config; cfg.documentsDestination = .documentsSection
        let o2 = make(cfg); settleTicks(o2)
        XCTAssertTrue(exists(dl.appendingPathComponent("04 - مستندات/contract.pdf")))
        for p in ["Adobe", "Codex", "Premiere Projects"] { XCTAssertTrue(exists(docs.appendingPathComponent(p + "/inside.pdf"))) }
    }
    func testDocumentsGeneralAnswerSendsEverythingToGeneral() throws {
        try file(docs, "contract.pdf")
        var cfg = AutoConfig(); cfg.documentsDestination = .generalSection
        settleTicks(make(cfg))
        XCTAssertTrue(exists(dl.appendingPathComponent("06 - عام/contract.pdf")))
    }

    // MARK: Desktop
    func testExistingDesktopItemsGetFullGraceFromActivation_screenshot24h_other48h() throws {
        let shot = try screenshot("لقطة الشاشة 2026-10-01 في 03.00.00.png")
        let other = try file(desk, "notes.txt")
        try fm.setAttributes([.creationDate: Date().addingTimeInterval(-90 * 86400), .modificationDate: Date().addingTimeInterval(-90 * 86400)], ofItemAtPath: other.path)
        let o = make(); o.tick(); offset += 20; o.tick()
        XCTAssertEqual(o.tick().trashed, 0, "old dates must not cause immediate disposal")
        let inCollection = desk.appendingPathComponent("لقطات الشاشة/" + shot.lastPathComponent)
        XCTAssertTrue(exists(inCollection), "genuine screenshot collected")
        offset += 23.9 * 3600; o.tick()
        XCTAssertTrue(exists(inCollection) && exists(other), "not yet")
        offset += 0.2 * 3600; o.tick()
        XCTAssertFalse(exists(inCollection), "screenshot trashed after 24 h — moving into the folder did not restart the clock")
        XCTAssertTrue(exists(other), "other items wait 48 h")
        offset += 24 * 3600; o.tick()
        XCTAssertFalse(exists(other)); XCTAssertTrue(exists(trash.appendingPathComponent("notes.txt")))
    }
    func testOnlyRealScreenshotsAreCollected() throws {
        let img = try file(desk, "logo.png"); let shot = try screenshot("Screenshot 2026-10-01.png")
        settleTicks(make())
        XCTAssertTrue(exists(img)); XCTAssertFalse(exists(shot))
        XCTAssertTrue(exists(desk.appendingPathComponent("لقطات الشاشة/Screenshot 2026-10-01.png")))
    }
    func testMovingFileAwayCancelsDesktopCleanup() throws {
        let f = try file(desk, "keepme.pdf"); let o = make(); settleTicks(o)
        let safe = dl.appendingPathComponent("04 - مستندات"); try fm.createDirectory(at: safe, withIntermediateDirectories: true)
        try fm.moveItem(at: f, to: safe.appendingPathComponent("keepme.pdf"))
        offset += 3 * 86400; o.tick()
        XCTAssertTrue(exists(safe.appendingPathComponent("keepme.pdf"))); XCTAssertEqual(o.state.trashed.count, 0)
    }
    func testDesktopNoticeIsAggregatedEvery4Hours() throws {
        for i in 1...3 { try file(desk, "f\(i).txt") }
        let o = make()
        let first = o.tick().notices.filter { $0.kind == .desktop }
        XCTAssertEqual(first.count, 1); XCTAssertTrue(first.first?.body.contains("3 عنصر") ?? false)
        offset += 20; XCTAssertTrue(o.tick().notices.filter { $0.kind == .desktop }.isEmpty, "not again within 4 h")
        offset += 3.5 * 3600; XCTAssertTrue(o.tick().notices.filter { $0.kind == .desktop }.isEmpty)
        offset += 0.6 * 3600; XCTAssertEqual(o.tick().notices.filter { $0.kind == .desktop }.count, 1)
    }

    // MARK: Trash
    func trashedFixture(approved: Bool, notificationsOK: Bool? = true) throws -> (AutoOrganizer, URL) {
        let f = try file(desk, "old.txt"); var cfg = AutoConfig(); cfg.permanentDeleteApproved = approved
        let o = make(cfg, notificationsOK: notificationsOK); settleTicks(o)
        offset += 48.1 * 3600; o.tick()
        XCTAssertFalse(exists(f)); XCTAssertEqual(o.state.trashed.count, 1)
        return (o, trash.appendingPathComponent("old.txt"))
    }
    func testPermanentDeleteOnlyAfterFourFullDays_andOnlyOurItem() throws {
        let manual = try file(trash, "deleted-by-me.txt")
        let (o, ours) = try trashedFixture(approved: true)
        offset += 3.9 * 86400; o.tick(); XCTAssertTrue(exists(ours), "before 4 days")
        offset += 0.2 * 86400; let r = o.tick()
        XCTAssertFalse(exists(ours)); XCTAssertEqual(r.deleted, 1)
        XCTAssertTrue(exists(manual), "items the user trashed themselves are never touched")
    }
    func testNoPermanentDeleteWithoutApproval_orWithBrokenNotifications() throws {
        var (o, ours) = try trashedFixture(approved: false)
        offset += 5 * 86400; o.tick(); XCTAssertTrue(exists(ours))
        XCTAssertNotNil(o.plan().deletionBlockedReason)
        (o, ours) = try { try trashedFixtureAgain() }()
        _ = o; _ = ours
    }
    func trashedFixtureAgain() throws -> (AutoOrganizer, URL) {
        try? fm.removeItem(at: trash.appendingPathComponent("old.txt"))
        let f = try file(desk, "old2.txt"); var cfg = AutoConfig(); cfg.permanentDeleteApproved = true
        let o = make(cfg, notificationsOK: false); settleTicks(o)
        offset += 48.1 * 3600; o.tick(); XCTAssertFalse(exists(f))
        offset += 5 * 86400; let r = o.tick()
        XCTAssertTrue(exists(trash.appendingPathComponent("old2.txt")), "notifications broken → permanent deletion stopped")
        XCTAssertTrue(r.notices.contains { $0.kind == .problem })
        return (o, trash.appendingPathComponent("old2.txt"))
    }
    func testRestoringFromTrashCancelsScheduledDelete() throws {
        let (o, ours) = try trashedFixture(approved: true)
        try fm.moveItem(at: ours, to: desk.appendingPathComponent("old.txt"))      // user puts it back
        offset += 5 * 86400; o.tick()
        XCTAssertTrue(exists(desk.appendingPathComponent("old.txt"))); XCTAssertEqual(o.state.trashed.count, 0)
    }
    func testTrashNoticeEvery6Hours() throws {
        let (o, _) = try trashedFixture(approved: true)
        offset += 1 * 3600
        XCTAssertEqual(o.tick().notices.filter { $0.kind == .trash }.count, 0, "first notice already sent at trashing time or within 6 h")
        offset += 6.1 * 3600
        let n = o.tick().notices.filter { $0.kind == .trash }
        XCTAssertEqual(n.count, 1); XCTAssertTrue(n.first?.body.contains("لا يمكن التراجع") ?? false)
    }

    // MARK: pause / undo
    func testPauseStopsEverythingAndUndoRestores() throws {
        let f = try file(dl, "song.mp3"); var cfg = AutoConfig(); cfg.paused = true
        let p = make(cfg); settleTicks(p); XCTAssertTrue(exists(f))
        let o = make(); settleTicks(o); XCTAssertFalse(exists(f))
        XCTAssertEqual(o.undoLast(1), 1); XCTAssertTrue(exists(f))
    }
    func testStateSurvivesRestart() throws {
        let o = make(); try file(desk, "a.txt"); settleTicks(o)
        let dir = home.appendingPathComponent("store"); try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        AutoStore.saveState(o.state, in: dir)
        let again = AutoStore.loadState(in: dir)
        XCTAssertEqual(again.tracked.count, o.state.tracked.count); XCTAssertNotNil(again.activatedAt)
    }
}
