import AppIntents

/// The family's accounts, categories and people as App Intents entities, so
/// Siri AI can fill the tool intent's fields with them. All three read the
/// cached parse context in the app group (`CaptureEnvironment.store`); they're
/// empty until the app has fetched it once.
@available(iOS 16.0, *)
enum CaptureEntityContext {
  static var current: CaptureContext? { CaptureEnvironment.store.cachedContext()?.context }

  static func matches(_ name: String, _ query: String) -> Bool {
    name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
  }
}

@available(iOS 16.0, *)
struct CaptureAccountEntity: AppEntity {
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Account"
  static let defaultQuery = CaptureAccountQuery()

  let id: String
  let name: String
  let currency: String

  var displayRepresentation: DisplayRepresentation {
    DisplayRepresentation(title: "\(name)", subtitle: "\(currency)")
  }

  init(_ account: CaptureContext.Account) {
    id = account.id
    name = account.name
    currency = account.currency
  }
}

@available(iOS 16.0, *)
struct CaptureAccountQuery: EntityStringQuery {
  private var all: [CaptureAccountEntity] { (CaptureEntityContext.current?.accounts ?? []).map(CaptureAccountEntity.init) }

  func entities(for identifiers: [String]) async throws -> [CaptureAccountEntity] {
    all.filter { identifiers.contains($0.id) }
  }

  func entities(matching string: String) async throws -> [CaptureAccountEntity] {
    all.filter { CaptureEntityContext.matches($0.name, string) || $0.currency.caseInsensitiveCompare(string) == .orderedSame }
  }

  func suggestedEntities() async throws -> [CaptureAccountEntity] { all }
}

@available(iOS 16.0, *)
struct CaptureCategoryEntity: AppEntity {
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Category"
  static let defaultQuery = CaptureCategoryQuery()

  let id: String
  let name: String

  var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

  init(_ category: CaptureContext.Category) {
    id = category.id
    name = category.name
  }
}

@available(iOS 16.0, *)
struct CaptureCategoryQuery: EntityStringQuery {
  private var all: [CaptureCategoryEntity] { (CaptureEntityContext.current?.categories ?? []).map(CaptureCategoryEntity.init) }

  func entities(for identifiers: [String]) async throws -> [CaptureCategoryEntity] {
    all.filter { identifiers.contains($0.id) }
  }

  func entities(matching string: String) async throws -> [CaptureCategoryEntity] {
    all.filter { CaptureEntityContext.matches($0.name, string) }
  }

  func suggestedEntities() async throws -> [CaptureCategoryEntity] { all }
}

/// A person the family records debts with. The parse context has no ids
/// for people, so the name is the id; the server matches it on confirm.
@available(iOS 16.0, *)
struct CapturePersonEntity: AppEntity {
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Person"
  static let defaultQuery = CapturePersonQuery()

  let id: String
  let aliases: [String]

  var displayRepresentation: DisplayRepresentation {
    aliases.isEmpty
      ? DisplayRepresentation(title: "\(id)")
      : DisplayRepresentation(title: "\(id)", subtitle: "\(aliases.joined(separator: ", "))")
  }

  init(_ person: CaptureContext.Counterparty) {
    id = person.name
    aliases = person.aliases
  }
}

@available(iOS 16.0, *)
struct CapturePersonQuery: EntityStringQuery {
  private var all: [CapturePersonEntity] { (CaptureEntityContext.current?.counterparties ?? []).map(CapturePersonEntity.init) }

  func entities(for identifiers: [String]) async throws -> [CapturePersonEntity] {
    all.filter { identifiers.contains($0.id) }
  }

  func entities(matching string: String) async throws -> [CapturePersonEntity] {
    all.filter { person in ([person.id] + person.aliases).contains { CaptureEntityContext.matches($0, string) } }
  }

  func suggestedEntities() async throws -> [CapturePersonEntity] { all }
}

/// What kind of record Siri AI says it is.
@available(iOS 16.0, *)
enum CaptureKindOption: String, AppEnum {
  case expense
  case income
  case borrow
  case lend
  case repayDebt = "repay_debt"
  case collectDebt = "collect_debt"

  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Kind"
  static let caseDisplayRepresentations: [CaptureKindOption: DisplayRepresentation] = [
    .expense: DisplayRepresentation(title: "Spent", subtitle: "Money paid out"),
    .income: DisplayRepresentation(title: "Received", subtitle: "Money that came in"),
    .borrow: DisplayRepresentation(title: "Borrowed", subtitle: "Someone lent me money"),
    .lend: DisplayRepresentation(title: "Lent", subtitle: "I lent someone money"),
    .repayDebt: DisplayRepresentation(title: "Paid back", subtitle: "I paid back what I owed"),
    .collectDebt: DisplayRepresentation(title: "Got paid back", subtitle: "Someone paid me back"),
  ]
}
