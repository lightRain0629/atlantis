import Foundation

/// Turns a model's drafts (names) into operations (ids) and decides how far
/// to trust them. A model is fluent but can make up an amount, flip a debt's
/// direction or pick a savings account, so every draft is checked against
/// the sentence, and the confidence is computed here; the model isn't asked
/// for its own.
///
/// Confidence, before the server's checks and auto-save policy:
/// - 0.9 at most, like tier 0, until device tiers are proven;
/// - 0.8 when the currency or the account was guessed (not in the words);
/// - 0.8 for exchanges and debts, below the 0.85 auto threshold, so the
///   server parses those too whenever it's reachable; a debt whose direction
///   tier 0's cues make clear takes that direction;
/// - 0.7 for spending or income without a category.
/// A draft that contradicts the sentence (an amount or currency it doesn't
/// contain, income words on an expense) or can't be resolved drops the whole
/// result, leaving the sentence to the server.
public enum ModelDraftResolver {
  public static let maxConfidence = 0.9
  public static let guessedConfidence = 0.8
  /// Exchanges and debt kinds: never above this, below the auto threshold.
  public static let unprovenKindConfidence = 0.8
  public static let uncategorizedConfidence = 0.7

  static let debtKinds: Set<String> = ["borrow", "lend", "repay_debt", "collect_debt"]
  static let supportedKinds: Set<String> = debtKinds.union(["expense", "income", "transfer", "exchange"])

  /// How much of the draft must be backed by the sentence's words.
  public struct Checks: Equatable {
    /// The amount must be a number in the sentence.
    public var amountInText: Bool
    /// The draft's currency counts as said even without a currency word.
    public var currencyGiven: Bool
    /// The draft's accounts count as named even if the words don't name them.
    public var accountsGiven: Bool
    /// A new person's name must appear in the sentence.
    public var personInText: Bool

    /// A model reading the sentence.
    public static let sentence = Checks(amountInText: true, currencyGiven: false, accountsGiven: false, personInText: true)

    public init(amountInText: Bool, currencyGiven: Bool, accountsGiven: Bool, personInText: Bool) {
      self.amountInText = amountInText
      self.currencyGiven = currencyGiven
      self.accountsGiven = accountsGiven
      self.personInText = personInText
    }
  }

  public static func resolve(
    _ reply: ModelReply, text: String, context: CaptureContext, today: String, parser: String,
    checks: Checks = .sentence
  ) -> DeviceParseResult? {
    let words = Words(text)
    guard !reply.operations.isEmpty, reply.operations.count <= ModelSchema.maxOperations,
          !reply.operations.contains(where: { $0.kind == "unclear" }) else { return nil }
    if checks.amountInText && reply.operations.count > max(words.amounts.count, 1) { return nil }

    let date = words.saysYesterday ? Tier0Parser.dayBefore(today) : today
    let debtKind = Tier0Parser.debtKind(text, context: context)
    var operations: [DeviceOperation] = []
    for (index, draft) in reply.operations.enumerated() {
      // Models sometimes add the reverse leg of a transfer or exchange as a second record.
      let echo = reply.operations[..<index].contains { earlier in
        (earlier.kind == "transfer" || earlier.kind == "exchange") && earlier.kind == draft.kind && earlier.amount == draft.amount
      }
      if echo { continue }
      guard let operation = resolve(draft, words: words, context: context, date: date, checks: checks, debtKind: debtKind) else {
        return nil
      }
      operations.append(operation)
    }
    let confidence = operations.map(\.confidence).min() ?? 0
    return DeviceParseResult(parser: parser, confidence: confidence, operations: operations)
  }

