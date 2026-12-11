import Foundation

/// Tier 0 of the capture parse ladder: plain rules plus the family's history,
/// no model. It handles one expense, one income, one transfer between two of
/// the person's own accounts named in the sentence, or one debt with a known
/// person and a clear direction, and returns nil for anything else
/// (exchanges, new people, two amounts…), leaving it to the server.
///
/// A copy of the Dart parser (`mobile/lib/services/capture/capture_tier0_parser.dart`),
/// step for step; both run the shared vectors in
/// `mobile/test/fixtures/capture_tier0_cases.json`. See the Dart file for the
/// steps.
public enum Tier0Parser {
  public static let parserName = "device:rules"
  public static let maxConfidence = 0.9
  static let guessedConfidence = 0.8
  static let uncategorizedConfidence = 0.7

  private static let tokenPattern = try! NSRegularExpression(pattern: "[0-9]+(?:[.,][0-9]+)*|[\\p{L}\\p{M}]+|[$€₽₺]")
  private static let parenthetical = try! NSRegularExpression(pattern: "\\s*\\(.*\\)\\s*$")
  private static let cashName = try! NSRegularExpression(pattern: "cash|наличн|nagt")

  static let currencyWords: [String: String] = {
    var words: [String: String] = [:]
    for (code, list) in Tier0Lexicon.currencies {
      for word in list { words[word] = code }
    }
    return words
  }()
  static let income = Set(Tier0Lexicon.incomeWords)
  static let expense = Set(Tier0Lexicon.expenseWords)
  private static let transfer = Set(Tier0Lexicon.transferWords)
  private static let block = Set(Tier0Lexicon.blockWords)
  private static let from = Set(Tier0Lexicon.fromWords)
  private static let to = Set(Tier0Lexicon.toWords)
  private static let yesterday = Set(Tier0Lexicon.yesterdayWords)
  private static let multipliers = Set(Tier0Lexicon.multipliers)
  private static let debtNouns = Set(Tier0Lexicon.debtNouns)
  private static let meWords = Set(Tier0Lexicon.meWords)
  private static let selfWords = Set(Tier0Lexicon.selfWords)
  /// The same debt seen from the other person's side.
  static let reversedDebt = ["borrow": "lend", "lend": "borrow", "repay_debt": "collect_debt", "collect_debt": "repay_debt"]
  private static let notNames = income.union(expense).union(from).union(to).union(yesterday)
    .union(multipliers).union(Tier0Lexicon.fillerWords)

