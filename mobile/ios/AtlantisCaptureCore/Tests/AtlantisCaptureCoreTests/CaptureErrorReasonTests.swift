import XCTest
@testable import AtlantisCaptureCore

final class CaptureErrorReasonTests: XCTestCase {
  private func detail(_ code: String, currency: String? = nil) -> [String: Any] {
    var detail: [String: Any] = [
      "operation_index": 0,
      "field": "to_account_id",
      "code": code,
      "message": "Server wording.",
      "account": ["id": "a1", "name": "Trust Wallet", "currency": "USDT"],
      "to_account": ["id": "a2", "name": "RedotPay", "currency": "USD"],
    ]
    if let currency { detail["currency"] = currency }
    return detail
  }

  private func payload(details: [[String: Any]]? = nil, message: String? = "Capture operations are invalid",
                       errors: [String] = ["operations[0].to_account_id has a different currency (USD); use kind exchange"]) -> [String: Any] {
    var payload: [String: Any] = ["error": "validation_failed", "errors": errors]
    if let message { payload["message"] = message }
    if let details { payload["details"] = details }
    return payload
  }

  func testCurrencyMismatchNamesBothAccounts() {
    XCTAssertEqual(
      CaptureErrorReason.spoken(from: payload(details: [detail("currency_mismatch")])),
      "Trust Wallet (USDT) and RedotPay (USD) use different currencies. Say how much arrived, or log it as an exchange."
    )
  }

  func testOtherKnownCodes() {
    XCTAssertEqual(
      CaptureErrorReason.spoken(from: payload(details: [detail("same_currency", currency: "USD")])),
      "Trust Wallet (USDT) and RedotPay (USD) both use USD. Log it as a transfer instead."
    )
    XCTAssertEqual(
      CaptureErrorReason.spoken(from: payload(details: [detail("currency_not_source", currency: "EUR")])),
      "The money leaves Trust Wallet (USDT), so the amount must be in USDT, not EUR."
    )
  }

  func testUnknownCodeUsesTheServerWords() {
    XCTAssertEqual(CaptureErrorReason.spoken(from: payload(details: [detail("something_new")])), "Server wording.")
  }

  func testWithoutDetailsFallsBackToMessageThenErrors() {
    XCTAssertEqual(CaptureErrorReason.spoken(from: payload(message: "text is too long")), "text is too long")
    XCTAssertEqual(CaptureErrorReason.spoken(from: payload(message: nil, errors: ["operations[0].amount must be greater than 0"])),
                   "operations[0].amount must be greater than 0")
    XCTAssertNil(CaptureErrorReason.spoken(from: nil))
    XCTAssertNil(CaptureErrorReason.spoken(from: ["error": "http_500"]))
  }

  func testAccountLabelKeepsANameThatAlreadyEndsWithItsCurrency() {
    XCTAssertEqual(CaptureErrorReason.accountLabel(name: "Cash (TMT)", currency: "TMT"), "Cash (TMT)")
    XCTAssertEqual(CaptureErrorReason.accountLabel(name: "RedotPay", currency: "USD"), "RedotPay (USD)")
    XCTAssertEqual(CaptureErrorReason.accountLabel(name: "RedotPay", currency: nil), "RedotPay")
  }
}
