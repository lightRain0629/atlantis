import Foundation

/// The values an on-device model may write, taken from the cached parse
/// context. Guided generation limits each field to these, so the model can
/// only name the family's own accounts, categories and people.
public struct ModelSchema: Equatable {
  /// Operation kinds the model may choose, plus `unclear`.
  public static let kinds = [
    "expense", "income", "transfer", "exchange", "borrow", "lend", "repay_debt", "collect_debt", "unclear",
  ]
  /// The `contact` value for someone not in the context; the name then goes in `new_contact`.
  public static let newPerson = "(someone else)"
  public static let maxOperations = 4

  public let accounts: [String]
  public let categories: [String]
  /// Known people, then `newPerson`.
  public let people: [String]
  /// Currencies the family's accounts hold.
  public let currencies: [String]

  public init(context: CaptureContext) {
    accounts = Self.unique(context.accounts.map(\.name))
    categories = Self.unique(context.categories.map(\.name))
    people = Self.unique(context.counterparties.map(\.name)) + [Self.newPerson]
    currencies = Self.unique(context.accounts.map { $0.currency.uppercased() })
  }

  private static func unique(_ values: [String]) -> [String] {
    var seen = Set<String>()
    return values.filter { !$0.isEmpty && seen.insert($0).inserted }
  }
}

/// The prompt for tier 1: the server parser's rules, cut down for a small
/// model, with the family's names. Dates aren't asked for; the resolver takes
/// them from the words ("yesterday"), which small models often miss.
public enum ModelPrompt {
  public static func instructions(context: CaptureContext) -> String {
    var text = baseInstructions
    for account in context.accounts where account.everyday {
      text = text.replacingOccurrences(of: "<everyday \(account.currency.uppercased()) account>", with: account.name)
    }
    return text
  }

  public static func prompt(text: String, context: CaptureContext) -> String {
    var lines: [String] = []
    if let currency = context.familyCurrency { lines.append("FAMILY CURRENCY: \(currency)") }
    lines.append("")
    lines.append("ACCOUNTS:")
    for account in context.accounts {
      var row = "- \(account.name) (\(account.currency)"
      if let type = account.type { row += ", \(type)" }
      if account.everyday { row += ", everyday" }
      lines.append(row + ")")
    }
    if !context.categories.isEmpty {
      lines.append("")
      lines.append("CATEGORIES: " + context.categories.map(\.name).joined(separator: ", "))
    }
    if !context.counterparties.isEmpty {
      lines.append("")
      lines.append("CONTACTS: " + context.counterparties.map { person in
        person.aliases.isEmpty ? person.name : "\(person.name) (\(person.aliases.joined(separator: ", ")))"
      }.joined(separator: ", "))
    }
    let history = pastEntries(context: context)
    if !history.isEmpty {
      lines.append("")
      lines.append("PAST ENTRIES (word → category · account):")
      lines.append(contentsOf: history)
    }
    lines.append("")
    lines.append("NOTE:")
    lines.append(text)
    return lines.joined(separator: "\n")
  }

  private static func pastEntries(context: CaptureContext, limit: Int = 25) -> [String] {
    let categories = Dictionary(context.categories.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
    let accounts = Dictionary(context.accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
    return context.history.prefix(limit).compactMap { item in
      guard let category = item.categoryID.flatMap({ categories[$0] }) else { return nil }
      let account = item.accountID.flatMap { accounts[$0] } ?? "?"
      return "- \(item.name) → \(category) · \(account)"
    }
  }

  static let baseInstructions = """
  You convert a short note into bookkeeping records for a household ledger. \
  Notes may be in English, Russian or Turkmen, or a mix.

  Record kinds:
  - expense: money paid from one of the ledger's accounts (shopping, food, transport, subscriptions, gifts)
  - income: money received into one of the accounts (salary, a sale, a refund)
  - transfer: between two of the accounts, same currency
  - exchange: between two of the accounts, different currencies (with rate or to_amount)
  - borrow: a contact lent money to the household
  - lend: the household lent money to a contact
  - repay_debt: the household paid a contact back
  - collect_debt: a contact paid the household back
  - unclear: the note doesn't say which of these it is

  Rules:
  - amount is the number in the note, positive; the kind gives the direction.
  - currency: manat / манат / TMT = TMT; dollar / доллар / бакс / $ = USD; usdt / tether = USDT; \
  euro / евро / € = EUR. After an amount, "minutes" or "money" is a dictation slip for manat. \
  With no currency in the note, use the account's currency.
  - account and to_account come from ACCOUNTS. With no account in the note, use the everyday account \
  for the currency. Use a savings account only when the note names it.
  - category comes from CATEGORIES when one fits; PAST ENTRIES show where similar words went before. \
  Only for expense and income.
  - contact is only for borrow, lend, repay_debt and collect_debt: one of CONTACTS, \
  or "(someone else)" with the name from the note in new_contact. \
  Use those kinds only when the note says lending, borrowing or paying back; \
  money sent to a contact with no such word is unclear.
  - rate only when the note gives one: units of the destination currency per unit of the record's currency.
  - name is a short English label ("Groceries", "Salary", "Loan from Batyr").
  - A note can hold several records; list each with its own amount.
  - If the kind, the contact, the account or the amount is unclear, return one record with kind unclear.

  Examples:
  - "coffee 25 manat" → expense, 25, TMT, account <everyday TMT account>, category Coffee, name Coffee
  - "borrowed 120 tmt from Batyr" → borrow, 120, TMT, account <everyday TMT account>, contact Batyr
  - "exchanged 100 usd to manat at 19.8" → exchange, 100, USD, account <everyday USD account>, \
  to_account <everyday TMT account>, rate 19.8
  - "sent 100 usdt to A" (A is not an account) → unclear
  """
}
