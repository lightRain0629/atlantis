@testable import AtlantisLocalLLM
import XCTest

final class CaptureOutputTests: XCTestCase {
  let context = try! ParseContext.decode(Data("""
  {"today": "2026-12-08", "family_currency": "TMT",
   "accounts": [{"id": "a-tmt", "name": "Cash (TMT)", "currency": "TMT", "everyday": true},
                {"id": "a-usd", "name": "Cash (USD)", "currency": "USD", "everyday": true},
                {"id": "a-sav", "name": "Savings \\"USD\\"", "currency": "USD", "everyday": false}],
   "categories": [{"id": "c-coffee", "name": "Coffee"}],
   "counterparties": [{"name": "Batyr", "aliases": ["Батыр"]}],
   "history": [{"name": "taxi", "category_id": "c-coffee", "account_id": "a-tmt", "count": 3}]}
  """.utf8))

  func testMapsNamesToIds() throws {
    let raw = #"{"operations": [{"kind": "expense", "amount": 25, "currency": "TMT", "account": "Cash (TMT)", "category": "Coffee", "name": "Coffee", "confidence": 0.9}, {"kind": "borrow", "amount": 50, "currency": "USD", "account": "Cash (USD)", "counterparty": "Batyr", "date": "2026-12-07", "name": "Borrowed", "confidence": 0.8}], "questions": []}"#
    let (data, questions) = try CaptureOutput.resolve(raw: raw, context: context)
    let ops = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    XCTAssertEqual(ops.count, 2)
    XCTAssertEqual(ops[0]["account_id"] as? String, "a-tmt")
    XCTAssertEqual(ops[0]["category_id"] as? String, "c-coffee")
    XCTAssertEqual(ops[0]["date"] as? String, "2026-12-08")
    XCTAssertEqual((ops[1]["counterparty"] as? [String: String])?["name"], "Batyr")
    XCTAssertEqual(ops[1]["date"] as? String, "2026-12-07")
    XCTAssertTrue(questions.isEmpty)
  }

  func testYesterdayInTheWordsWinsOverTodaysDate() throws {
    let raw = #"{"operations": [{"kind": "expense", "amount": 15, "currency": "TMT", "account": "Cash (TMT)", "category": null, "date": "2026-12-08", "name": "Taxi", "confidence": 0.9}], "questions": []}"#
    let (data, _) = try CaptureOutput.resolve(raw: raw, context: context, text: "вчера такси 15 манат")
    let ops = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    XCTAssertEqual(ops[0]["date"] as? String, "2026-12-07")
    XCTAssertEqual(CaptureOutput.relativeDate(in: "düýn kofe 18 manat", today: "2026-12-01"), "2026-11-30")
    XCTAssertNil(CaptureOutput.relativeDate(in: "coffee 25 manat", today: "2026-12-08"))
  }

  func testKnownPeopleMatchDespiteCaseEndings() {
    XCTAssertEqual(CaptureOutput.knownPerson("Batyrdan", in: context), "Batyr")
    XCTAssertEqual(CaptureOutput.knownPerson("Батыру", in: context), "Batyr")
    XCTAssertNil(CaptureOutput.knownPerson("Merdan", in: context))
  }

  func testGrammarListsOnlyTheFamilyNames() {
    let grammar = CaptureGrammar.build(context: context)
    XCTAssertTrue(grammar.contains(#"account ::= "\"Cash (TMT)\"" | "\"Cash (USD)\"" | "\"Savings \\\"USD\\\"\"""#), grammar)
    XCTAssertTrue(grammar.contains(#"category ::= "\"Coffee\"""#))
  }

  func testPromptUsesEverydayNamesAndHistory() {
    XCTAssertTrue(CapturePrompt.systemPrompt(context: context).contains(#""account": "Cash (TMT)""#))
    let user = CapturePrompt.userMessage(context: context, text: "taxi 20")
    XCTAssertTrue(user.contains("- taxi → Coffee · Cash (TMT)"))
    XCTAssertTrue(user.contains("KNOWN PEOPLE: Batyr (Батыр)"))
    XCTAssertTrue(user.hasSuffix("WHAT THE PERSON SAID:\ntaxi 20"))
  }
}
