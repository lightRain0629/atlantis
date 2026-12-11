import Foundation
import XCTest
@testable import AtlantisCaptureCore

/// Tier 1 with the model behind `CaptureLanguageModel`: the gates, the
/// timeout, and how drafts become operations.
final class ModelTierTests: XCTestCase {
  static let today = "2026-12-11"

  static let context = CaptureContext(
    version: "v", today: today, familyCurrency: "TMT",
    accounts: [
      .init(id: "cash-tmt", name: "Cash (TMT)", currency: "TMT", everyday: true),
      .init(id: "cash-usd", name: "Cash (USD)", currency: "USD", everyday: true),
      .init(id: "savings-tmt", name: "Savings (TMT)", currency: "TMT"),
      .init(id: "savings-usd", name: "Savings (USD)", currency: "USD"),
    ],
    categories: [.init(id: "coffee", name: "Coffee"), .init(id: "groceries", name: "Groceries"), .init(id: "salary", name: "Salary")],
    counterparties: [.init(name: "Batyr", aliases: ["Батыр"])]
  )

  final class FakeModel: CaptureLanguageModel, @unchecked Sendable {
    var isAvailable = true
    var languages: Set<String> = ["en"]
    var reply = ModelReply(operations: [])
    var delay: TimeInterval = 0
    var error: Error?
    private(set) var calls = 0
    private(set) var lastPrompt = ""

    func supports(language: String) -> Bool { languages.contains(language) }

    func draft(instructions: String, prompt: String, schema: ModelSchema) async throws -> ModelReply {
      calls += 1
      lastPrompt = prompt
      if delay > 0 { usleep(useconds_t(delay * 1_000_000)) } // ignores cancellation on purpose
      if let error { throw error }
      return reply
    }
  }

  func resolve(_ drafts: [ModelDraft], _ text: String) -> DeviceParseResult? {
    ModelDraftResolver.resolve(
      ModelReply(operations: drafts), text: text, context: Self.context, today: Self.today, parser: "device:apple_fm"
    )
  }

  // MARK: Gates

  func testRunsOnlyWhenAvailableAndTheLanguageIsSupported() async {
    let model = FakeModel()
    model.reply = ModelReply(operations: [ModelDraft(kind: "expense", amount: 25, currency: "TMT", category: "Coffee")])
    let tier = ModelTier(model: model)

    let english = await tier.parse("coffee 25 manat", context: Self.context, today: Self.today)
    XCTAssertEqual(english?.parser, "device:apple_fm")
    XCTAssertEqual(english?.operations.first?.categoryID, "coffee")
    XCTAssertTrue(model.lastPrompt.contains("coffee 25 manat"))
    XCTAssertTrue(model.lastPrompt.contains("Cash (TMT) (TMT, everyday)"))

    let russian = await tier.parse("кофе 25 манат", context: Self.context, today: Self.today)
    XCTAssertNil(russian, "Russian isn't in the model's languages")
    XCTAssertEqual(model.calls, 1)

    model.languages.insert("ru")
    let supported = await tier.parse("кофе 25 манат", context: Self.context, today: Self.today)
    XCTAssertNotNil(supported)

    model.isAvailable = false
    let off = await tier.parse("coffee 25 manat", context: Self.context, today: Self.today)
    XCTAssertNil(off)
    XCTAssertEqual(model.calls, 2)

    model.isAvailable = true
    let noAccounts = await tier.parse("coffee 25 manat", context: CaptureContext(), today: Self.today)
    XCTAssertNil(noAccounts)
  }

