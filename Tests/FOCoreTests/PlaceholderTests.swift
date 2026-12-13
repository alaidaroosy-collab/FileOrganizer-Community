import XCTest
@testable import FOCore
final class PlaceholderTests: XCTestCase { func testProfileRoundTrip() throws { let p = Profile(); let d = try JSONEncoder().encode(p); XCTAssertEqual(try JSONDecoder().decode(Profile.self, from: d).name, p.name) } }
