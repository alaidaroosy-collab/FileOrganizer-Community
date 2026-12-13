import XCTest
import PDFKit
@testable import FOCore

final class ReportTests: XCTestCase {
    func testEveryPageCarriesTheDeveloperCreditAndTheSpaceSection() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("fo-rep-\(UUID())")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root.appendingPathComponent("مدينة"), withIntermediateDirectories: true)
        for i in 1...40 { try Data(repeating: UInt8(i), count: 400 + i).write(to: root.appendingPathComponent("مدينة/C\(1000 + i).MP4")) }
        for i in 1...12 { try Data(repeating: 7, count: 500).write(to: root.appendingPathComponent("مدينة/D\(2000 + i).MP4")) }   // 12 identical → duplicates
        var prof = Profile(); prof.deletionPolicy = .delete
        let scan = Scanner.scan(root: root, profile: prof)
        let plan = Planner(root: root, reviewRoot: root.deletingLastPathComponent().appendingPathComponent("rv"), profile: prof)
            .build(PlannerInput(entries: scan.entries, duplicates: DuplicateFinder.find(root: root, entries: scan.entries)))
        let sp = SpaceReport(volumeName: "Test", freeBefore: 10_000_000_000, freeAfter: 10_400_000_000, deletedBytes: 400_000_000)
        let out = root.appendingPathComponent("r.pdf")
        try ReportPDF(input: ReportInput(title: "اختبار", root: root, review: root, plan: plan, applied: true, space: sp)).write(to: out)
        let doc = try XCTUnwrap(PDFDocument(url: out))
        XCTAssertGreaterThanOrEqual(doc.pageCount, 1)
        for i in 0..<doc.pageCount {
            let t = doc.page(at: i)?.string ?? ""
            XCTAssertTrue(t.contains("YAHYA ALAIDAROUS"), "page \(i + 1) lacks the developer credit")
            XCTAssertTrue(t.contains("github.com/alaidaroosy-collab/FileOrganizer-Community"), "page \(i + 1) lacks the email")
        }
        let all = (0..<doc.pageCount).compactMap { doc.page(at: $0)?.string }.joined()
        XCTAssertTrue(all.contains("400") && all.contains("Test") || all.contains("MB") || all.contains("GB"), "space figures are printed")
        XCTAssertEqual(sp.measuredGain, 400_000_000)
    }

    func testSpaceReportMeasuresRealFreeSpace() {
        let free = SpaceReport.free(at: FileManager.default.temporaryDirectory)
        XCTAssertGreaterThan(free, 0)
        XCTAssertFalse(SpaceReport.volumeName(of: FileManager.default.temporaryDirectory).isEmpty)
    }
}
