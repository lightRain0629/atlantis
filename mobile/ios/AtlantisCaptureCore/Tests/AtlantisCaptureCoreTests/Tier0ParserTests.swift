import Foundation
import XCTest
@testable import AtlantisCaptureCore

/// Runs the vectors shared with the Dart parser.
final class Tier0ParserTests: XCTestCase {
  static let fixtures = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appendingPathComponent("test/fixtures")

  struct Fixture: Decodable {
    struct Case: Decodable {
      let text: String
      let note: String?
      let expect: DeviceOperation?
    }

    let today: String
    let context: CaptureContext
    let cases: [Case]
  }

  func loadFixture() throws -> Fixture {
    let data = try Data(contentsOf: Self.fixtures.appendingPathComponent("capture_tier0_cases.json"))
    return try JSONDecoder().decode(Fixture.self, from: data)
  }

  func testSharedVectors() throws {
    let fixture = try loadFixture()
    XCTAssertGreaterThanOrEqual(fixture.cases.count, 40)
    XCTAssertGreaterThanOrEqual(fixture.cases.filter { $0.expect == nil }.count, 10)

    for vector in fixture.cases {
      let result = Tier0Parser.parse(vector.text, context: fixture.context, today: fixture.today)
      let label = "\(vector.text) (\(vector.note ?? ""))"
      guard let expected = vector.expect else {
        XCTAssertNil(result, label)
        continue
      }
      guard let result else {
        XCTFail("no result: \(label)")
        continue
      }
      XCTAssertEqual(result.parser, "device:rules", label)
      XCTAssertEqual(result.operations, [expected], label)
      XCTAssertEqual(result.confidence, expected.confidence, label)
    }
  }

  func testLexiconMatchesSharedJSON() throws {
    let data = try Data(contentsOf: Self.fixtures.appendingPathComponent("capture_tier0_lexicon.json"))
    let shared = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
    let mutable = NSMutableDictionary(dictionary: shared)
    mutable.removeObject(forKey: "about")
    let ours = try JSONSerialization.jsonObject(with: JSONSerialization.data(withJSONObject: Tier0Lexicon.jsonObject)) as? NSDictionary
    XCTAssertEqual(ours, mutable)
  }

  func testRulesTierWrapsTheParser() async throws {
    let fixture = try loadFixture()
    let tier = RulesTier()
    XCTAssertEqual(tier.parser, "device:rules")
    let result = await tier.parse("coffee 25 manat", context: fixture.context, today: fixture.today)
    XCTAssertEqual(result?.confidence, 0.9)
    let blocked = await tier.parse("borrowed 5 tmt", context: fixture.context, today: fixture.today)
    XCTAssertNil(blocked)
  }

  func testNumbers() {
    XCTAssertEqual(Tier0Parser.parseNumber("1,000"), "1000")
    XCTAssertEqual(Tier0Parser.parseNumber("0.125"), "0.125")
    XCTAssertEqual(Tier0Parser.parseNumber("1.000.000"), "1000000")
    XCTAssertEqual(Tier0Parser.parseNumber("1,000.25"), "1000.25")
    XCTAssertEqual(Tier0Parser.parseNumber("025"), "25")
    XCTAssertNil(Tier0Parser.parseNumber("1.23456"))
    XCTAssertNil(Tier0Parser.parseNumber("1,00,0"))
  }
}