  public static func parse(_ text: String, context: CaptureContext, today: String) -> DeviceParseResult? {
    var tokens = tokenize(text)
    if tokens.isEmpty { return nil }

    let cues = debtCues(tokens)
    if !cues.isEmpty { return debtResult(tokens, cues: cues, context: context, today: today) }
    if tokens.contains(where: { block.contains($0.text) }) { return nil }
    for person in context.counterparties {
      for name in [person.name] + person.aliases {
        let key = keyTokens(name)
        if !key.isEmpty && find(tokens, key, ignoreConsumed: true) >= 0 { return nil }
      }
    }

    let mentions = accountMentions(&tokens, context.accounts)
    if mentions.count > 2 { return nil }

    guard let read = readAmount(&tokens, context: context) else { return nil }
    let amount = read.amount
    let currency = read.currency

    let free = tokens.filter { !$0.consumed }.map(\.text)
    let saysIncome = free.contains(where: income.contains)
    let saysExpense = free.contains(where: expense.contains)
    if saysIncome && saysExpense { return nil }
    let statedKind: String? = saysIncome ? "income" : (saysExpense ? "expense" : nil)
    let date = tokens.contains(where: { yesterday.contains($0.text) }) ? dayBefore(today) : today

    if mentions.count == 2 {
      return transferResult(
        tokens: tokens, mentions: mentions, context: context, statedKind: statedKind,
        currency: currency, amount: amount, date: date
      )
    }
    if free.contains(where: transfer.contains) { return nil }

    // Category: a history name first, then category names and keyword groups.
    let history = historyMatch(tokens, context.history)
    if let history {
      consume(&tokens, history.start, history.length)
      if historyMatch(tokens, context.history) != nil { return nil }
    }
    var categoryIDs: [String] = []
    func addCategory(_ id: String) { if !categoryIDs.contains(id) { categoryIDs.append(id) } }
    if let id = history?.entry.categoryID { addCategory(id) }
    var spans: [(Int, Int)] = []
    for category in context.categories {
      let key = keyTokens(category.name)
      if key.isEmpty { continue }
      let start = find(tokens, key)
      if start < 0 { continue }
      addCategory(category.id)
      spans.append((start, key.count))
    }
    var groupKinds: [String] = []
    for group in Tier0Lexicon.groups {
      let hits = tokens.indices.filter { !tokens[$0].consumed && group.words.contains(tokens[$0].text) }
      if hits.isEmpty { continue }
      if !groupKinds.contains(group.kind) { groupKinds.append(group.kind) }
      if let category = categoryForGroup(group, context.categories) { addCategory(category.id) }
      for i in hits { spans.append((i, 1)) }
    }
    for (start, length) in spans { consume(&tokens, start, length) }
    if categoryIDs.count > 1 || groupKinds.count > 1 { return nil }
    let categoryID = categoryIDs.first
    let categoryHistory = categoryID.flatMap { id in context.history.first { $0.categoryID == id } }

    let hintedKind = history?.entry.kind ?? (groupKinds.first ?? categoryHistory?.kind)
    if let statedKind, let hintedKind, statedKind != hintedKind { return nil }
    let kind = statedKind ?? hintedKind ?? "expense"
    if kind != "expense" && kind != "income" { return nil }
    let kindGuessed = statedKind == nil && hintedKind == nil

    let account: CaptureContext.Account
    let opCurrency: String
    let currencyKnown: Bool
    if mentions.count == 1 {
      guard let named = resolve(mentions[0], currency) else { return nil }
      account = named
      opCurrency = currency ?? named.currency
      currencyKnown = true
    } else {
      let hintedID = history?.entry.accountID ?? categoryHistory?.accountID
      let hinted = hintedID.flatMap { id in context.accounts.first { $0.id == id } }
      guard let resolvedCurrency = currency ?? hinted?.currency ?? context.familyCurrency else { return nil }
      let picked = hinted.flatMap { $0.currency == resolvedCurrency ? $0 : nil }
        ?? everyday(context.accounts, resolvedCurrency)
      guard let picked else { return nil }
      account = picked
      opCurrency = resolvedCurrency
      currencyKnown = currency != nil
    }

    var confidence = maxConfidence
    if !currencyKnown || kindGuessed { confidence = guessedConfidence }
    if categoryID == nil { confidence = uncategorizedConfidence }

    let categoryName = categoryID.flatMap { id in context.categories.first { $0.id == id }?.name }
    let name = history?.entry.name ?? categoryName ?? leftoverName(tokens)

    return result(DeviceOperation(
      kind: kind, amount: amount, currency: opCurrency, accountID: account.id,
      categoryID: categoryID, name: name, date: date, confidence: confidence
    ))
  }

  private static func transferResult(
    tokens: [Token], mentions: [Mention], context: CaptureContext, statedKind: String?,
    currency: String?, amount: String, date: String
  ) -> DeviceParseResult? {
    if statedKind != nil { return nil }
    if historyMatch(tokens, context.history) != nil { return nil }
    if context.categories.contains(where: { category in
      let key = keyTokens(category.name)
      return !key.isEmpty && find(tokens, key) >= 0
    }) {
      return nil
    }
    if tokens.contains(where: { token in
      !token.consumed && Tier0Lexicon.groups.contains { $0.words.contains(token.text) }
    }) {
      return nil
    }

    let a = mentions[0], b = mentions[1]
    let source: Mention, destination: Mention
    if a.marker == .from && b.marker != .from {
      (source, destination) = (a, b)
    } else if b.marker == .from && a.marker != .from {
      (source, destination) = (b, a)
    } else if a.marker == .to && b.marker != .to {
      (source, destination) = (b, a)
    } else if b.marker == .to && a.marker != .to {
      (source, destination) = (a, b)
    } else {
      return nil
    }

    var fromAccount = resolve(source, currency)
    var toAccount = resolve(destination, currency)
    if currency == nil {
      if let fromAccount, toAccount == nil { toAccount = resolve(destination, fromAccount.currency) }
      if let toAccount, fromAccount == nil { fromAccount = resolve(source, toAccount.currency) }
    }
    guard let fromAccount, let toAccount else { return nil }
    if fromAccount.id == toAccount.id || fromAccount.currency != toAccount.currency { return nil }

    return result(DeviceOperation(
      kind: "transfer", amount: amount, currency: fromAccount.currency, accountID: fromAccount.id,
      toAccountID: toAccount.id, date: date, confidence: maxConfidence
    ))
  }

