import Flutter
import Foundation

/// `atlantis/apple_fm`: lets the Flutter quick capture screen use tier 1
/// (`CaptureTiers.appleTier`). Methods:
/// - `availability` → `{available: Bool, reason: String?}`
/// - `prewarm` `{context}` → nil; loads the model ahead of a parse
/// - `parse` `{text, today, context}` → `{parser, confidence, operations}` or nil
/// `context` is the parse context JSON the app cached. On a phone without
/// the model every call answers "unavailable" (nil), and the Dart ladder
/// skips the tier.
enum AppleFMChannel {
  static let name = "atlantis/apple_fm"

  static func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: name, binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard #available(iOS 16.0, *) else {
        result(call.method == "availability" ? ["available": false, "reason": "os"] : nil)
        return
      }
      let arguments = call.arguments as? [String: Any] ?? [:]
      switch call.method {
      case "availability":
        result(CaptureTiers.availability())
      case "prewarm":
        CaptureTiers.prewarm(context: context(arguments["context"]))
        result(nil)
      case "parse":
        guard let tier = CaptureTiers.appleTier,
              let text = arguments["text"] as? String,
              let context = context(arguments["context"]) else {
          result(nil)
          return
        }
        let today = arguments["today"] as? String ?? captureDay()
        Task {
          let parsed = await tier.parse(text, context: context, today: today)
          let answer: [String: Any]? = parsed.map { parsed in
            ["parser": parsed.parser, "confidence": parsed.confidence, "operations": parsed.operations.map(\.jsonObject)]
          }
          DispatchQueue.main.async { result(answer) }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private static func context(_ json: Any?) -> CaptureContext? {
    guard let json, JSONSerialization.isValidJSONObject(json),
          let data = try? JSONSerialization.data(withJSONObject: json) else { return nil }
    return try? JSONDecoder().decode(CaptureContext.self, from: data)
  }
}
