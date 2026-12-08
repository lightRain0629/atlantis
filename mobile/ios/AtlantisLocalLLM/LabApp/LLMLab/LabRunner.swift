import AtlantisLocalLLM
import Foundation
import UIKit

/// Runs the capture eval on the phone and writes the same JSON lines as the
/// Mac's capture-eval to Documents/<name>.jsonl (copied back with devicectl).
///
/// Inputs live in Documents, copied with `xcrun devicectl device copy to`:
///   model.gguf, context.json (from GET /api/v1/captures/context)
enum LabRunner {
  struct Case: Decodable { let lang: String; let text: String }

  static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
  static var modelURL: URL { documents.appendingPathComponent("model.gguf") }
  static var contextURL: URL { documents.appendingPathComponent("context.json") }
  static var prefixCache: URL {
    FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("capture-prefix")
  }

  static func environment(label: String) -> [String: Any] {
    [
      "event": "env", "label": label,
      "physical_memory_mb": Double(ProcessInfo.processInfo.physicalMemory) / 1_048_576,
      "available_mb": Double(MemoryProbe.availableBytes()) / 1_048_576,
      "footprint_mb": Double(MemoryProbe.footprintBytes()) / 1_048_576,
      "thermal_state": ProcessInfo.processInfo.thermalState.rawValue,
      "low_power": ProcessInfo.processInfo.isLowPowerModeEnabled,
      "os": ProcessInfo.processInfo.operatingSystemVersionString
    ]
  }

  /// Full eval: load, then every case. `gpuLayers: 0` is the CPU-only path.
  static func runEval(gpuLayers: Int32, usePrefixCache: Bool, tag: String = "", log: (String) -> Void) -> URL {
    let label = (gpuLayers == 0 ? "cpu" : "gpu") + tag
    if tag == "-cold" { try? FileManager.default.removeItem(at: prefixCache) }
    let out = documents.appendingPathComponent("results-\(label).jsonl")
    var lines: [[String: Any]] = [environment(label: label)]
    defer { write(lines, to: out) }

    do {
      let context = try ParseContext.decode(Data(contentsOf: contextURL))
      let casesURL = Bundle.main.url(forResource: "cases", withExtension: "json")!
      let cases = try JSONDecoder().decode([Case].self, from: Data(contentsOf: casesURL))

      var options = CaptureModel.Options()
      options.gpuLayers = gpuLayers
      if usePrefixCache { options.prefixCacheDirectory = prefixCache }
      let before = MemoryProbe.footprintBytes()
      let model = try CaptureModel(modelPath: modelURL.path, options: options)
      let afterLoad = MemoryProbe.footprintBytes()
      var peak = afterLoad
      lines.append([
        "event": "load", "model": "model.gguf (\(label))", "load_ms": model.loadMillis,
        "weights_mb": Double(model.modelBytes) / 1_048_576,
        "footprint_before_mb": Double(before) / 1_048_576, "footprint_after_load_mb": Double(afterLoad) / 1_048_576,
        "available_after_load_mb": Double(MemoryProbe.availableBytes()) / 1_048_576
      ])
      log("loaded in \(Int(model.loadMillis)) ms, footprint \(MemoryProbe.megabytes(afterLoad))")
      write(lines, to: out)

      for item in cases {
        do {
          let result = try model.parse(text: item.text, context: context)
          peak = max(peak, MemoryProbe.footprintBytes())
          lines.append(caseLine(item.lang, item.text, result))
          log("\(Int(result.stats.totalMillis)) ms  \(item.text)")
        } catch {
          lines.append(["event": "case", "lang": item.lang, "text": item.text, "error": "\(error)"])
          log("error \(error)  \(item.text)")
        }
        write(lines, to: out)
      }
      lines.append(["event": "done", "peak_footprint_mb": Double(peak) / 1_048_576,
                    "available_end_mb": Double(MemoryProbe.availableBytes()) / 1_048_576])
    } catch {
      lines.append(["event": "error", "error": "\(error)"])
      log("error \(error)")
    }
    return out
  }

  static func caseLine(_ lang: String, _ text: String, _ result: CaptureModel.Result) -> [String: Any] {
    [
      "event": "case", "lang": lang, "text": text, "raw": result.raw,
      "operations": result.operations, "questions": result.questions.map { ["text": $0.text, "options": $0.options] },
      "prompt_tokens": result.stats.promptTokens, "reused_tokens": result.stats.reusedPromptTokens,
      "prefix_from_disk": result.stats.prefixFromDisk,
      "prompt_ms": result.stats.promptMillis, "generated_tokens": result.stats.generatedTokens,
      "generate_ms": result.stats.generateMillis, "total_ms": result.stats.totalMillis,
      "prompt_tps": result.stats.promptTokensPerSecond, "generate_tps": result.stats.generateTokensPerSecond
    ]
  }

  static func write(_ lines: [[String: Any]], to url: URL) {
    let text = lines.compactMap { line -> String? in
      guard let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
      return String(decoding: data, as: UTF8.self)
    }.joined(separator: "\n") + "\n"
    try? text.write(to: url, atomically: true, encoding: .utf8)
  }

  static func append(_ line: [String: Any], to name: String) {
    let url = documents.appendingPathComponent(name)
    let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    guard let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys, .withoutEscapingSlashes]) else { return }
    try? (existing + String(decoding: data, as: UTF8.self) + "\n").write(to: url, atomically: true, encoding: .utf8)
  }
}
