import Foundation
import os

/// The on-device tiers the app uses, in ladder order
/// (docs/personal/ai-routing.md): Siri AI's own fields when it filled them,
/// tier 0 rules, then tier 1 (Apple Foundation Models) where the phone has it.
@available(iOS 16.0, *)
enum CaptureTiers {
  static let log = Logger(subsystem: "dev.umyt.atlantis", category: "capture")

  static func ladder(prefilled: DeviceParseResult? = nil) -> CaptureLadder {
    var tiers: [CaptureDeviceTier] = []
    if let prefilled { tiers.append(PrefilledTier(prefilled)) }
    tiers.append(RulesTier())
    if let apple = appleTier { tiers.append(apple) }
    return CaptureLadder(tiers: tiers)
  }

  /// Tier 1, or nil before iOS 26. Whether the model is ready (Apple
  /// Intelligence on, model downloaded) and speaks the sentence's language is
  /// asked on each parse.
  static var appleTier: ModelTier? {
    #if canImport(FoundationModels)
    if #available(iOS 26.0, *) {
      return ModelTier(model: AppleFoundationLanguageModel.shared)
    }
    #endif
    return nil
  }

  /// Loads the model ahead of a parse (the quick capture screen opening).
  static func prewarm(context: CaptureContext?) {
    #if canImport(FoundationModels)
    if #available(iOS 26.0, *), let context {
      AppleFoundationLanguageModel.shared.prewarm(instructions: ModelPrompt.instructions(context: context))
    }
    #endif
  }

  /// For the Flutter side: whether tier 1 can run, and in which languages.
  static func availability() -> [String: Any] {
    #if canImport(FoundationModels)
    if #available(iOS 26.0, *) {
      let model = AppleFoundationLanguageModel.shared
      var answer: [String: Any] = ["available": model.isAvailable]
      answer["reason"] = model.unavailableReason
      return answer
    }
    #endif
    return ["available": false, "reason": "os"]
  }
}