  func testGivesUpAtTheTimeoutAndOnErrors() async {
    let model = FakeModel()
    model.reply = ModelReply(operations: [ModelDraft(kind: "expense", amount: 25, currency: "TMT", category: "Coffee")])
    model.delay = 2
    let started = Date()
    let slow = await ModelTier(model: model, timeout: 0.2).parse("coffee 25 manat", context: Self.context, today: Self.today)
    XCTAssertNil(slow)
    XCTAssertLessThan(Date().timeIntervalSince(started), 1.5, "returns at the deadline even if the model ignores cancellation")

    model.delay = 0
    model.error = NSError(domain: "guardrail", code: 1)
    let failed = await ModelTier(model: model).parse("coffee 25 manat", context: Self.context, today: Self.today)
    XCTAssertNil(failed)
  }

  func testLanguageDetection() {
    XCTAssertEqual(CaptureLanguage.detect("coffee 25 manat"), "en")
    XCTAssertEqual(CaptureLanguage.detect("bought groceries, it cost me 100 TMT"), "en")
    XCTAssertEqual(CaptureLanguage.detect("кофе 25 манат"), "ru")
    XCTAssertEqual(CaptureLanguage.detect("занял 200 долларов у Батыра"), "ru")
    XCTAssertEqual(CaptureLanguage.detect("Batyrdan 50 dollar karz aldym"), "tk")
    XCTAssertEqual(CaptureLanguage.detect("düýn kofe üçin 18 manat"), "tk")
    XCTAssertEqual(CaptureLanguage.detect("kofe 20 manat we taksi 10 manat"), "tk")
    XCTAssertNil(CaptureLanguage.detect("25"))
  }

  // MARK: Names to ids

  func testMapsNamesToIDs() throws {
    let result = try XCTUnwrap(resolve(
      [ModelDraft(kind: "expense", amount: 100, currency: "TMT", account: "Cash (TMT)", category: "Groceries", name: "Groceries")],
      "bought groceries, it cost me 100 TMT"
    ))
    XCTAssertEqual(result.operations, [DeviceOperation(
      kind: "expense", amount: "100", currency: "TMT", accountID: "cash-tmt", categoryID: "groceries",
      name: "Groceries", date: Self.today, confidence: 0.9
    )])
    XCTAssertEqual(result.confidence, 0.9)
  }

  func testAccountRules() throws {
    // No account: the everyday one for the currency.
    let everyday = try XCTUnwrap(resolve([ModelDraft(kind: "income", amount: 1000, currency: "USD", category: "Salary")], "got salary 1000 usd"))
    XCTAssertEqual(everyday.operations[0].accountID, "cash-usd")
    XCTAssertEqual(everyday.confidence, 0.9)

    // An unnamed savings account is replaced and the result is capped.
    let unnamed = try XCTUnwrap(resolve(
      [ModelDraft(kind: "expense", amount: 25, currency: "TMT", account: "Savings (TMT)", category: "Coffee")], "coffee 25 manat"
    ))
    XCTAssertEqual(unnamed.operations[0].accountID, "cash-tmt")
    XCTAssertEqual(unnamed.confidence, 0.8)

    // A named one stays; in another currency its sibling is used.
    let named = try XCTUnwrap(resolve(
      [ModelDraft(kind: "expense", amount: 25, currency: "USD", account: "Savings (TMT)", category: "Coffee")], "coffee 25 usd from savings"
    ))
    XCTAssertEqual(named.operations[0].accountID, "savings-usd")
    XCTAssertEqual(named.confidence, 0.9)

    // Spending in a currency the picked everyday account doesn't hold: that currency's everyday account.
    let rerouted = try XCTUnwrap(resolve(
      [ModelDraft(kind: "expense", amount: 5, currency: "USD", account: "Cash (TMT)", category: "Coffee")], "coffee 5 dollars"
    ))
    XCTAssertEqual(rerouted.operations[0].accountID, "cash-usd")
  }