  /// The one amount ("25", `k` after it × 1000) and the currency the words
  /// say, which some account must hold, taking their tokens.
  private static func readAmount(_ tokens: inout [Token], context: CaptureContext) -> (amount: String, currency: String?)? {
    let numbers = tokens.indices.filter { tokens[$0].isNumber && !tokens[$0].consumed }
    guard numbers.count == 1, var amount = parseNumber(tokens[numbers[0]].text) else { return nil }
    let amountIndex = numbers[0]
    tokens[amountIndex].consumed = true
    var amountEnd = amountIndex
    if amountIndex + 1 < tokens.count, !tokens[amountIndex + 1].consumed,
       multipliers.contains(tokens[amountIndex + 1].text) {
      amount = times1000(amount)
      amountEnd = amountIndex + 1
      tokens[amountEnd].consumed = true
    }
    if !isPositive(amount) || fractionDigits(amount) > 4 { return nil }

    var codes: [String] = []
    for i in tokens.indices where !tokens[i].consumed {
      let code = currencyWords[tokens[i].text]
        ?? (i == amountEnd + 1 ? Tier0Lexicon.adjacentCurrencies[tokens[i].text] : nil)
      guard let code else { continue }
      if !codes.contains(code) { codes.append(code) }
      tokens[i].consumed = true
    }
    if codes.count > 1 { return nil }
    let currency = codes.first
    if let currency, !context.accounts.contains(where: { $0.currency == currency }) { return nil }
    return (amount, currency)
  }

  private static func result(_ operation: DeviceOperation) -> DeviceParseResult {
    DeviceParseResult(parser: parserName, confidence: operation.confidence, operations: [operation])
  }

  // MARK: Tokens

  struct Token {
    let text: String
    let isNumber: Bool
    /// Taken by an account, the amount, a currency or a category.
    var consumed = false
  }

  enum Marker { case from, to }

  struct Mention {
    let candidates: [CaptureContext.Account]
    let marker: Marker?
  }

  struct HistoryMatch {
    let entry: CaptureContext.History
    let start: Int
    let length: Int
  }

  static func tokenize(_ text: String) -> [Token] {
    let normalized = text.lowercased().replacingOccurrences(of: "ё", with: "е") as NSString
    return tokenPattern.matches(in: normalized as String, range: NSRange(location: 0, length: normalized.length)).map { match in
      let value = normalized.substring(with: match.range)
      let first = value.unicodeScalars.first!.value
      return Token(text: value, isNumber: first >= 0x30 && first <= 0x39)
    }
  }

  /// The words of a name, as they'd appear in a sentence (numbers left out).
  private static func keyTokens(_ name: String) -> [String] {
    tokenize(name).filter { !$0.isNumber }.map(\.text)
  }

  /// Where `key` starts among the tokens not taken yet, or -1.
  private static func find(_ tokens: [Token], _ key: [String], ignoreConsumed: Bool = false) -> Int {
    var i = 0
    while i + key.count <= tokens.count {
      if matches(tokens, at: i, key, ignoreConsumed: ignoreConsumed) { return i }
      i += 1
    }
    return -1
  }

