import Foundation

/// One operation as an on-device model drafts it: names from the parse
/// context rather than ids. `ModelDraftResolver` turns it into a
/// `DeviceOperation`.
public struct ModelDraft: Equatable, Sendable {
  public var kind: String
  public var amount: Double
  public var currency: String?
  public var account: String?
  public var toAccount: String?
  public var category: String?
  /// A known person's name, or `ModelSchema.newPerson`.
  public var person: String?
  public var newPerson: String?
  public var rate: Double?
  public var toAmount: Double?
  public var name: String?

  public init(
    kind: String, amount: Double, currency: String? = nil, account: String? = nil, toAccount: String? = nil,
    category: String? = nil, person: String? = nil, newPerson: String? = nil, rate: Double? = nil,
    toAmount: Double? = nil, name: String? = nil
  ) {
    self.kind = kind
    self.amount = amount
    self.currency = currency
    self.account = account
    self.toAccount = toAccount
    self.category = category
    self.person = person
    self.newPerson = newPerson
    self.rate = rate
    self.toAmount = toAmount
    self.name = name
  }
}

/// What the model answered for one sentence.
public struct ModelReply: Equatable, Sendable {
  public var operations: [ModelDraft]

  public init(operations: [ModelDraft]) {
    self.operations = operations
  }

  /// From the model's JSON (`{"operations": [{"kind", "amount", …}]}`).
  /// Operations without a kind or a numeric amount are skipped.
  public static func decode(_ json: Any) -> ModelReply {
    let object = json as? [String: Any] ?? [:]
    let items = object["operations"] as? [[String: Any]] ?? []
    return ModelReply(operations: items.compactMap { item in
      guard let kind = string(item["kind"]), let amount = number(item["amount"]) else { return nil }
      return ModelDraft(
        kind: kind, amount: amount, currency: string(item["currency"]), account: string(item["account"]),
        toAccount: string(item["to_account"]), category: string(item["category"]), person: string(item["contact"]),
        newPerson: string(item["new_contact"]), rate: number(item["rate"]), toAmount: number(item["to_amount"]),
        name: string(item["name"])
      )
    })
  }

  private static func string(_ value: Any?) -> String? {
    guard let text = value as? String else { return nil }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }

  private static func number(_ value: Any?) -> Double? {
    if let number = value as? NSNumber, !(value is Bool) { return number.doubleValue }
    if let text = value as? String { return Double(text.replacingOccurrences(of: ",", with: ".")) }
    return nil
  }
}

/// An on-device language model tier 1 can use. The app's is Apple's
/// Foundation Models (`AppleFoundationLanguageModel`); tests use a fake.
public protocol CaptureLanguageModel: Sendable {
  /// Whether it can run right now (Apple Intelligence on, model downloaded).
  var isAvailable: Bool { get }

  /// Whether it understands sentences in `language` (ISO 639-1).
  func supports(language: String) -> Bool

  /// Drafts operations for the sentence in `prompt`, with every name limited
  /// to `schema`.
  func draft(instructions: String, prompt: String, schema: ModelSchema) async throws -> ModelReply

  /// Loads the model ahead of a parse, where that helps.
  func prewarm(instructions: String)
}

public extension CaptureLanguageModel {
  func prewarm(instructions: String) {}
}

/// Tier 1: an on-device model with guided generation. It runs only when the
/// model reports itself available and supports the sentence's language
/// (never by device name), gives up after `timeout`, and its drafts go
/// through `ModelDraftResolver`, which checks them against the sentence and
/// caps the confidence.
public struct ModelTier: CaptureDeviceTier {
  public static let appleParser = "device:apple_fm"
  /// Siri's whole turn has to fit tier 1, a server parse and the reply.
  public static let defaultTimeout: TimeInterval = 5

  public let parser: String
  public let model: CaptureLanguageModel
  public let timeout: TimeInterval

  public init(model: CaptureLanguageModel, parser: String = ModelTier.appleParser, timeout: TimeInterval = ModelTier.defaultTimeout) {
    self.model = model
    self.parser = parser
    self.timeout = timeout
  }

  /// Whether this sentence would be given to the model at all.
  public func accepts(_ text: String) -> Bool {
    guard model.isAvailable, let language = CaptureLanguage.detect(text) else { return false }
    return model.supports(language: language)
  }

  public func parse(_ text: String, context: CaptureContext, today: String) async -> DeviceParseResult? {
    guard !context.accounts.isEmpty, accepts(text) else { return nil }
    let model = self.model
    let instructions = ModelPrompt.instructions(context: context)
    let prompt = ModelPrompt.prompt(text: text, context: context)
    let schema = ModelSchema(context: context)
    guard let reply = await firstOf(timeout: timeout, {
      try await model.draft(instructions: instructions, prompt: prompt, schema: schema)
    }) else {
      return nil
    }
    return ModelDraftResolver.resolve(reply, text: text, context: context, today: today, parser: parser)
  }
}

/// `operation`'s value, or nil when it throws or takes longer than `timeout`.
/// Returns at the deadline even if the operation ignores cancellation.
func firstOf<T: Sendable>(timeout: TimeInterval, _ operation: @escaping @Sendable () async throws -> T) async -> T? {
  let race = Race<T>()
  return await withTaskCancellationHandler {
    await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
      race.start(continuation)
      race.attach(Task {
        let value = try? await operation()
        race.finish(value)
      })
      race.attach(Task {
        try? await Task.sleep(nanoseconds: UInt64(max(timeout, 0) * 1_000_000_000))
        race.finish(nil)
      })
    }
  } onCancel: {
    race.finish(nil)
  }
}

/// Resumes the continuation once, from whichever side finishes first.
private final class Race<T>: @unchecked Sendable {
  private let lock = NSLock()
  private var continuation: CheckedContinuation<T?, Never>?
  private var done = false
  private var tasks: [Task<Void, Never>] = []

  func start(_ continuation: CheckedContinuation<T?, Never>) {
    lock.lock()
    defer { lock.unlock() }
    if done {
      continuation.resume(returning: nil)
    } else {
      self.continuation = continuation
    }
  }

  func attach(_ task: Task<Void, Never>) {
    lock.lock()
    let finished = done
    if !finished { tasks.append(task) }
    lock.unlock()
    if finished { task.cancel() }
  }

  func finish(_ value: T?) {
    lock.lock()
    guard !done else { return lock.unlock() }
    done = true
    let continuation = self.continuation
    let tasks = self.tasks
    self.continuation = nil
    self.tasks = []
    lock.unlock()
    tasks.forEach { $0.cancel() }
    continuation?.resume(returning: value)
  }
}
