import AppIntents

/// The conversation shared by every entry point (App Shortcut, Siri AI tool):
/// send the capture down the parse ladder (`CapturePipeline`), answer its
/// questions, confirm a draft, and return what Siri should say at the end.
/// Without a server it goes to the outbox and Siri says so.
@available(iOS 16.0, *)
enum CaptureConversation {
  private static let maxTurns = 3

  static func run(
    text: String,
    source: String,
    fields: StructuredCapture? = nil,
    ask: (String) async throws -> String,
    confirm: (String) async throws -> Void
  ) async throws -> String {
    do {
      return try await converse(text: text, source: source, fields: fields, ask: ask, confirm: confirm)
    } catch let failure as CaptureClient.Failure {
      // Said as the answer: a thrown error reaches Siri wrapped in a system error name.
      return String(localized: failure.localizedStringResource)
    }
  }

  private static func converse(
    text: String,
    source: String,
    fields: StructuredCapture?,
    ask: (String) async throws -> String,
    confirm: (String) async throws -> Void
  ) async throws -> String {
    let client = try CaptureClient()
    let ladder = CaptureTiers.ladder(prefilled: prefilled(fields, text: text))
    guard case .sent(var capture) = try await CapturePipeline.submit(
      text: text, source: source, client: client, ladder: ladder
    ) else {
      return String(localized: "Saved offline, I'll sync it.")
    }
    // The server is reachable: a good moment to send what's queued.
    defer { CaptureSync.runInBackground() }

    for _ in 0..<maxTurns {
      switch capture.status {
      case "auto_saved", "confirmed":
        return capture.speech ?? String(localized: "Saved.")
      case "needs_input":
        guard let question = capture.questions.first else { return openAppMessage }
        let reply = try await ask(question.text)
        capture = try await client.answer(capture.id, questionID: question.id, text: reply)
      case "draft":
        guard !capture.operations.isEmpty else {
          return String(localized: "I couldn't work out what to record. Try again with an amount, like “coffee 25 manat”.")
        }
        let summary = capture.speech ?? capture.operations.compactMap(\.summary).joined(separator: "; ")
        try await confirm(summary)
        do {
          capture = try await client.confirm(capture.id)
        } catch let failure as CaptureClient.Failure where failure.outcome == .unreachable {
          CaptureEnvironment.store.updateBreaker { $0.recordFailure() }
          return String(localized: "I couldn't reach Atlantis to save it. It's waiting in the app for you to confirm.")
        }
        return String(localized: "Saved.")
      case "failed":
        return capture.error?.message ?? String(localized: "I couldn't understand that. Please try again.")
      default:
        return openAppMessage
      }
    }
    return openAppMessage
  }

  /// The operation Siri AI's fields describe, as the ladder's first rung, or
  /// nil when Siri filled too little and the words should be parsed instead.
  private static func prefilled(_ fields: StructuredCapture?, text: String) -> DeviceParseResult? {
    guard let fields, !fields.isEmpty, let context = CaptureEnvironment.store.cachedContext()?.context else { return nil }
    let result = fields.result(text: text, context: context, today: captureDay())
    let outcome = result.map { "operation \($0.confidence)" } ?? "not enough"
    CaptureTiers.log.info("Siri AI fields: \(outcome, privacy: .public)")
    return result
  }

  private static var openAppMessage: String {
    String(localized: "Let's finish this in the Atlantis app.")
  }
}

/// "Hey Siri, log in Atlantis" → "What happened?" → the capture conversation.
@available(iOS 16.0, *)
struct LogMoneyIntent: AppIntent {
  static let title: LocalizedStringResource = "Log Money"
  static let description = IntentDescription(
    "Records spending, income, transfers and debts in Atlantis from a sentence, like “coffee 25 manat” or “borrowed 120 TMT from Batyr”."
  )
  static let openAppWhenRun = false
  // The saved session is in the Keychain, readable only while the phone is unlocked.
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

  @Parameter(title: "What happened?", requestValueDialog: "What did you spend or receive?")
  var text: String

  @Parameter(title: "Follow-up answer")
  var answer: String?

  func perform() async throws -> some IntentResult & ProvidesDialog {
    let message = try await CaptureConversation.run(
      text: text,
      source: "siri",
      ask: { question in try await $answer.requestValue(IntentDialog(stringLiteral: question)) },
      confirm: { summary in
        try await requestConfirmation(
          result: .result(dialog: IntentDialog(stringLiteral: summary)),
          confirmationActionName: .add
        )
      }
    )
    return .result(dialog: IntentDialog(stringLiteral: message))
  }
}

/// The same action exposed to Siri AI as a tool (iOS 27.3 Developer Preview),
/// so Siri can call it from a plain request with no fixed phrase.
@available(iOS 27.3, *)
@AppIntent(.tool)
struct LogMoneyToolIntent: AppIntent {
  static let title: LocalizedStringResource = "Log Money in Atlantis"
  static let description = IntentDescription(
    "Use when the person tells you about money they spent, received, moved between their accounts, borrowed, lent or paid back, in any currency (TMT/manat, USD, USDT, EUR). Pass their words unchanged, and fill amount, currency, kind, account, category and person only when the words make them clear. Atlantis works out the records and asks to confirm when unsure."
  )
  static let openAppWhenRun = false
  // The saved session is in the Keychain, readable only while the phone is unlocked.
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

  @Parameter(title: "What happened", description: "The person's own words, unchanged.")
  var text: String

  @Parameter(title: "Amount", description: "The amount of money, a positive number, when it is clear.")
  var amount: Double?

  @Parameter(title: "Currency", description: "The currency as an ISO code (TMT for manat, USD, USDT, EUR), when said.")
  var currency: String?

  @Parameter(title: "Kind", description: "Spent, received, borrowed, lent, paid back or got paid back, when clear.")
  var kind: CaptureKindOption?

  @Parameter(title: "Account", description: "The person's account the money left or arrived in, only when they name it.")
  var account: CaptureAccountEntity?

  @Parameter(title: "Category", description: "The category of the spending or income, when one fits.")
  var category: CaptureCategoryEntity?

  @Parameter(title: "Person", description: "Who lent, borrowed or paid back, for debts only.")
  var person: CapturePersonEntity?

  @Parameter(title: "Follow-up answer")
  var answer: String?

  func perform() async throws -> some IntentResult & ProvidesDialog {
    let fields = StructuredCapture(
      amount: amount, currency: currency, kind: kind?.rawValue, accountID: account?.id,
      categoryID: category?.id, counterparty: person?.id
    )
    let message = try await CaptureConversation.run(
      text: text,
      source: "siri",
      fields: fields,
      ask: { question in try await $answer.requestValue(IntentDialog(stringLiteral: question)) },
      confirm: { summary in
        try await requestConfirmation(
          result: .result(dialog: IntentDialog(stringLiteral: summary)),
          confirmationActionName: .add
        )
      }
    )
    return .result(dialog: IntentDialog(stringLiteral: message))
  }
}

@available(iOS 17.0, *)
struct AtlantisShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: LogMoneyIntent(),
      phrases: [
        "Log in \(.applicationName)",
        "Log money in \(.applicationName)",
        "Add to \(.applicationName)",
        "Record in \(.applicationName)",
      ],
      shortTitle: "Log Money",
      systemImageName: "banknote"
    )
  }
}