  private static func matches(_ tokens: [Token], at start: Int, _ key: [String], ignoreConsumed: Bool = false) -> Bool {
    if start + key.count > tokens.count { return false }
    for j in key.indices {
      let token = tokens[start + j]
      if (!ignoreConsumed && token.consumed) || token.text != key[j] { return false }
    }
    return true
  }

  private static func consume(_ tokens: inout [Token], _ start: Int, _ length: Int) {
    for i in start..<(start + length) { tokens[i].consumed = true }
  }

  // MARK: Accounts

  private static func accountMentions(_ tokens: inout [Token], _ accounts: [CaptureContext.Account]) -> [Mention] {
    var keys: [([String], CaptureContext.Account)] = []
    for account in accounts {
      let full = keyTokens(account.name)
      if !full.isEmpty { keys.append((full, account)) }
      let baseName = parenthetical.stringByReplacingMatches(
        in: account.name, range: NSRange(location: 0, length: (account.name as NSString).length), withTemplate: ""
      )
      let base = keyTokens(baseName)
      if !base.isEmpty && base.joined(separator: " ") != full.joined(separator: " ") { keys.append((base, account)) }
      let lowered = account.name.lowercased()
      if cashName.firstMatch(in: lowered, range: NSRange(location: 0, length: (lowered as NSString).length)) != nil {
        for alias in Tier0Lexicon.cashAliases { keys.append(([alias], account)) }
      }
    }

    var mentions: [Mention] = []
    var i = 0
    while i < tokens.count {
      var length = 0
      var candidates: [CaptureContext.Account] = []
      var marker: Marker?
      for (key, account) in keys {
        if key.count < length || !matches(tokens, at: i, key) { continue }
        if key.count > length {
          length = key.count
          candidates = [account]
        } else if !candidates.contains(account) {
          candidates.append(account)
        }
      }
      if length == 0 && !tokens[i].isNumber && !tokens[i].consumed {
        let word = tokens[i].text
        for suffix in Tier0Lexicon.ablativeSuffixes {
          if word.count <= suffix.count + 1 || !word.hasSuffix(suffix) { continue }
          let stem = String(word.dropLast(suffix.count))
          for (key, account) in keys where key.count == 1 && key[0] == stem && !candidates.contains(account) {
            candidates.append(account)
          }
          if !candidates.isEmpty {
            length = 1
            marker = .from
            break
          }
        }
      }
      if length == 0 {
        i += 1
        continue
      }
      if marker == nil && i > 0 {
        let previous = tokens[i - 1].text
        if from.contains(previous) {
          marker = .from
        } else if to.contains(previous) {
          marker = .to
        }
      }
      mentions.append(Mention(candidates: candidates, marker: marker))
      consume(&tokens, i, length)
      i += length
    }
    return mentions
  }

  /// The one account the mention can mean in `currency` (any when nil).
  private static func resolve(_ mention: Mention, _ currency: String?) -> CaptureContext.Account? {
    let candidates = currency.map { code in mention.candidates.filter { $0.currency == code } } ?? mention.candidates
    return candidates.count == 1 ? candidates[0] : nil
  }

  private static func everyday(_ accounts: [CaptureContext.Account], _ currency: String) -> CaptureContext.Account? {
    accounts.first { $0.everyday && $0.currency == currency }
  }

  // MARK: Categories

  private static func historyMatch(_ tokens: [Token], _ history: [CaptureContext.History]) -> HistoryMatch? {
    var best: HistoryMatch?
    for entry in history {
      let key = keyTokens(entry.name)
      if key.isEmpty || (best.map { key.count <= $0.length } ?? false) { continue }
      let start = find(tokens, key)
      if start >= 0 { best = HistoryMatch(entry: entry, start: start, length: key.count) }
    }
    return best
  }

  private static func categoryForGroup(_ group: Tier0Lexicon.Group, _ categories: [CaptureContext.Category]) -> CaptureContext.Category? {
    for name in group.names {
      if let category = categories.first(where: { keyTokens($0.name).joined(separator: " ") == name }) {
        return category
      }
    }
    return nil
  }