  func testTransfers() throws {
    let moved = try XCTUnwrap(resolve(
      [ModelDraft(kind: "transfer", amount: 500, currency: "USD", account: "Cash (USD)", toAccount: "Savings (TMT)", category: "Groceries")],
      "moved 500 dollars from cash to savings"
    ))
    XCTAssertEqual(moved.operations[0].toAccountID, "savings-usd")
    XCTAssertNil(moved.operations[0].categoryID, "refused on transfers")
    XCTAssertEqual(moved.confidence, 0.9)

    // An unnamed savings destination is a guess too far.
    XCTAssertNil(resolve(
      [ModelDraft(kind: "transfer", amount: 500, currency: "USD", account: "Cash (USD)", toAccount: "Savings (USD)")], "moved 500 dollars"
    ))
  }

  func testExchangesNeedARateAndStayBelowTheThreshold() throws {
    let text = "exchanged 100 dollars to manat at 19.8"
    let exchange = ModelDraft(kind: "exchange", amount: 100, currency: "USD", account: "Cash (USD)", toAccount: "Cash (TMT)", rate: 19.8)
    // The reverse leg some models add is dropped.
    let echo = ModelDraft(kind: "exchange", amount: 100, currency: "TMT", account: "Cash (TMT)", toAccount: "Cash (USD)")
    let result = try XCTUnwrap(resolve([exchange, echo], text))
    XCTAssertEqual(result.operations.count, 1)
    XCTAssertEqual(result.operations[0].rate, "19.8")
    XCTAssertEqual(result.operations[0].toAccountID, "cash-tmt")
    XCTAssertEqual(result.confidence, ModelDraftResolver.unprovenKindConfidence)
    XCTAssertLessThan(result.confidence, CaptureLadder.autoThreshold)

    var noRate = exchange
    noRate.rate = nil
    XCTAssertNil(resolve([noRate], text))
  }

  // MARK: Confidence caps

  func testDebtsAreCappedBelowTheThreshold() throws {
    let known = try XCTUnwrap(resolve(
      [ModelDraft(kind: "borrow", amount: 50, currency: "USD", account: "Cash (TMT)", person: "Batyr")], "Batyrdan 50 dollar karz aldym"
    ))
    XCTAssertEqual(known.operations[0].counterparty, DeviceCounterparty(name: "Batyr"))
    XCTAssertEqual(known.operations[0].accountID, "cash-usd")
    XCTAssertEqual(known.confidence, 0.8)
    XCTAssertLessThan(known.confidence, CaptureLadder.autoThreshold)

    // An alias with a case ending is the known person.
    let alias = try XCTUnwrap(resolve(
      [ModelDraft(kind: "repay_debt", amount: 50, currency: "USD", person: ModelSchema.newPerson, newPerson: "Батыру")], "вернул Батыру 50 долларов"
    ))
    XCTAssertEqual(alias.operations[0].counterparty?.name, "Batyr")

    // A new person must be in the words.
    let newPerson = try XCTUnwrap(resolve(
      [ModelDraft(kind: "lend", amount: 300, currency: "TMT", person: ModelSchema.newPerson, newPerson: "Merdan")], "lent 300 manat to Merdan"
    ))
    XCTAssertEqual(newPerson.operations[0].counterparty?.name, "Merdan")
    XCTAssertNil(resolve(
      [ModelDraft(kind: "borrow", amount: 120, currency: "TMT", person: "Batyr", newPerson: "Batyr")], "borrowed 120 tmt from B"
    ), "B isn't Batyr")
    XCTAssertNil(resolve([ModelDraft(kind: "lend", amount: 300, currency: "TMT")], "lent 300 manat"), "a debt needs a person")
  }

