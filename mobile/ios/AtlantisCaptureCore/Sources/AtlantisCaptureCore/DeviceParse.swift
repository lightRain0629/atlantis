import Foundation

/// A person on a debt operation: `{ "id": null, "name": "Batyr" }`. The
/// server matches the name or an alias on confirm, or creates the person.
public struct DeviceCounterparty: Codable, Equatable {
  public var name: String

  public init(name: String) {
    self.name = name
  }
}

/// One operation a phone-side parser produced, in the shape
/// `POST /api/v1/captures` accepts in `operations`.
public struct DeviceOperation: Codable, Equatable {
  public var kind: String
  public var amount: String
  public var currency: String
  public var accountID: String
  public var toAccountID: String?
  public var categoryID: String?
  public var name: String?
  public var date: String
  public var confidence: Double
  /// Debt kinds only.
  public var counterparty: DeviceCounterparty?
  /// `exchange`: units of the destination currency per unit of `currency`.
  public var rate: String?
  /// `exchange`: the amount that arrived.
  public var toAmount: String?

  public init(
    kind: String, amount: String, currency: String, accountID: String,
    toAccountID: String? = nil, categoryID: String? = nil, name: String? = nil,
    date: String, confidence: Double,
    counterparty: DeviceCounterparty? = nil, rate: String? = nil, toAmount: String? = nil
  ) {
    self.kind = kind
    self.amount = amount
    self.currency = currency
    self.accountID = accountID
    self.toAccountID = toAccountID
    self.categoryID = categoryID
    self.name = name
    self.date = date
    self.confidence = confidence
    self.counterparty = counterparty
    self.rate = rate
    self.toAmount = toAmount
  }

  enum CodingKeys: String, CodingKey {
    case kind, amount, currency, name, date, confidence, counterparty, rate
    case accountID = "account_id"
    case toAccountID = "to_account_id"
    case categoryID = "category_id"
    case toAmount = "to_amount"
  }

  /// For `JSONSerialization` request bodies.
  public var jsonObject: [String: Any] {
    var object: [String: Any] = [
      "kind": kind, "amount": amount, "currency": currency,
      "account_id": accountID, "date": date, "confidence": confidence,
    ]
    object["to_account_id"] = toAccountID
    object["category_id"] = categoryID
    object["name"] = name
    object["counterparty"] = counterparty.map { ["id": NSNull(), "name": $0.name] as [String: Any] }
    object["rate"] = rate
    object["to_amount"] = toAmount
    return object
  }
}

/// Operations from one on-device tier, sent with its `parser` value.
public struct DeviceParseResult: Codable, Equatable {
  /// `device:rules`, `device:apple_fm` or `device:local_model`.
  public let parser: String
  /// The lowest confidence of `operations`.
  public let confidence: Double
  public let operations: [DeviceOperation]

  public init(parser: String, confidence: Double, operations: [DeviceOperation]) {
    self.parser = parser
    self.confidence = confidence
    self.operations = operations
  }
}

/// One rung of the on-device part of the parse ladder
/// (docs/personal/ai-routing.md). `CaptureLadder` asks each tier in order and
/// uses the first result at or above the auto threshold, keeping the best one
/// below it as a fallback. Tier 1 (`ModelTier` with Apple Foundation Models)
/// goes after `RulesTier`.
public protocol CaptureDeviceTier {
  /// The `parser` value its operations are sent with.
  var parser: String { get }

  /// Parses `text` against the cached `context`; nil when it can't. Results
  /// below the auto threshold are fine: the ladder keeps the best as a
  /// fallback. `today` is the phone's `YYYY-MM-DD`.
  func parse(_ text: String, context: CaptureContext, today: String) async -> DeviceParseResult?
}

/// Tier 0: amount, currency and keyword rules plus the family's history.
public struct RulesTier: CaptureDeviceTier {
  public init() {}

  public var parser: String { Tier0Parser.parserName }

  public func parse(_ text: String, context: CaptureContext, today: String) async -> DeviceParseResult? {
    Tier0Parser.parse(text, context: context, today: today)
  }
}

/// A result worked out before the ladder runs (Siri AI filling the tool
/// intent's fields), asked first like any other tier.
public struct PrefilledTier: CaptureDeviceTier {
  public let result: DeviceParseResult

  public init(_ result: DeviceParseResult) {
    self.result = result
  }

  public var parser: String { result.parser }

  public func parse(_ text: String, context: CaptureContext, today: String) async -> DeviceParseResult? {
    result
  }
}
