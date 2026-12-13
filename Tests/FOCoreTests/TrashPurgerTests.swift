import XCTest
@testable import FOCore

final class TrashPurgerTests: XCTestCase {
    /// A fake `<volume>/.Trashes/<uid>` — the same shape the purger insists on.
    private func makeTrash() throws -> (volume: URL, trash: URL) {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fo-trash-\(UUID().uuidString)")
        let trash = base.appendingPathComponent(".Trashes").appendingPathComponent("\(getuid())")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        return (base, trash)
    }
    private func target(_ t: URL) -> TrashPurger.Target { .init(path: t.path, volume: t.deletingLastPathComponent().deletingLastPathComponent().path, isExternal: true) }

    func testSafeTargetShapes() {
        XCTAssertTrue(TrashPurger.isSafeTarget(NSHomeDirectory() + "/.Trash"))
        XCTAssertTrue(TrashPurger.isSafeTarget("/Volumes/X/.Trashes/\(getuid())"))
        XCTAssertFalse(TrashPurger.isSafeTarget("/Volumes/X/.Trashes/0"))
        XCTAssertFalse(TrashPurger.isSafeTarget("/Volumes/X"))
        XCTAssertFalse(TrashPurger.isSafeTarget("/Volumes/X/.Trashes/\(getuid())/sub"))
        XCTAssertFalse(TrashPurger.isSafeTarget(NSHomeDirectory()))
        XCTAssertFalse(TrashPurger.isSafeTarget("/"))
        XCTAssertFalse(TrashPurger.isSafeTarget("/Volumes/../.Trashes/\(getuid())"))
    }

    func testPurgeRefusesUnsafeTarget() {
        let r = TrashPurger.purge(.init(path: NSHomeDirectory(), volume: "/", isExternal: false))
        XCTAssertFalse(r.failures.isEmpty); XCTAssertEqual(r.removedFiles, 0)
    }

    func testEmptiesEverythingIncludingOrphansLockedAndReadOnly() throws {
        let (base, trash) = try makeTrash(); defer { try? FileManager.default.removeItem(at: base) }
        TrashPurger.testSandboxRoot = base.resolvingSymlinksInPath().path; defer { TrashPurger.testSandboxRoot = nil }
        let trash2 = base.resolvingSymlinksInPath().appendingPathComponent(".Trashes/\(getuid())")
        let fm = FileManager.default
        let folder = trash.appendingPathComponent("01-PDF")
        try fm.createDirectory(at: folder.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try Data(repeating: 1, count: 1000).write(to: folder.appendingPathComponent("a.pdf"))
        try Data(repeating: 2, count: 4096).write(to: folder.appendingPathComponent("._a.pdf"))
        try Data(repeating: 2, count: 4096).write(to: folder.appendingPathComponent("sub/._orphan.pdf"))
        let locked = trash.appendingPathComponent("locked.txt"); try Data("x".utf8).write(to: locked)
        chflags(locked.path, UInt32(UF_IMMUTABLE))                               // "uchg"
        let ro = trash.appendingPathComponent("readonly"); try fm.createDirectory(at: ro, withIntermediateDirectories: true)
        try Data("y".utf8).write(to: ro.appendingPathComponent("f.txt")); chmod(ro.path, 0o500)
        try fm.createSymbolicLink(at: trash.appendingPathComponent("link"), withDestinationURL: URL(fileURLWithPath: NSHomeDirectory()))
        try "arabic".write(to: trash.appendingPathComponent("ملف عربي "), atomically: true, encoding: .utf8)   // trailing space

        let t = target(trash2)
        let inv = TrashPurger.inventory(t)
        XCTAssertEqual(inv.first { $0.name == "01-PDF" }?.files, 1)
        XCTAssertEqual(inv.first { $0.name == "01-PDF" }?.appleDouble, 2)

        let dry = TrashPurger.purge(t, dryRun: true)
        XCTAssertGreaterThan(dry.removedFiles, 0)
        XCTAssertTrue(fm.fileExists(atPath: folder.path), "dry run must not delete")

        let r = TrashPurger.purge(t)
        XCTAssertTrue(r.isEmpty, "failures: \(r.failures) remaining: \(r.remaining)")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: trash.path).count, 0)
        XCTAssertTrue(fm.fileExists(atPath: NSHomeDirectory()), "a symlink must never be followed")
    }

    func testOnlyListedItemsAreRemoved() throws {
        let (base, trash) = try makeTrash(); defer { try? FileManager.default.removeItem(at: base) }
        TrashPurger.testSandboxRoot = base.resolvingSymlinksInPath().path; defer { TrashPurger.testSandboxRoot = nil }
        try Data("a".utf8).write(to: trash.appendingPathComponent("mine.txt"))
        try Data("b".utf8).write(to: trash.appendingPathComponent("users-own.txt"))
        let t = target(base.resolvingSymlinksInPath().appendingPathComponent(".Trashes/\(getuid())"))
        let r = TrashPurger.purge(t, only: ["mine.txt"])
        XCTAssertEqual(r.removedFiles, 1); XCTAssertEqual(r.remaining, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: trash.appendingPathComponent("users-own.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: trash.appendingPathComponent("mine.txt").path))
    }
}
