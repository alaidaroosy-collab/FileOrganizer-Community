import XCTest
@testable import FOCore

final class StructureTests: XCTestCase {
    func testStandardStructureResolvesEverySlot() {
        let s = StructureTemplate.standard
        XCTAssertEqual(s.validate(), [])
        XCTAssertEqual(s.path(for: .videoUsed), ["01 - فيديو", "01 - مستخدمة"])
        XCTAssertEqual(s.path(for: .photoLogo), ["02 - صور", "01 - شعارات"])
        XCTAssertEqual(s.path(for: .audioUsed), ["03 - صوت"], "falls back to the audio folder")
    }

    func testSuggestionsAreValid() {
        for t in StructureTemplate.suggestions { XCTAssertEqual(t.validate(), [], t.name) }
    }

    func testValidationCatchesProblems() {
        let bad = StructureTemplate(name: "x", folders: [FolderNode("فيديو", [.video]), FolderNode("فيديو", [.video])])
        let p = bad.validate()
        XCTAssertTrue(p.contains { $0.contains("لا يوجد مجلد يستقبل") })
        XCTAssertTrue(p.contains { $0.contains("أكثر من مجلد") })
        XCTAssertTrue(p.contains { $0.contains("مكرر") })
    }

    func testNamingTemplateKeepsNumberAndIsIdempotent() {
        var r = NamingRule(); r.enabled = true; r.template = "{المجلد} - {التاريخ} - {الاسم}"
        let v = ["{المجلد}": "الطائف", "{التاريخ}": "2026-04-02"]
        let once = r.render(name: "C0001.MP4", values: v)
        XCTAssertEqual(once, "الطائف - 2026-04-02 - C0001.MP4")
        XCTAssertNil(r.render(name: once!, values: v), "already named: untouched")
        XCTAssertEqual(r.render(name: "C0002.MP4", values: ["{المجلد}": "جدة"]), "جدة - C0002.MP4", "missing token dropped cleanly")
        r.template = "{المجلد}"
        XCTAssertNotNil(r.validate(), "template without {الاسم} is rejected")
        XCTAssertNil(r.render(name: "C0001.MP4", values: v))
    }

    func testOldProfileFileStillLoads() throws {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("old-profile-\(UUID()).json")
        try Data(#"{"name":"قديم","videoFolder":"فيديو","renameFiles":true,"maxPhotosPerUnit":30}"#.utf8).write(to: u)
        let p = try Profile.load(from: u)
        XCTAssertEqual(p.name, "قديم"); XCTAssertEqual(p.maxPhotosPerUnit, 30)
        XCTAssertEqual(p.structure, StructureTemplate.standard, "missing keys take defaults")
        try? FileManager.default.removeItem(at: u)
    }

    func testCustomStructureDrivesSorting() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("fo-struct-\(UUID())")
        defer { try? fm.removeItem(at: root) }
        for (p, c) in [("عميل أ/C0001.MP4", "v"), ("عميل أ/صورة.jpg", "p"), ("عميل أ/صوت.wav", "a"), ("عميل أ/النهائي.mp4", "r")] {
            let u = root.appendingPathComponent(p); try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try Data(c.utf8).write(to: u)
        }
        var prof = Profile(); prof.structure = StructureTemplate.suggestions[1]   // "بسيط: ثلاثة مجلدات"
        let plan = Planner(root: root, reviewRoot: root.appendingPathComponent("r"), profile: prof).build(PlannerInput(entries: Scanner.scan(root: root, profile: prof).entries))
        let d = Dictionary(uniqueKeysWithValues: plan.operations.map { ($0.source, $0.destination) })
        XCTAssertEqual(d["عميل أ/C0001.MP4"], "عميل أ/فيديو/C0001.MP4")
        XCTAssertEqual(d["عميل أ/صورة.jpg".nfc], "عميل أ/صور/صورة.jpg".nfc)
        XCTAssertEqual(d["عميل أ/صوت.wav".nfc], "عميل أ/مشروع/صوت.wav".nfc)
        XCTAssertEqual(d["عميل أ/النهائي.mp4".nfc], "عميل أ/فيديو/النهائي.mp4".nfc)
    }
}