  static func resolve(
    _ draft: ModelDraft, words: Words, context: CaptureContext, date: String, checks: Checks, debtKind: String? = nil
  ) -> DeviceOperation? {
    var kind = draft.kind
    guard supportedKinds.contains(kind), let amount = decimal(draft.amount) else { return nil }
    // Models flip lend and borrow; the words' own direction wins. A model
    // that missed the debt altogether is dropped.
    if let debtKind, kind != debtKind {
      guard debtKinds.contains(kind) else { return nil }
      kind = debtKind
    }
    if checks.amountInText && !words.amounts.contains(amount) { return nil }
    if kind == "expense" && words.saysIncome && !words.saysExpense { return nil }
    if kind == "income" && words.saysExpense && !words.saysIncome { return nil }

    var confidence = maxConfidence
    func cap(_ value: Double) { confidence = min(confidence, value) }
    // Words tier 0 leaves to the server (lent, вернул, gaýtardym…) or a known
    // person on plain spending or income: the model may have missed a debt.
    if (kind == "expense" || kind == "income") && (words.saysDebtOrPerson || words.mentionsPerson(in: context)) {
      cap(guessedConfidence)
    }

    // Currency: one the family holds, and the one the words say when they say one.
    let named = draft.account.flatMap { name in context.accounts.first { $0.name == name } }
    guard let currency = (draft.currency ?? named?.currency)?.uppercased(),
          context.accounts.contains(where: { $0.currency.uppercased() == currency }) else { return nil }
    if !words.currencies.isEmpty && !words.currencies.contains(currency) { return nil }
    if words.currencies.isEmpty && !checks.currencyGiven { cap(guessedConfidence) }

    // Account: the model's pick when the words name it or it's the everyday
    // one (never an unnamed savings account), else the everyday account.
    var account = named
    if let picked = account, !checks.accountsGiven, !picked.everyday, !words.names(picked) {
      account = nil
      cap(guessedConfidence)
    }
    if let picked = account, picked.currency.uppercased() != currency {
      if let sibling = sibling(of: picked, currency: currency, context: context) {
        // "from savings" in dollars: Savings (USD), not Savings (TMT).
        account = sibling
      } else if kind == "transfer" || kind == "exchange" || checks.accountsGiven || words.names(picked) {
        // A named account that doesn't hold the currency contradicts the words.
        return nil
      } else {
        // Spending in another currency comes from that currency's everyday account, as on the server.
        account = nil
      }
    }
    let resolved = account ?? context.accounts.first { $0.everyday && $0.currency.uppercased() == currency }
    guard let account = resolved, account.currency.uppercased() == currency else { return nil }

    var operation = DeviceOperation(
      kind: kind, amount: amount, currency: currency, accountID: account.id,
      name: draft.name, date: date, confidence: maxConfidence
    )

    switch kind {
    case "expense", "income":
      let category = draft.category.flatMap { name in context.categories.first { $0.name == name } }
      operation.categoryID = category?.id
      if operation.name == nil { operation.name = category?.name }
      if category == nil { cap(uncategorizedConfidence) }
    case "transfer", "exchange":
      guard var to = draft.toAccount.flatMap({ name in context.accounts.first { $0.name == name } }) else { return nil }
      if !checks.accountsGiven && !words.names(to) && !to.everyday { return nil }
      if kind == "transfer" {
        if to.currency.uppercased() != currency, let sibling = sibling(of: to, currency: currency, context: context) {
          to = sibling
        }
        guard to.currency.uppercased() == currency, to.id != account.id else { return nil }
      } else {
        guard to.currency.uppercased() != currency else { return nil }
        operation.rate = draft.rate.flatMap { decimal($0, places: 12) }
        operation.toAmount = draft.toAmount.flatMap { decimal($0) }
        guard operation.rate != nil || operation.toAmount != nil else { return nil }
        cap(unprovenKindConfidence)
      }
      operation.toAccountID = to.id
    default:
      guard let person = counterparty(draft, words: words, context: context, checks: checks) else { return nil }
      operation.counterparty = DeviceCounterparty(name: person)
      cap(unprovenKindConfidence)
    }

    operation.confidence = confidence
    return operation
  }

  /// The person on a debt: the model's known person or new name, whichever
  /// the words contain ("B" isn't Batyr), as the known spelling when a name
  /// with a Turkmen or Russian case ending matches one ("Batyrdan", "Батыру").
  static func counterparty(_ draft: ModelDraft, words: Words, context: CaptureContext, checks: Checks) -> String? {
    let known = draft.person == ModelSchema.newPerson ? nil : draft.person
    for said in [known, draft.newPerson].compactMap({ $0 }) where !said.isEmpty {
      let person = context.counterparties.first { $0.name == said }
      let spellings = person.map { [$0.name] + $0.aliases } ?? [said]
      if checks.personInText && !spellings.contains(where: words.contains(name:)) { continue }
      return knownPerson(said, context: context) ?? said
    }
    return nil
  }

  /// The account with the same name apart from the "(TMT)" part, in `currency`.
  static func sibling(of account: CaptureContext.Account, currency: String, context: CaptureContext) -> CaptureContext.Account? {
    let base = baseName(account.name)
    return context.accounts.first { $0.currency.uppercased() == currency && baseName($0.name) == base }
  }

  static func baseName(_ name: String) -> String {
    name.replacingOccurrences(of: "\\s*\\(.*\\)\\s*$", with: "", options: .regularExpression).lowercased()
  }

  static func knownPerson(_ said: String, context: CaptureContext) -> String? {
    let lowered = said.lowercased()
    for person in context.counterparties {
      for name in [person.name] + person.aliases {
        let base = name.lowercased()
        guard base.count >= 3 else { continue }
        if lowered == base || (lowered.hasPrefix(base) && lowered.count - base.count <= 3) { return person.name }
      }
    }
    return nil
  }

  /// A positive decimal string with at most `places` decimals, or nil.
  static func decimal(_ value: Double, places: Int = 4) -> String? {
    guard value.isFinite, value > 0, value < 1e15 else { return nil }
    let formatter = NumberFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.numberStyle = .decimal
    formatter.usesGroupingSeparator = false
    formatter.minimumFractionDigits = 0
    formatter.maximumFractionDigits = places
    guard let text = formatter.string(from: NSNumber(value: value)), text != "0" else { return nil }
    return text
  }

