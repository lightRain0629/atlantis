import Foundation

/// A GBNF grammar that only admits the capture JSON shape, with accounts and
/// categories limited to the family's own names. Every kind gets only the
/// fields the server accepts for it (see the kind table in capture-api.md), so
/// the output always decodes and never trips the server's "not supported" checks.
enum CaptureGrammar {
  static let commonCurrencies = ["TMT", "USD", "USDT", "EUR", "RUB", "TRY", "CNY", "AED", "GBP"]

  static func build(context: ParseContext) -> String {
    let accounts = alternatives(context.accounts.map(\.name))
    let categories = alternatives(context.categories.map(\.name))
    var currencies = context.accounts.map { $0.currency.uppercased() }
    for code in commonCurrencies where !currencies.contains(code) { currencies.append(code) }

    return #"""
    root ::= "{" sp "\"operations\":" sp "[" sp ops? sp "]," sp "\"questions\":" sp "[" sp qs? sp "]" sp "}"
    ops ::= op ("," sp op){0,4}
    qs ::= q ("," sp q)?
    op ::= "{" sp (flow | move | debt) date? "," sp "\"name\":" sp str "," sp "\"confidence\":" sp conf sp "}"
    flow ::= "\"kind\":" sp ("\"expense\"" | "\"income\"") "," sp money "," sp "\"category\":" sp (category | "null") rate?
    move ::= "\"kind\":" sp ("\"transfer\"" | "\"exchange\"") "," sp money "," sp "\"to_account\":" sp account rate? toamount?
    debt ::= "\"kind\":" sp ("\"borrow\"" | "\"lend\"" | "\"repay_debt\"" | "\"collect_debt\"") "," sp money "," sp "\"counterparty\":" sp str rate?
    money ::= "\"amount\":" sp num "," sp "\"currency\":" sp currency "," sp "\"account\":" sp account
    rate ::= "," sp "\"rate\":" sp num
    toamount ::= "," sp "\"to_amount\":" sp num
    date ::= "," sp "\"date\":" sp "\"" [0-9]{4} "-" [0-9]{2} "-" [0-9]{2} "\""
    q ::= "{" sp "\"text\":" sp longstr "," sp "\"options\":" sp "[" (str ("," sp str){0,3})? "]" sp "}"
    account ::= \#(accounts)
    category ::= \#(categories)
    currency ::= \#(alternatives(currencies))
    num ::= [1-9] [0-9]{0,11} ("." [0-9]{1,4})? | "0." [0-9]{1,6}
    conf ::= "0." [0-9]{1,2} | "1" | "1.0"
    str ::= "\"" [^"\\\n]{1,60} "\""
    longstr ::= "\"" [^"\\\n]{1,200} "\""
    sp ::= " "?
    """#
  }

  /// A GBNF alternation of JSON string literals.
  private static func alternatives(_ values: [String]) -> String {
    let unique = values.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    guard !unique.isEmpty else { return "\"\\\"?\\\"\"" }
    return unique.map { gbnfLiteral(jsonString($0)) }.joined(separator: " | ")
  }

  private static func jsonString(_ value: String) -> String {
    let data = try! JSONSerialization.data(withJSONObject: [value], options: [.withoutEscapingSlashes])
    let array = String(decoding: data, as: UTF8.self)
    return String(array.dropFirst().dropLast())
  }

  private static func gbnfLiteral(_ text: String) -> String {
    var out = "\""
    for scalar in text.unicodeScalars {
      switch scalar {
      case "\"": out += "\\\""
      case "\\": out += "\\\\"
      case "\n": out += "\\n"
      default: out.unicodeScalars.append(scalar)
      }
    }
    return out + "\""
  }
}
