import Foundation

/// Builds the model input from the server's capture rules and the parse context.
///
/// Accounts and categories are given by name: names are a few tokens each, mean
/// something to a small model, and the grammar can restrict output to them. The
/// model's names are mapped back to ids before anything is sent to the server.
enum CapturePrompt {
  static let sentinel = "\u{1F}SENTENCE\u{1F}"

  static func systemPrompt(context: ParseContext) -> String {
    var text = baseInstructions
    for account in context.accounts where account.everyday == true {
      text = text.replacingOccurrences(of: "<everyday \(account.currency.uppercased()) account>", with: account.name)
    }
    return text
  }

  /// The user turn up to the sentence, which never changes for one context.
  static func userMessage(context: ParseContext, text: String) -> String {
    var message = "TODAY: \(context.today)\n"
    if let yesterday = shiftedDate(context.today, days: -1) { message += "YESTERDAY: \(yesterday)\n" }
    if let currency = context.family_currency { message += "FAMILY CURRENCY: \(currency)\n" }
    message += "\nACCOUNTS:\n"
    message += lines(context.accounts.map { account in
      var row: [String: Any] = ["name": account.name, "currency": account.currency]
      if let type = account.type { row["type"] = type }
      if account.everyday == true { row["everyday"] = true }
      return row
    })
    message += "\n\nCATEGORIES: " + context.categories.map(\.name).joined(separator: ", ")
    if let people = context.counterparties, !people.isEmpty {
      message += "\n\nKNOWN PEOPLE: " + people.map { person in
        let aliases = (person.aliases ?? []).filter { !$0.isEmpty }
        return aliases.isEmpty ? person.name : "\(person.name) (\(aliases.joined(separator: ", ")))"
      }.joined(separator: ", ")
    }
    if let rates = context.rates, !rates.isEmpty {
      message += "\n\nLATEST MANUAL RATES:\n" + rates.map { "- 1 \($0.from) = \($0.rate) \($0.to)" }.joined(separator: "\n")
    }
    let history = pastEntries(context: context)
    if !history.isEmpty { message += "\n\nPAST ENTRIES (word → category · account):\n" + history }
    message += "\n\nWHAT THE PERSON SAID:\n\(text)"
    return message
  }

  private static func pastEntries(context: ParseContext, limit: Int = 30) -> String {
    let categories = Dictionary(context.categories.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
    let accounts = Dictionary(context.accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
    return (context.history ?? []).prefix(limit).compactMap { item in
      guard let category = item.category_id.flatMap({ categories[$0] }) else { return nil }
      let account = item.account_id.flatMap { accounts[$0] } ?? "?"
      return "- \(item.name) → \(category) · \(account)"
    }.joined(separator: "\n")
  }

  static func shiftedDate(_ isoDate: String, days: Int) -> String? {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "UTC")
    formatter.dateFormat = "yyyy-MM-dd"
    guard let date = formatter.date(from: isoDate) else { return nil }
    return formatter.string(from: date.addingTimeInterval(TimeInterval(days * 86_400)))
  }

  private static func lines(_ rows: [[String: Any]]) -> String {
    let encoded = rows.compactMap { row -> String? in
      guard let data = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
      return "- " + String(decoding: data, as: UTF8.self)
    }
    return encoded.isEmpty ? "- (none)" : encoded.joined(separator: "\n")
  }

  static let baseInstructions: String = {
    guard let url = Bundle.module.url(forResource: "capture_system_prompt", withExtension: "txt"),
          let text = try? String(contentsOf: url, encoding: .utf8)
    else { fatalError("capture_system_prompt.txt is missing from the bundle") }
    return text
  }()
}