  private static func leftoverName(_ tokens: [Token]) -> String? {
    let words = tokens.filter {
      !$0.consumed && !$0.isNumber && currencyWords[$0.text] == nil && !notNames.contains($0.text)
    }.map(\.text)
    if words.isEmpty { return nil }
    let name = words.joined(separator: " ")
    return name.prefix(1).uppercased() + name.dropFirst()
  }

  // MARK: Debts

  struct PersonMatch {
    /// The person's own name, not the spelling in the sentence.
    let name: String
    let start: Int
    let length: Int
    /// Written as is, without a case ending ("Batyr", not "Batyrdan").
    let exact: Bool
  }

  /// The debt kind the words say, or nil; checks an on-device model's draft.
  public static func debtKind(_ text: String, context: CaptureContext) -> String? {
    let tokens = tokenize(text)
    let cues = debtCues(tokens)
    if cues.isEmpty { return nil }
    return debtDirection(tokens, cues: cues, people: people(tokens, context.counterparties))?.kind
  }

  /// One debt with one known person: the cue gives the kind, the rest is
  /// read as for spending. Anything else a debt sentence says (another block
  /// word, spending or income words) leaves it to the server.
  private static func debtResult(
    _ tokens: [Token], cues: [Tier0Lexicon.DebtCue], context: CaptureContext, today: String
  ) -> DeviceParseResult? {
    var tokens = tokens
    let people = people(tokens, context.counterparties)
    guard let person = people.first, people.allSatisfy({ $0.name == person.name }),
          let direction = debtDirection(tokens, cues: cues, people: people) else { return nil }
    let allowed = Set(direction.cue.words).union(debtNouns)
    if tokens.contains(where: { token in
      let says = block.contains(token.text) || income.contains(token.text) || expense.contains(token.text)
        || transfer.contains(token.text)
      return says && !allowed.contains(token.text)
    }) {
      return nil
    }
    for match in people { consume(&tokens, match.start, match.length) }

    let mentions = accountMentions(&tokens, context.accounts)
    guard mentions.count <= 1, let read = readAmount(&tokens, context: context) else { return nil }
    let account: CaptureContext.Account
    let currency: String
    if let mention = mentions.first {
      guard let named = resolve(mention, read.currency) else { return nil }
      account = named
      currency = read.currency ?? named.currency
    } else {
      guard let resolved = read.currency ?? context.familyCurrency,
            let picked = everyday(context.accounts, resolved) else { return nil }
      account = picked
      currency = resolved
    }
    let currencyKnown = read.currency != nil || !mentions.isEmpty
    let date = tokens.contains(where: { yesterday.contains($0.text) }) ? dayBefore(today) : today

    return result(DeviceOperation(
      kind: direction.kind, amount: read.amount, currency: currency, accountID: account.id, date: date,
      confidence: currencyKnown ? maxConfidence : guessedConfidence,
      counterparty: DeviceCounterparty(name: person.name)
    ))
  }

  /// The debt cues whose words all appear.
  private static func debtCues(_ tokens: [Token]) -> [Tier0Lexicon.DebtCue] {
    let words = Set(tokens.map(\.text))
    return Tier0Lexicon.debtCues.filter { $0.words.allSatisfy(words.contains) }
  }

  /// The kind the longest cue says, as seen by the writer. The writer is the
  /// one acting unless "me" is the one paid or lent to, or a known person is
  /// named as is before the verb ("Batyr lent 100"): then it's reversed.
  /// Nil when the longest cues disagree, or when nothing says who acted
  /// (no "I", the verb not first and no known person).
  private static func debtDirection(
    _ tokens: [Token], cues: [Tier0Lexicon.DebtCue], people: [PersonMatch]
  ) -> (kind: String, cue: Tier0Lexicon.DebtCue)? {
    guard let longest = cues.map(\.words.count).max() else { return nil }
    let top = cues.filter { $0.words.count == longest }
    guard let cue = top.first, top.allSatisfy({ $0.kind == cue.kind }) else { return nil }
    if cue.fixed { return (cue.kind, cue) }
    guard let verb = tokens.firstIndex(where: { cue.words.contains($0.text) }) else { return nil }

    let writerReceives = tokens.contains { meWords.contains($0.text) }
      || people.contains { $0.exact && $0.start < verb }
    if writerReceives, let reversed = reversedDebt[cue.kind] { return (reversed, cue) }
    let writerActs = verb == 0 || tokens.contains { selfWords.contains($0.text) } || !people.isEmpty
    return writerActs ? (cue.kind, cue) : nil
  }

