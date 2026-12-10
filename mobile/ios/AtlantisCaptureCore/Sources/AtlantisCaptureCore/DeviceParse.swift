import Foundation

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

  public init(
    kind: String, amount: String, currency: String, accountID: String,
    toAccountID: String? = nil, categoryID: String? = nil, name: String? = nil,
    date: String, confidence: Double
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
  }

  enum CodingKeys: String, CodingKey {
    case kind, amount, currency, name, date, confidence
    case accountID = "account_id"
    case toAccountID = "to_account_id"
    case categoryID = "category_id"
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
/// uses the first result at or above the auto threshold. Tier 1 (Apple
/// Foundation Models) conforms to this and goes after `RulesTier`.
public protocol CaptureDeviceTier {
  /// The `parser` value its operations are sent with.
  var parser: String { get }

  /// Parses `text` against the cached `context`; nil when it can't.
  /// `today` is the phone's `YYYY-MM-DD`.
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
