#if canImport(FoundationModels)
import Foundation
import FoundationModels

/// Tier 1's model: Apple's on-device Foundation Model, with guided
/// generation into a schema built from the parse context, so account,
/// category, person and currency values can only be the family's own.
/// Each parse uses a fresh session; `prewarm` loads one ahead of time.
@available(iOS 26.0, macOS 26.0, *)
public final class AppleFoundationLanguageModel: CaptureLanguageModel, @unchecked Sendable {
  public static let shared = AppleFoundationLanguageModel()

  private let lock = NSLock()
  private var warm: (instructions: String, session: LanguageModelSession)?

  public init() {}

  public var isAvailable: Bool {
    if case .available = SystemLanguageModel.default.availability { return true }
    return false
  }

  /// Why it can't run, for the log ("deviceNotEligible", "appleIntelligenceNotEnabled", "modelNotReady").
  public var unavailableReason: String? {
    if case .unavailable(let reason) = SystemLanguageModel.default.availability { return "\(reason)" }
    return nil
  }

  /// Languages the model isn't listed for that the capture bench measured
  /// as good enough: Russian got 6 of 7 cases right, with nothing wrong sent
  /// at or above the auto threshold (docs/personal/ai-routing.md).
  public static let measuredLanguages: Set<String> = ["ru"]

  public func supports(language: String) -> Bool {
    Self.measuredLanguages.contains(language)
      || SystemLanguageModel.default.supportedLanguages.contains { $0.languageCode?.identifier == language }
  }

  public func prewarm(instructions: String) {
    guard isAvailable else { return }
    let session = LanguageModelSession(instructions: instructions)
    session.prewarm()
    lock.lock()
    warm = (instructions, session)
    lock.unlock()
  }

  public func draft(instructions: String, prompt: String, schema: ModelSchema) async throws -> ModelReply {
    let session = takeWarmSession(for: instructions) ?? LanguageModelSession(instructions: instructions)
    let response = try await session.respond(
      to: prompt,
      schema: try Self.generationSchema(schema),
      includeSchemaInPrompt: true,
      options: GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 400)
    )
    return ModelReply.decode(Self.json(response.content))
  }

  private func takeWarmSession(for instructions: String) -> LanguageModelSession? {
    lock.lock()
    defer { lock.unlock() }
    guard let warm, warm.instructions == instructions else { return nil }
    self.warm = nil
    return warm.session
  }

  /// `{"operations": [Operation]}` with every name field limited to `schema`.
  static func generationSchema(_ schema: ModelSchema) throws -> GenerationSchema {
    let text = DynamicGenerationSchema(type: String.self)
    let number = DynamicGenerationSchema(type: Double.self)
    func choice(_ name: String, _ values: [String]) -> DynamicGenerationSchema {
      DynamicGenerationSchema(name: name, anyOf: values)
    }

    var properties: [DynamicGenerationSchema.Property] = [
      .init(name: "kind", schema: choice("Kind", ModelSchema.kinds)),
      .init(name: "amount", description: "The amount as said, a positive number", schema: number),
      .init(name: "currency", schema: choice("Currency", schema.currencies), isOptional: true),
      .init(name: "account", description: "Where the money left or arrived", schema: choice("Account", schema.accounts), isOptional: true),
      .init(name: "to_account", description: "Transfers and exchanges: where it went", schema: choice("ToAccount", schema.accounts), isOptional: true),
    ]
    if !schema.categories.isEmpty {
      properties.append(.init(name: "category", schema: choice("Category", schema.categories), isOptional: true))
    }
    properties += [
      .init(name: "contact", description: "Debt kinds only", schema: choice("Contact", schema.people), isOptional: true),
      .init(name: "new_contact", description: "The name from the note, when contact is \(ModelSchema.newPerson)", schema: text, isOptional: true),
      .init(name: "rate", description: "Exchanges: only when a rate was said", schema: number, isOptional: true),
      .init(name: "to_amount", description: "Exchanges: the amount received, when said", schema: number, isOptional: true),
      .init(name: "name", description: "A short English label", schema: text, isOptional: true),
    ]
    let operation = DynamicGenerationSchema(name: "Operation", properties: properties)
    let root = DynamicGenerationSchema(name: "Reply", properties: [
      .init(name: "operations", schema: DynamicGenerationSchema(arrayOf: operation, minimumElements: 1, maximumElements: ModelSchema.maxOperations)),
    ])
    return try GenerationSchema(root: root, dependencies: [])
  }

  /// Generated content as Foundation JSON, for `ModelReply.decode`.
  static func json(_ content: GeneratedContent) -> Any {
    switch content.kind {
    case .null: return NSNull()
    case .bool(let value): return value
    case .number(let value): return value
    case .string(let value): return value
    case .array(let items): return items.map(json)
    case .structure(let properties, _): return properties.mapValues(json)
    @unknown default: return NSNull()
    }
  }
}
#endif