  /// Known people the words name; the last word of a name may carry a case
  /// ending of up to three letters ("Batyrdan", "Батыру", "Merdana").
  static func people(_ tokens: [Token], _ counterparties: [CaptureContext.Counterparty]) -> [PersonMatch] {
    var matches: [PersonMatch] = []
    for person in counterparties {
      for spelling in [person.name] + person.aliases {
        let key = keyTokens(spelling)
        guard let last = key.last else { continue }
        var i = 0
        while i + key.count <= tokens.count {
          let word = tokens[i + key.count - 1].text
          let exact = word == last
          let inflected = last.count >= 3 && word.hasPrefix(last) && word.count - last.count <= 3
          if (exact || inflected) && zip(key.dropLast(), tokens[i...]).allSatisfy({ $0 == $1.text }) {
            matches.append(PersonMatch(name: person.name, start: i, length: key.count, exact: exact))
          }
          i += 1
        }
      }
    }
    return matches
  }

  // MARK: Numbers and dates

  /// A canonical positive decimal string ("1000", "25.5"), or nil.
  static func parseNumber(_ raw: String) -> String? {
    let groups = raw.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "." || $0 == "," }).map(String.init)
    let separators = raw.filter { $0 == "." || $0 == "," }.map(String.init)
    if separators.isEmpty { return canonical(raw, "") }

    let last = groups[groups.count - 1]
    let head = Array(groups.dropLast())
    if last.count == 3 && Set(separators).count == 1 && isGrouping(groups) {
      return canonical(groups.joined(), "")
    }
    if separators.count == 1 && last.count <= 4 {
      return canonical(groups[0], last)
    }
    let leading = Set(separators.dropLast())
    if last.count <= 4 && leading.count == 1 && !leading.contains(separators[separators.count - 1]) && isGrouping(head) {
      return canonical(head.joined(), last)
    }
    return nil
  }

  /// "1,000,000": a non-zero first group of 1–3 digits, then groups of 3.
  private static func isGrouping(_ groups: [String]) -> Bool {
    let first = groups[0]
    return !first.isEmpty && first.count <= 3 && first.contains(where: { $0 != "0" })
      && groups.dropFirst().allSatisfy { $0.count == 3 }
  }

  private static func canonical(_ integer: String, _ fraction: String) -> String {
    var whole = String(integer.drop(while: { $0 == "0" }))
    if whole.isEmpty { whole = "0" }
    var decimals = fraction
    while decimals.hasSuffix("0") { decimals.removeLast() }
    return decimals.isEmpty ? whole : "\(whole).\(decimals)"
  }

  static func times1000(_ value: String) -> String {
    let parts = value.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
    let whole = parts[0]
    let fraction = parts.count > 1 ? parts[1] : ""
    if fraction.count >= 3 {
      return canonical(whole + fraction.prefix(3), String(fraction.dropFirst(3)))
    }
    return canonical(whole + fraction + String(repeating: "0", count: 3 - fraction.count), "")
  }

  private static func isPositive(_ value: String) -> Bool {
    value.contains { $0 != "0" && $0 != "." }
  }

  private static func fractionDigits(_ value: String) -> Int {
    guard let dot = value.firstIndex(of: ".") else { return 0 }
    return value.distance(from: dot, to: value.endIndex) - 1
  }

  static func dayBefore(_ day: String) -> String {
    let parts = day.split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3 else { return day }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    guard let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
          let previous = calendar.date(byAdding: .day, value: -1, to: date) else { return day }
    let c = calendar.dateComponents([.year, .month, .day], from: previous)
    return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
  }
}
