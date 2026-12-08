import Foundation

/// Turns the model's name-based JSON into the server's Operation shape
/// (`account_id`, `to_account_id`, `category_id`, `counterparty: {name}`).
/// The server still runs every operation through `Capture::OperationSanitizer`.
enum CaptureOutput {
  static func resolve(raw: String, context: ParseContext, text: String = "") throws -> (Data, [CaptureModel.Question]) {
    guard let data = raw.data(using: .utf8),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { throw CaptureModel.Failure.output(raw) }

    let accounts = Dictionary(context.accounts.map { ($0.name, $0.id) }, uniquingKeysWith: { a, _ in a })
    let categories = Dictionary(context.categories.map { ($0.name, $0.id) }, uniquingKeysWith: { a, _ in a })
    let relativeDate = relativeDate(in: text, today: context.today)

    let operations: [[String: Any]] = (object["operations"] as? [[String: Any]] ?? []).compactMap { op in
      guard let kind = op["kind"] as? String,
            let account = (op["account"] as? String).flatMap({ accounts[$0] })
      else { return nil }
      var out: [String: Any] = [
        "kind": kind,
        "amount": op["amount"] ?? 0,
        "currency": op["currency"] ?? "",
        "account_id": account,
        "date": op["date"] as? String ?? context.today
      ]
      // Small models often keep TODAY despite "yesterday"; the words decide.
      if let relativeDate, out["date"] as? String == context.today { out["date"] = relativeDate }
      if let name = op["name"] as? String { out["name"] = name }
      if let confidence = op["confidence"] { out["confidence"] = confidence }
      if let rate = op["rate"] { out["rate"] = rate }
      if let toAmount = op["to_amount"] { out["to_amount"] = toAmount }
      if let to = (op["to_account"] as? String).flatMap({ accounts[$0] }) { out["to_account_id"] = to }
      if let category = op["category"] as? String { out["category_id"] = categories[category] ?? NSNull() }
      if let person = op["counterparty"] as? String {
        out["counterparty"] = ["name": knownPerson(person, in: context) ?? person]
      }
      return out
    }

    let questions: [CaptureModel.Question] = (object["questions"] as? [[String: Any]] ?? []).compactMap { q in
      guard let text = q["text"] as? String else { return nil }
      return CaptureModel.Question(text: text, options: q["options"] as? [String] ?? [])
    }

    let encoded = try JSONSerialization.data(withJSONObject: operations, options: [.sortedKeys])
    return (encoded, questions)
  }

  /// "yesterday" / "вчера" / "düýn" (and the day before) as a date.
  static func relativeDate(in text: String, today: String) -> String? {
    let words = Set(text.lowercased().split { !$0.isLetter }.map(String.init))
    if !words.isDisjoint(with: ["позавчера", "öňňin"]) || text.lowercased().contains("day before yesterday") {
      return CapturePrompt.shiftedDate(today, days: -2)
    }
    if !words.isDisjoint(with: ["yesterday", "вчера", "düýn", "duyn"]) { return CapturePrompt.shiftedDate(today, days: -1) }
    return nil
  }

  /// A known person's name when the model kept a case ending
  /// ("Batyrdan", "Батыру" → "Batyr"); nil when no known person fits.
  static func knownPerson(_ said: String, in context: ParseContext) -> String? {
    let said = said.lowercased()
    for person in context.counterparties ?? [] {
      for name in [person.name] + (person.aliases ?? []) {
        let base = name.lowercased()
        guard base.count >= 3 else { continue }
        if said == base || (said.hasPrefix(base) && said.count - base.count <= 3) { return person.name }
      }
    }
    return nil
  }
}
