import AppIntents
import AtlantisLocalLLM
import Foundation
import UIKit

/// Answers the Siri question: can the model load and parse inside an App
/// Intent that runs without the app on screen? Each run appends what it saw
/// (app state, memory headroom, GPU or CPU, timings) to Documents/intent.jsonl.
struct LabParseIntent: AppIntent {
  static let title: LocalizedStringResource = "Parse with the local model"
  static let openAppWhenRun = false

  @Parameter(title: "Sentence", default: "coffee 25 manat")
  var sentence: String

  func perform() async throws -> some IntentResult & ProvidesDialog {
    let state = await MainActor.run { UIApplication.shared.applicationState }
    var line = LabRunner.environment(label: "intent")
    line["app_state"] = state == .active ? "active" : (state == .background ? "background" : "inactive")
    line["sentence"] = sentence

    let start = DispatchTime.now()
    do {
      let context = try ParseContext.decode(Data(contentsOf: LabRunner.contextURL))
      // Background apps may not submit Metal work, so start on the CPU there.
      var options = CaptureModel.Options()
      options.gpuLayers = state == .active ? -1 : 0
      options.prefixCacheDirectory = LabRunner.prefixCache
      line["gpu"] = options.gpuLayers != 0

      let model = try CaptureModel(modelPath: LabRunner.modelURL.path, options: options)
      line["load_ms"] = model.loadMillis
      line["available_after_load_mb"] = Double(MemoryProbe.availableBytes()) / 1_048_576
      let result = try model.parse(text: sentence, context: context)
      line.merge(LabRunner.caseLine("intent", sentence, result)) { _, new in new }
      line["event"] = "intent"
      line["wall_ms"] = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
      line["footprint_end_mb"] = Double(MemoryProbe.footprintBytes()) / 1_048_576
      LabRunner.append(line, to: "intent.jsonl")
      let ms = Int(line["wall_ms"] as? Double ?? 0)
      return .result(dialog: "\(result.operations.count) operations in \(ms) ms: \(result.raw)")
    } catch {
      line["error"] = "\(error)"
      LabRunner.append(line, to: "intent.jsonl")
      return .result(dialog: "Failed: \(error)")
    }
  }
}

struct LabShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(intent: LabParseIntent(), phrases: ["Test the local model in \(.applicationName)"],
                shortTitle: "Local model test", systemImageName: "cpu")
  }
}
