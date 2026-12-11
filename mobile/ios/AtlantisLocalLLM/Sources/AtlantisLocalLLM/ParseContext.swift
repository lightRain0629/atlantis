import Foundation

/// The body of `GET /api/v1/captures/context` (see docs/personal/capture-api.md).
public struct ParseContext: Codable, Sendable {
  public struct Account: Codable, Sendable {
    public let id: String
    public let name: String
    public let type: String?
    public let currency: String
    public let everyday: Bool?
  }

  public struct Category: Codable, Sendable {
    public let id: String
    public let name: String
  }

  public struct Counterparty: Codable, Sendable {
    public let name: String
    public let aliases: [String]?
  }

  public struct Rate: Codable, Sendable {
    public let from: String
    public let to: String
    public let rate: String
    public let since: String?
  }

  public struct HistoryItem: Codable, Sendable {
    public let name: String
    public let category_id: String?
    public let account_id: String?
    public let count: Int?
  }

  public let version: String?
  public let today: String
  public let timezone: String?
  public let family_currency: String?
  public let accounts: [Account]
  public let categories: [Category]
  public let counterparties: [Counterparty]?
  public let rates: [Rate]?
  public let history: [HistoryItem]?

  public static func decode(_ data: Data) throws -> ParseContext {
    try JSONDecoder().decode(ParseContext.self, from: data)
  }

  func everydayAccount(for currency: String) -> Account? {
    accounts.first { $0.currency.caseInsensitiveCompare(currency) == .orderedSame && $0.everyday == true }
  }
}
