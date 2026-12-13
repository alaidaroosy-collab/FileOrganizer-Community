import XCTest
@testable import FOCore

final class DeepDuplicateTests: XCTestCase {
    var home: URL!, ext: URL!, log: URL!
    let fm = FileManager.default
    override func setUpWithError() throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fo-deep-\(UUID().uuidString)")
        try fm.createDirectory(at: base, withIntermediateDirectories: true); let base2 = URL(fileURLWithPath: DeepScanner.canon(base.path))
        home = base2.appendingPathComponent("home"); ext = base2.appendingPathComponent("PROJECT"); log = base2.appendingPathComponent("log/deep.jsonl")
        for d in ["Downloads", "Documents", "Library/Application Support/SomeApp", "Library/Containers/com.x.app/Data"] { try fm.createDirectory(at: home.appendingPathComponent(d), withIntermediateDirectories: true) }
        try fm.createDirectory(at: ext.appendingPathComponent("Client/Photos"), withIntermediateDirectories: true)
        try fm.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? fm.removeItem(at: home.deletingLastPathComponent()) }

    func data(_ tag: String, _ n: Int = 5000) -> Data { Data((0..<n).map { UInt8(truncatingIfNeeded: ($0 &* 31) &+ tag.hashValue &+ tag.utf8.count) }) }
    func write(_ u: URL, _ d: Data) throws { try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try d.write(to: u) }
    func opts(refs: Set<String> = []) -> DeepScanOptions {
        var o = DeepScanOptions(systemRoots: DeepScanOptions.defaultSystemRoots(home: home), externalRoots: [ext]); o.minSize = 100; o.referencedPaths = refs; o.home = home.path; return o
    }
    func roots() -> [URL] { DeepScanOptions.defaultSystemRoots(home: home) }
    func verdict(_ r: DeepScanReport, _ path: String) -> DeepVerdict? { r.groups.flatMap(\.duplicates).first { $0.copy.path == path }?.verdict }

    func testSameContentDifferentNamesIsOneGroup_andSameSizeDifferentContentIsNot() throws {
        let d = data("A")
        let prim = ext.appendingPathComponent("Client/Photos/final.mov"); try write(prim, d)
        let a = home.appendingPathComponent("Downloads/final copy.mov"), b = home.appendingPathComponent("Downloads/A001_final.mov"), c = home.appendingPathComponent("Documents/final (1).mov")
        for u in [a, b, c] { try write(u, d) }
        let other = home.appendingPathComponent("Downloads/same-size-other.mov"); try write(other, data("B"))
        let r = DeepScanner.scan(opts())
        for u in [a, b, c] { XCTAssertEqual(verdict(r, u.path), .safeDuplicate, u.lastPathComponent) }
        XCTAssertNil(verdict(r, other.path), "same size is not evidence")
        XCTAssertEqual(r.groups.count, 1); XCTAssertEqual(r.groups[0].primary?.path, prim.path)
        XCTAssertEqual(r.safeBytes, Int64(d.count * 3))
        XCTAssertEqual(r.safeByCategory["Downloads Duplicates"], Int64(d.count * 2))
    }
    func testNoExternalCopyNeverGivesSafeVerdict() throws {
        let d = data("C"); try write(home.appendingPathComponent("Downloads/x.mov"), d); try write(home.appendingPathComponent("Documents/x copy.mov"), d)
        let r = DeepScanner.scan(opts())
        XCTAssertEqual(r.count(.safeDuplicate), 0); XCTAssertEqual(r.count(.reviewRequired), 1, "one system copy is kept as the original")
    }
    func testAppDataAndProjectReferencesAreNotSafe() throws {
        let d = data("D"); try write(ext.appendingPathComponent("Client/Photos/p.png"), d)
        let app = home.appendingPathComponent("Library/Containers/com.x.app/Data/p.png"), ref = home.appendingPathComponent("Documents/p-used.png"), plain = home.appendingPathComponent("Downloads/p.png")
        for u in [app, ref, plain] { try write(u, d) }
        let r = DeepScanner.scan(opts(refs: [ref.path]))
        XCTAssertEqual(verdict(r, app.path), .verifyFirst); XCTAssertEqual(verdict(r, ref.path), .protected); XCTAssertEqual(verdict(r, plain.path), .safeDuplicate)
    }
    func testCopiesInsideGitRepoOrAdobeFolderAreNeverSafe() throws {
        let d = data("H"); try write(ext.appendingPathComponent("Client/Photos/fix.mp4"), d)
        let repo = home.appendingPathComponent("Documents/SomeEngine"); try fm.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
        let fixture = repo.appendingPathComponent("tests/fixtures/fix.mp4"), adobe = home.appendingPathComponent("Documents/Adobe/Premiere/fix.mp4"), plain = home.appendingPathComponent("Downloads/fix.mp4")
        for u in [fixture, adobe, plain] { try write(u, d) }
        let r = DeepScanner.scan(opts())
        XCTAssertEqual(verdict(r, fixture.path), .verifyFirst); XCTAssertEqual(verdict(r, adobe.path), .verifyFirst); XCTAssertEqual(verdict(r, plain.path), .safeDuplicate)
        let g = r.groups.map { g -> DeepGroup in var g = g; for i in g.duplicates.indices { g.duplicates[i].verdict = .safeDuplicate }; return g }   // even if a stale report said "safe"
        let o = DeepExecutor.clean(groups: g, policy: .delete, allowedRoots: roots(), referencedPaths: [], log: log, isMounted: { _ in true })
        XCTAssertTrue(fm.fileExists(atPath: fixture.path) && fm.fileExists(atPath: adobe.path), "the executor re-checks on its own")
        XCTAssertEqual(o.removed, 1)
    }
    func testUnzipAnyFileCopiesGoToTrashOnly_evenWhenDeleteIsRequested() throws {
        let d = data("I"); try write(ext.appendingPathComponent("Client/Photos/clip.mov"), d)
        let unzip = home.appendingPathComponent("Library/Containers/com.Ababe.UnzipAnyFile/Data/Library/Application Support/X/clip.mov.mov"); try write(unzip, d)
        let other = home.appendingPathComponent("Library/Containers/com.other.app/Data/clip.mov"); try write(other, d)
        let r = DeepScanner.scan(opts())
        XCTAssertEqual(verdict(r, unzip.path), .safeDuplicate); XCTAssertEqual(r.groups[0].duplicates.first { $0.copy.path == unzip.path }?.trashOnly, true)
        XCTAssertEqual(verdict(r, other.path), .verifyFirst, "other apps stay protected")
        var trashed: [URL] = []
        let o = DeepExecutor.clean(groups: r.groups, policy: .delete, allowedRoots: roots(), referencedPaths: [], log: log, isMounted: { _ in true }, trasher: { u in trashed.append(u); try FileManager.default.removeItem(at: u) })
        XCTAssertEqual(o.removed, 1); XCTAssertEqual(trashed.count, 1, "permanent delete was downgraded to Trash")
        XCTAssertEqual(logLines().last?.policy, "trash"); XCTAssertTrue(fm.fileExists(atPath: other.path))
    }
    func testProtectedPathsAreReported() throws {
        let locked = home.appendingPathComponent("Documents/locked"); try fm.createDirectory(at: locked, withIntermediateDirectories: true)
        try write(locked.appendingPathComponent("a.bin"), data("E")); chmod(locked.path, 0o000); defer { chmod(locked.path, 0o755) }
        let r = DeepScanner.scan(opts()); XCTAssertTrue(r.protectedPaths.contains { $0.path.hasSuffix("locked") })
    }

    // MARK: executor
    func setup() throws -> (DeepScanReport, URL, URL, Data) {
        let d = data("F"); let prim = ext.appendingPathComponent("Client/Photos/IMG_1001.JPG"); try write(prim, d)
        let dup = home.appendingPathComponent("Downloads/IMG_1001.JPG"); try write(dup, d)
        return (DeepScanner.scan(opts()), prim, dup, d)
    }
    func logLines() -> [DeepDeleteRecord] {
        guard let s = try? String(contentsOf: log) else { return [] }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return s.split(separator: "\n").compactMap { try? dec.decode(DeepDeleteRecord.self, from: Data($0.utf8)) }
    }
    func testPermanentDeleteRemovesOnlyTheProvenCopy_andLogsEverything() throws {
        let (r, prim, dup, _) = try setup()
        let o = DeepExecutor.clean(groups: r.groups, policy: .delete, allowedRoots: roots(), referencedPaths: [], log: log, isMounted: { _ in true })
        XCTAssertEqual(o.removed, 1); XCTAssertFalse(fm.fileExists(atPath: dup.path)); XCTAssertTrue(fm.fileExists(atPath: prim.path), "0 lost originals")
        let l = logLines(); XCTAssertEqual(l.count, 1)
        XCTAssertEqual(l[0].result, "deleted"); XCTAssertEqual(l[0].primaryPath, prim.path); XCTAssertEqual(l[0].sha256, r.groups[0].sha256); XCTAssertEqual(l[0].path, dup.path)
    }
    func testRefusesWhenOriginalMissingDiskUnmountedOrContentChanged() throws {
        var (r, prim, dup, d) = try setup()
        var o = DeepExecutor.clean(groups: r.groups, policy: .delete, allowedRoots: roots(), referencedPaths: [], log: log, isMounted: { _ in false })
        XCTAssertEqual(o.removed, 0); XCTAssertTrue(fm.fileExists(atPath: dup.path), "disk not connected")
        try fm.removeItem(at: prim)
        o = DeepExecutor.clean(groups: r.groups, policy: .delete, allowedRoots: roots(), referencedPaths: [], log: log, isMounted: { _ in true })
        XCTAssertEqual(o.removed, 0); XCTAssertTrue(fm.fileExists(atPath: dup.path), "original gone → this is now the only copy")
        try write(prim, d); var changed = d; changed[0] ^= 0xFF; try write(dup, changed)
        o = DeepExecutor.clean(groups: r.groups, policy: .delete, allowedRoots: roots(), referencedPaths: [], log: log, isMounted: { _ in true })
        XCTAssertEqual(o.removed, 0); XCTAssertTrue(fm.fileExists(atPath: dup.path), "edited since the scan")
        XCTAssertEqual(logLines().filter { $0.result.hasPrefix("refused") }.count, 3)
        _ = r; r = DeepScanReport()
    }
    func testRefusesHardLinkAndProjectReferenceAndOutsideRoots() throws {
        let d = data("G"); let prim = ext.appendingPathComponent("Client/Photos/a.mov"); try write(prim, d)
        let link = home.appendingPathComponent("Downloads/a-link.mov"); try fm.linkItem(at: prim, to: link)      // same inode: nothing to gain
        let ref = home.appendingPathComponent("Downloads/a-ref.mov"); try write(ref, d)
        let r = DeepScanner.scan(opts())
        var o = DeepExecutor.clean(groups: r.groups, policy: .delete, allowedRoots: roots(), referencedPaths: [ref.path], log: log, isMounted: { _ in true })
        XCTAssertEqual(o.removed, 0); XCTAssertTrue(fm.fileExists(atPath: ref.path)); XCTAssertTrue(fm.fileExists(atPath: prim.path))
        o = DeepExecutor.clean(groups: r.groups, policy: .delete, allowedRoots: [home.appendingPathComponent("Pictures")], referencedPaths: [], log: log, isMounted: { _ in true })
        XCTAssertEqual(o.removed, 0, "outside the allowed roots")
    }
    func testTrashAndQuarantinePoliciesAreHonoured() throws {
        var (r, prim, dup, _) = try setup(); var trashed: [URL] = []
        var o = DeepExecutor.clean(groups: r.groups, policy: .trash, allowedRoots: roots(), referencedPaths: [], log: log, isMounted: { _ in true }, trasher: { u in trashed.append(u); try FileManager.default.removeItem(at: u) })
        XCTAssertEqual(o.removed, 1); XCTAssertEqual(trashed.count, 1); XCTAssertTrue(logLines().last?.result == "trashed")
        (r, prim, dup, _) = try (DeepScanner.scan(opts()), prim, dup, Data())
        try write(dup, try Data(contentsOf: prim))
        r = DeepScanner.scan(opts()); let review = home.deletingLastPathComponent().appendingPathComponent("review")
        o = DeepExecutor.clean(groups: r.groups, policy: .quarantine, reviewFolder: review, allowedRoots: roots(), referencedPaths: [], log: log, isMounted: { _ in true })
        XCTAssertEqual(o.removed, 1); XCTAssertTrue(fm.fileExists(atPath: review.appendingPathComponent("IMG_1001.JPG").path)); XCTAssertTrue(fm.fileExists(atPath: prim.path))
    }
}
