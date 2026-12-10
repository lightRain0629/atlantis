// Runs the capture cases through tier 1 (Apple Foundation Models) on this Mac
// and scores them like the tier-2 spike's scorer.
//
//   swift run -c release capture-fm-bench [Bench/context.json] [Bench/cases.json] [--ungated] [--ladder]
//
// --ungated  skips the language gate (to see how the model does on Russian and Turkmen)
// --ladder   runs tier 0 first, as the phone does, and scores what the ladder picks
//
// A case is "core" right when the first operation's kind, amount, currency and
// account(s) match; "full" when category, person, rate, date and the number of
// operations match too. A question case is right when tier 1 leaves it to the
// server (no result). "Sent" means confidence >= 0.85: the phone would send it
// without asking the server; a wrong sent result is the costly kind of miss.
import AtlantisCaptureCore
import Foundation

struct Case: Decodable {
  struct Expect: Decodable {
    let kind: String?
    let amount: Double?
    let currency: String?
    let account: String?
    let to_account: String?
    let category: String?
    let counterparty: String?
    let rate: Double?
    let date: String?
    let count: Int?
    let question: Bool?
    let or_question: Bool?
  }

  let lang: String
  let text: String
  let set: String?
  let expect: Expect
}

struct Ungated: CaptureLanguageModel {
  let base: CaptureLanguageModel
  var isAvailable: Bool { base.isAvailable }
  func supports(language: String) -> Bool { true }
  func draft(instructions: String, prompt: String, schema: ModelSchema) async throws -> ModelReply {
    try await base.draft(instructions: instructions, prompt: prompt, schema: schema)
  }
}

let cyrillic: [Character: String] = [
  "а": "a", "б": "b", "в": "v", "г": "g", "д": "d", "е": "e", "ё": "e", "ж": "zh", "з": "z", "и": "i", "й": "y",
  "к": "k", "л": "l", "м": "m", "н": "n", "о": "o", "п": "p", "р": "r", "с": "s", "т": "t", "у": "u", "ф": "f",
  "х": "h", "ц": "ts", "ч": "ch", "ш": "sh", "щ": "sch", "ы": "y", "э": "e", "ю": "yu", "я": "ya", "ъ": "", "ь": "",
]

func latin(_ name: String) -> String {
  name.lowercased().map { cyrillic[$0] ?? String($0) }.joined()
}