  /// What the resolver reads from the sentence, with tier 0's word lists.
  struct Words {
    let tokens: [String]
    /// Canonical amounts ("25", "1000", "19.8").
    let amounts: Set<String>
    let currencies: Set<String>
    let saysYesterday: Bool
    let saysIncome: Bool
    let saysExpense: Bool
    let saysDebtOrPerson: Bool

    init(_ text: String) {
      let parsed = Tier0Parser.tokenize(text)
      tokens = parsed.map(\.text)
      var amounts = Set<String>()
      var currencies = Set<String>()
      for (i, token) in parsed.enumerated() {
        if token.isNumber, let value = Tier0Parser.parseNumber(token.text) {
          let next = i + 1 < parsed.count ? parsed[i + 1].text : ""
          amounts.insert(Tier0Lexicon.multipliers.contains(next) ? Tier0Parser.times1000(value) : value)
          if let code = Tier0Lexicon.adjacentCurrencies[next] { currencies.insert(code) }
        } else if let code = Tier0Parser.currencyWords[token.text] {
          currencies.insert(code)
        }
      }
      self.amounts = amounts
      self.currencies = currencies
      saysYesterday = tokens.contains(where: Tier0Lexicon.yesterdayWords.contains)
      saysIncome = tokens.contains(where: Tier0Parser.income.contains)
      saysExpense = tokens.contains(where: Tier0Parser.expense.contains)
      saysDebtOrPerson = tokens.contains(where: Tier0Lexicon.blockWords.contains)
    }

    /// Whether a word starts with `name` (case endings: "Batyrdan"), or is a
    /// cut-off of a name at least three letters long.
    func contains(name: String) -> Bool {
      let key = name.lowercased()
      guard !key.isEmpty else { return false }
      return tokens.contains { $0.hasPrefix(key) || ($0.count >= 3 && key.hasPrefix($0)) }
    }

    func mentionsPerson(in context: CaptureContext) -> Bool {
      context.counterparties.contains { person in
        ([person.name] + person.aliases).contains { $0.count >= 3 && contains(name: $0) }
      }
    }

    /// Whether the words name `account`: every word of its name without the
    /// "(TMT)" part starts a word in the sentence ("savings" in "savingsdan"),
    /// or a cash alias names a cash account.
    func names(_ account: CaptureContext.Account) -> Bool {
      let key = Tier0Parser.tokenize(ModelDraftResolver.baseName(account.name)).filter { !$0.isNumber }.map(\.text)
      if !key.isEmpty && key.allSatisfy({ word in tokens.contains { $0.hasPrefix(word) } }) { return true }
      let lowered = account.name.lowercased()
      let isCash = ["cash", "наличн", "nagt"].contains(where: lowered.contains)
      return isCash && tokens.contains { token in Tier0Lexicon.cashAliases.contains { token.hasPrefix($0) } }
    }
  }
}

/// The fields Siri AI filled on the tool intent, with the entities already
/// resolved to the parse context's ids. Turned into the same operation a
/// model's draft would be, with the same checks except that Siri's amount,
/// currency and account count as said.
public struct StructuredCapture: Equatable {
  public var amount: Double?
  public var currency: String?
  public var kind: String?
  public var accountID: String?
  public var categoryID: String?
  public var counterparty: String?

  public init(
    amount: Double? = nil, currency: String? = nil, kind: String? = nil, accountID: String? = nil,
    categoryID: String? = nil, counterparty: String? = nil
  ) {
    self.amount = amount
    self.currency = currency
    self.kind = kind
    self.accountID = accountID
    self.categoryID = categoryID
    self.counterparty = counterparty
  }

  /// Whether Siri filled anything at all.
  public var isEmpty: Bool {
    amount == nil && currency == nil && kind == nil && accountID == nil && categoryID == nil && counterparty == nil
  }

  /// An operation from the fields, or nil when they aren't enough (no amount
  /// or kind) and the sentence should go down the ladder instead.
  public func result(text: String, context: CaptureContext, today: String) -> DeviceParseResult? {
    guard let amount, let kind else { return nil }
    let account = accountID.flatMap { id in context.accounts.first { $0.id == id } }
    if accountID != nil && account == nil { return nil }
    let draft = ModelDraft(
      kind: kind,
      amount: amount,
      currency: currency.flatMap(Self.currencyCode) ?? account?.currency,
      account: account?.name,
      category: categoryID.flatMap { id in context.categories.first { $0.id == id }?.name },
      person: counterparty,
      name: nil
    )
    let checks = ModelDraftResolver.Checks(
      amountInText: false, currencyGiven: currency != nil || account != nil, accountsGiven: true, personInText: false
    )
    return ModelDraftResolver.resolve(
      ModelReply(operations: [draft]), text: text, context: context, today: today,
      parser: ModelTier.appleParser, checks: checks
    )
  }

  /// "TMT", "manat", "dollars" → an ISO code.
  static func currencyCode(_ value: String) -> String? {
    let lowered = value.lowercased().trimmingCharacters(in: .whitespaces)
    if let code = Tier0Parser.currencyWords[lowered] { return code }
    let upper = lowered.uppercased()
    return upper.count == 3 || upper.count == 4 ? upper : nil
  }
}