  func testTheWordsSetADebtsDirection() throws {
    let flipped = try XCTUnwrap(resolve(
      [ModelDraft(kind: "borrow", amount: 40, currency: "USD", person: ModelSchema.newPerson, newPerson: "Arslan")],
      "gave Arslan 40 dollars as a loan"
    ))
    XCTAssertEqual(flipped.operations[0].kind, "lend")
    XCTAssertEqual(flipped.confidence, 0.8, "still below the threshold: the server checks it when online")

    let received = try XCTUnwrap(resolve(
      [ModelDraft(kind: "repay_debt", amount: 70, currency: "TMT", person: "Batyr")], "Батыр вернул мне 70 манат"
    ))
    XCTAssertEqual(received.operations[0].kind, "collect_debt")

    XCTAssertNil(resolve(
      [ModelDraft(kind: "income", amount: 30, currency: "USD", category: "Salary")], "Arslana 30 dollar gaýtardym"
    ), "a model that missed the debt is dropped")

    let unsure = try XCTUnwrap(resolve(
      [ModelDraft(kind: "borrow", amount: 90, currency: "USD", person: ModelSchema.newPerson, newPerson: "Merdan")],
      "Merdan borrowed 90 USD"
    ))
    XCTAssertEqual(unsure.operations[0].kind, "borrow", "a new person may be the subject: the model's kind stays")
  }

  func testGuessesAndMissingCategoriesLowerTheConfidence() throws {
    let noCurrency = try XCTUnwrap(resolve([ModelDraft(kind: "expense", amount: 25, currency: "TMT", category: "Coffee")], "coffee 25"))
    XCTAssertEqual(noCurrency.confidence, 0.8)
    let noCategory = try XCTUnwrap(resolve([ModelDraft(kind: "expense", amount: 25, currency: "TMT")], "lunch 25 manat"))
    XCTAssertEqual(noCategory.confidence, 0.7)
    let debtWords = try XCTUnwrap(resolve(
      [ModelDraft(kind: "income", amount: 30, currency: "USD", category: "Salary")], "Arslan sent my salary, 30 dollars"
    ))
    XCTAssertEqual(debtWords.confidence, 0.8, "a word tier 0 leaves to the server caps plain income")
    let person = try XCTUnwrap(resolve(
      [ModelDraft(kind: "expense", amount: 30, currency: "TMT", category: "Groceries")], "groceries for Batyr 30 manat"
    ))
    XCTAssertEqual(person.confidence, 0.8)
  }

  func testDraftsThatContradictTheWordsAreDropped() {
    let coffee = ModelDraft(kind: "expense", amount: 25, currency: "TMT", category: "Coffee")
    var madeUp = coffee
    madeUp.amount = 2.5
    XCTAssertNil(resolve([madeUp], "coffee 25 manat"), "the amount isn't in the words")
    var wrongCurrency = coffee
    wrongCurrency.currency = "USD"
    XCTAssertNil(resolve([wrongCurrency], "coffee 25 manat"))
    var notHeld = coffee
    notHeld.currency = "EUR"
    XCTAssertNil(resolve([notHeld], "coffee 25"), "no account holds EUR")
    var flipped = coffee
    flipped.kind = "expense"
    flipped.category = "Salary"
    XCTAssertNil(resolve([flipped], "got salary 25 manat, received"), "income words on an expense")
    XCTAssertNil(resolve([coffee, ModelDraft(kind: "unclear", amount: 25)], "coffee 25 manat"))
    XCTAssertNil(resolve([coffee, coffee], "coffee 25 manat"), "more records than amounts")
    XCTAssertNil(resolve([], "coffee 25 manat"))
  }

  func testSeveralOperationsAndYesterday() throws {
    let result = try XCTUnwrap(resolve([
      ModelDraft(kind: "expense", amount: 15, currency: "TMT", category: "Groceries"),
      ModelDraft(kind: "expense", amount: 5, currency: "TMT"),
    ], "yesterday groceries 15 manat and water 5 manat"))
    XCTAssertEqual(result.operations.map(\.amount), ["15", "5"])
    XCTAssertEqual(result.operations.map(\.date), ["2026-12-10", "2026-12-10"])
    XCTAssertEqual(result.confidence, 0.7, "the lowest operation's")
  }