func judge(_ expect: Case.Expect, _ result: DeviceParseResult?, context: CaptureContext, yesterday: String) -> (core: Bool, full: Bool, why: String) {
  let accounts = Dictionary(context.accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
  let categories = Dictionary(context.categories.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
  if expect.question == true {
    let ok = result == nil
    return (ok, ok, ok ? "left to the server" : "answered a question case")
  }
  guard let result, let op = result.operations.first else {
    let ok = expect.or_question == true
    return (ok, ok, ok ? "left to the server (accepted)" : "no result")
  }
  var misses: [String] = []
  if op.kind != expect.kind { misses.append("kind=\(op.kind)") }
  if Double(op.amount) != expect.amount { misses.append("amount=\(op.amount)") }
  if op.currency != expect.currency { misses.append("currency=\(op.currency)") }
  if accounts[op.accountID] != expect.account { misses.append("account=\(accounts[op.accountID] ?? op.accountID)") }
  if let to = expect.to_account, accounts[op.toAccountID ?? ""] != to {
    misses.append("to_account=\(op.toAccountID.flatMap { accounts[$0] } ?? "nil")")
  }
  let core = misses.isEmpty
  if let category = expect.category, categories[op.categoryID ?? ""] != category {
    misses.append("category=\(op.categoryID.flatMap { categories[$0] } ?? "nil")")
  }
  if let person = expect.counterparty, latin(op.counterparty?.name ?? "") != latin(person) {
    misses.append("person=\(op.counterparty?.name ?? "nil")")
  }
  if let rate = expect.rate, Double(op.rate ?? "") != rate { misses.append("rate=\(op.rate ?? "nil")") }
  if expect.date != nil && op.date != yesterday { misses.append("date=\(op.date)") }
  let count = expect.count ?? 1
  if result.operations.count != count { misses.append("\(result.operations.count) ops (want \(count))") }
  return (core, misses.isEmpty, misses.isEmpty ? "ok" : misses.joined(separator: ", "))
}

func emit(_ object: [String: Any]) {
  let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
  FileHandle.standardError.write(data + Data("\n".utf8))
}

@available(macOS 26.0, *)
func run() async throws {
  let args = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("--") }
  let flags = Set(CommandLine.arguments.filter { $0.hasPrefix("--") })
  let contextPath = args.first ?? "Bench/context.json"
  let casesPath = args.dropFirst().first ?? "Bench/cases.json"
  let context = try JSONDecoder().decode(CaptureContext.self, from: Data(contentsOf: URL(fileURLWithPath: contextPath)))
  let cases = try JSONDecoder().decode([Case].self, from: Data(contentsOf: URL(fileURLWithPath: casesPath)))
  let today = context.today ?? captureDay()
  let yesterday = ModelDraftResolverBench.dayBefore(today)

  let apple = AppleFoundationLanguageModel()
  guard apple.isAvailable else {
    print("Apple Foundation Models unavailable on this Mac: \(apple.unavailableReason ?? "unknown")")
    exit(1)
  }
  if flags.contains("--raw") {
    // The model's own reply for each case, before the resolver.
    for item in cases {
      do {
        let reply = try await apple.draft(
          instructions: ModelPrompt.instructions(context: context),
          prompt: ModelPrompt.prompt(text: item.text, context: context),
          schema: ModelSchema(context: context)
        )
        print("\(item.text)\n  \(reply.operations)")
      } catch {
        print("\(item.text)\n  error: \(error)")
      }
    }
    return
  }
  let model: CaptureLanguageModel = flags.contains("--ungated") ? Ungated(base: apple) : apple
  let tier = ModelTier(model: model, timeout: 60)
  let ladder = CaptureLadder(tiers: [RulesTier(), tier])
  print("mode: \(flags.contains("--ungated") ? "ungated" : "gated by language")\(flags.contains("--ladder") ? ", tier 0 first" : ", tier 1 only")")

  var stats: [String: (n: Int, core: Int, full: Int, skipped: Int)] = [:]
  var latencies: [Double] = []
  var sent = 0, sentWrong = 0, debtRight = 0, debtWrong = 0, debtLeft = 0, debtSkipped = 0
  for item in cases {
    let started = Date()
    let language = CaptureLanguage.detect(item.text) ?? "?"
    let accepted = tier.accepts(item.text)
    let result: DeviceParseResult?
    if flags.contains("--ladder") {
      let outcome = await ladder.run(for: item.text, context: context, today: today)
      result = outcome.usable ?? outcome.fallback
    } else {
      result = await tier.parse(item.text, context: context, today: today)
    }
    let ms = Date().timeIntervalSince(started) * 1000
    if accepted { latencies.append(ms) }

    let verdict = judge(item.expect, result, context: context, yesterday: yesterday)
    let skipped = !accepted && !flags.contains("--ladder")
    let key = "\(item.set ?? "base")/\(item.lang)"
    var row = stats[key] ?? (0, 0, 0, 0)
    row.n += 1
    if skipped { row.skipped += 1 } else {
      row.core += verdict.core ? 1 : 0
      row.full += verdict.full ? 1 : 0
    }
    stats[key] = row

    if let result, result.confidence >= CaptureLadder.autoThreshold {
      sent += 1
      if !verdict.core { sentWrong += 1 }
    }
    if let kind = item.expect.kind, ["borrow", "lend", "repay_debt", "collect_debt"].contains(kind) {
      if skipped {
        debtSkipped += 1
      } else if let produced = result?.operations.first?.kind {
        if produced == kind { debtRight += 1 } else { debtWrong += 1 }
      } else {
        debtLeft += 1
      }
    }

    let mark = skipped ? "-" : (verdict.full ? "✓" : (verdict.core ? "~" : "✗"))
    let confidence = result.map { String(format: "%.2f", $0.confidence) } ?? "  - "
    let note = skipped ? "skipped (\(language) not supported)" : verdict.why
    print("\(mark) [\(item.lang)] \(item.text.padding(toLength: 52, withPad: " ", startingAt: 0)) \(String(format: "%6.0f", ms)) ms  conf \(confidence)  \(result?.parser ?? "")  \(note)")
    emit([
      "event": "case", "lang": item.lang, "text": item.text, "language": language, "accepted": accepted,
      "ms": ms, "parser": result?.parser ?? NSNull(), "confidence": result?.confidence ?? NSNull(),
      "operations": result?.operations.map(\.jsonObject) ?? [],
    ])
  }

  print("")
  for (key, row) in stats.sorted(by: { $0.key < $1.key }) {
    let ran = row.n - row.skipped
    print("\(key): core \(row.core)/\(ran) full \(row.full)/\(ran)\(row.skipped > 0 ? "  (\(row.skipped) skipped)" : "")")
  }
  let total = stats.values.reduce((0, 0, 0, 0)) { ($0.0 + $1.n, $0.1 + $1.core, $0.2 + $1.full, $0.3 + $1.skipped) }
  let ran = total.0 - total.3
  print("all: core \(total.1)/\(ran) full \(total.2)/\(ran), skipped \(total.3)")
  print("debt cases: kind right \(debtRight), wrong \(debtWrong), left to the server \(debtLeft)\(debtSkipped > 0 ? ", skipped \(debtSkipped)" : "") (all capped at 0.8)")
  print("sent (>= 0.85): \(sent), of them core-wrong: \(sentWrong)")
  if !latencies.isEmpty {
    let sorted = latencies.sorted()
    let median = sorted[sorted.count / 2]
    print(String(format: "latency (model runs): first %.0f ms, median %.0f ms, max %.0f ms", latencies[0], median, sorted.last!))
  }
}

enum ModelDraftResolverBench {
  static func dayBefore(_ day: String) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "UTC")
    formatter.dateFormat = "yyyy-MM-dd"
    guard let date = formatter.date(from: day) else { return day }
    return formatter.string(from: date.addingTimeInterval(-86_400))
  }
}

if #available(macOS 26.0, *) {
  try await run()
} else {
  print("needs macOS 26 or later")
  exit(1)
}
