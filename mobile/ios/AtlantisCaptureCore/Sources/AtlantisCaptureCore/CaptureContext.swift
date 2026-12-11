import Foundation

/// What the phone's own capture parser knows about the family, from
/// `GET /api/v1/captures/context` (docs/personal/capture-api.md). Decoding is
/// lenient: unknown fields are ignored and missing lists are empty.
public struct CaptureContext: Codable, Equatable {
  public struct Account: Codable, Equatable {
    public let id: String
    public let name: String
    public let currency: String
    public let type: String?
    /// The account everyday spending in its currency comes from.
    public let everyday: Bool

    public init(id: String, name: String, currency: String, type: String? = nil, everyday: Bool = false) {
      self.id = id
      self.name = name
      self.currency = currency
      self.type = type
      self.everyday = everyday
    }

    public init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      id = try c.decode(String.self, forKey: .id)
      name = (try? c.decode(String.self, forKey: .name)) ?? ""
      currency = (try? c.decode(String.self, forKey: .currency)) ?? ""
      type = try? c.decode(String.self, forKey: .type)
      everyday = (try? c.decode(Bool.self, forKey: .everyday)) ?? false
    }
  }

  public struct Category: Codable, Equatable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
      self.id = id
      self.name = name
    }
  }

  public struct Counterparty: Codable, Equatable {
    public let name: String
    public let aliases: [String]

    public init(name: String, aliases: [String] = []) {
      self.name = name
      self.aliases = aliases
    }

    public init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      name = try c.decode(String.self, forKey: .name)
      aliases = ((try? c.decode([String?].self, forKey: .aliases)) ?? []).compactMap { $0 }
    }
  }

  public struct History: Codable, Equatable {
    public let name: String
    public let categoryID: String?
    public let accountID: String?
    /// `expense` or `income`, from its latest entry.
    public let kind: String?
    public let amount: String?
    public let currency: String?
    public let count: Int

    public init(
      name: String, categoryID: String? = nil, accountID: String? = nil,
      kind: String? = nil, amount: String? = nil, currency: String? = nil, count: Int = 0
    ) {
      self.name = name
      self.categoryID = categoryID
      self.accountID = accountID
      self.kind = kind
      self.amount = amount
      self.currency = currency
      self.count = count
    }

    public init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      name = try c.decode(String.self, forKey: .name)
      categoryID = try? c.decode(String.self, forKey: .categoryID)
      accountID = try? c.decode(String.self, forKey: .accountID)
      kind = try? c.decode(String.self, forKey: .kind)
      amount = try? c.decode(String.self, forKey: .amount)
      currency = try? c.decode(String.self, forKey: .currency)
      count = (try? c.decode(Int.self, forKey: .count)) ?? 0
    }

    enum CodingKeys: String, CodingKey {
      case name, kind, amount, currency, count
      case categoryID = "category_id"
      case accountID = "account_id"
    }
  }

  public let version: String?
  /// `YYYY-MM-DD` in the family's timezone when the server built it.
  public let today: String?
  public let familyCurrency: String?
  public let accounts: [Account]
  public let categories: [Category]
  public let counterparties: [Counterparty]
  /// Recent entry names, most frequent first.
  public let history: [History]

  public init(
    version: String? = nil, today: String? = nil, familyCurrency: String? = nil,
    accounts: [Account] = [], categories: [Category] = [],
    counterparties: [Counterparty] = [], history: [History] = []
  ) {
    self.version = version
    self.today = today
    self.familyCurrency = familyCurrency
    self.accounts = accounts
    self.categories = categories
    self.counterparties = counterparties
    self.history = history
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    version = try? c.decode(String.self, forKey: .version)
    today = try? c.decode(String.self, forKey: .today)
    familyCurrency = try? c.decode(String.self, forKey: .familyCurrency)
    accounts = Self.lenientList(c, .accounts)
    categories = Self.lenientList(c, .categories)
    counterparties = Self.lenientList(c, .counterparties)
    history = Self.lenientList(c, .history)
  }

  enum CodingKeys: String, CodingKey {
    case version, today, accounts, categories, counterparties, history
    case familyCurrency = "family_currency"
  }

  /// The list's items that decode; a malformed one is skipped.
  private static func lenientList<T: Decodable>(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> [T] {
    guard let items = try? c.decode([Lenient<T>].self, forKey: key) else { return [] }
    return items.compactMap(\.value)
  }

  private struct Lenient<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
  }
}