  func testAmountsWithMultipliersAndDecimals() throws {
    let thousand = try XCTUnwrap(resolve([ModelDraft(kind: "income", amount: 1500, currency: "USD", category: "Salary")], "salary 1.5k usd"))
    XCTAssertEqual(thousand.operations[0].amount, "1500")
    let decimal = try XCTUnwrap(resolve([ModelDraft(kind: "expense", amount: 25.5, currency: "TMT", category: "Coffee")], "coffee 25,5 manat"))
    XCTAssertEqual(decimal.operations[0].amount, "25.5")
  }

  // MARK: Model output

  func testDecodesTheModelJSON() {
    let json: [String: Any] = ["operations": [
      ["kind": "borrow", "amount": 120, "currency": "TMT", "account": "Cash (TMT)", "contact": "(someone else)", "new_contact": " Arslan "],
      ["kind": "expense", "amount": "25,5", "category": "Coffee", "rate": NSNull()],
      ["kind": "expense"],
      ["amount": 3],
    ]]
    let reply = ModelReply.decode(json)
    XCTAssertEqual(reply.operations, [
      ModelDraft(kind: "borrow", amount: 120, currency: "TMT", account: "Cash (TMT)", person: "(someone else)", newPerson: "Arslan"),
      ModelDraft(kind: "expense", amount: 25.5, category: "Coffee"),
    ])
    XCTAssertEqual(ModelReply.decode("nonsense"), ModelReply(operations: []))
  }

  func testSchemaListsOnlyTheFamilysNames() {
    let schema = ModelSchema(context: Self.context)
    XCTAssertEqual(schema.accounts, ["Cash (TMT)", "Cash (USD)", "Savings (TMT)", "Savings (USD)"])
    XCTAssertEqual(schema.categories, ["Coffee", "Groceries", "Salary"])
    XCTAssertEqual(schema.people, ["Batyr", ModelSchema.newPerson])
    XCTAssertEqual(schema.currencies, ["TMT", "USD"])
    XCTAssertTrue(ModelPrompt.instructions(context: Self.context).contains("account Cash (TMT), category Coffee"))
  }

  // MARK: Siri AI fields

  func testStructuredFieldsBuildTheOperationDirectly() throws {
    let fields = StructuredCapture(amount: 100, currency: "manat", kind: "expense", categoryID: "groceries")
    let result = try XCTUnwrap(fields.result(text: "I spent a hundred manat on groceries", context: Self.context, today: Self.today))
    XCTAssertEqual(result.parser, "device:apple_fm")
    XCTAssertEqual(result.operations, [DeviceOperation(
      kind: "expense", amount: "100", currency: "TMT", accountID: "cash-tmt", categoryID: "groceries",
      name: "Groceries", date: Self.today, confidence: 0.9
    )])

    let account = StructuredCapture(amount: 20, kind: "expense", accountID: "savings-usd", categoryID: "coffee")
    let fromSavings = try XCTUnwrap(account.result(text: "coffee", context: Self.context, today: Self.today))
    XCTAssertEqual(fromSavings.operations[0].accountID, "savings-usd")
    XCTAssertEqual(fromSavings.operations[0].currency, "USD")
    XCTAssertEqual(fromSavings.confidence, 0.9)

    let debt = StructuredCapture(amount: 120, currency: "TMT", kind: "borrow", counterparty: "Batyr")
    XCTAssertEqual(debt.result(text: "borrowed from Batyr", context: Self.context, today: Self.today)?.confidence, 0.8)

    XCTAssertNil(StructuredCapture(amount: 100, currency: "TMT").result(text: "x", context: Self.context, today: Self.today), "no kind")
    XCTAssertNil(StructuredCapture(kind: "expense").result(text: "x", context: Self.context, today: Self.today), "no amount")
    XCTAssertNil(StructuredCapture(amount: 5, kind: "expense", accountID: "gone").result(text: "x", context: Self.context, today: Self.today))
    XCTAssertTrue(StructuredCapture().isEmpty)
  }
}
