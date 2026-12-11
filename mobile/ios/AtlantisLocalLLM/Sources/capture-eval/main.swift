import AtlantisLocalLLM
import Foundation

// capture-eval MODEL.gguf CONTEXT.json CASES.json
// Prints one JSON line per case (for Eval/score.py) and a summary on stderr.

let args = CommandLine.arguments
guard args.count >= 4 else {
  FileHandle.standardError.write(Data("usage: capture-eval MODEL.gguf CONTEXT.json CASES.json\n".utf8))
  exit(2)
}

struct Case: Decodable { let lang: String; let text: String }

let context = try ParseContext.decode(Data(contentsOf: URL(fileURLWithPath: args[2])))
let cases = try JSONDecoder().decode([Case].self, from: Data(contentsOf: URL(fileURLWithPath: args[3])))

// CAPTURE_GPU_LAYERS=0 runs on the CPU only (what a background Siri launch gets);
// CAPTURE_PREFIX_CACHE=DIR saves and reuses the prompt prefix's KV state.
var options = CaptureModel.Options()
let env = ProcessInfo.processInfo.environment
if let layers = env["CAPTURE_GPU_LAYERS"].flatMap(Int32.init) { options.gpuLayers = layers }
if let dir = env["CAPTURE_PREFIX_CACHE"] { options.prefixCacheDirectory = URL(fileURLWithPath: dir) }

func emit(_ object: [String: Any]) {
  let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
  print(String(decoding: data, as: UTF8.self))
}

// The model must be freed before exit, or ggml's Metal teardown asserts.
func run() throws {
  let before = MemoryProbe.footprintBytes()
  let model = try CaptureModel(modelPath: args[1], options: options)
  let afterLoad = MemoryProbe.footprintBytes()
  var peak = afterLoad

  emit(["event": "load", "model": URL(fileURLWithPath: args[1]).lastPathComponent, "load_ms": model.loadMillis,
        "weights_mb": Double(model.modelBytes) / 1_048_576, "system_info": CaptureModel.systemInfo,
        "gpu_layers": Int(options.gpuLayers), "threads": Int(options.threads),
        "footprint_before_mb": Double(before) / 1_048_576, "footprint_after_load_mb": Double(afterLoad) / 1_048_576])

  for item in cases {
    do {
      let result = try model.parse(text: item.text, context: context)
      peak = max(peak, MemoryProbe.footprintBytes())
      emit([
        "event": "case", "lang": item.lang, "text": item.text, "raw": result.raw,
        "operations": result.operations, "questions": result.questions.map { ["text": $0.text, "options": $0.options] },
        "prompt_tokens": result.stats.promptTokens, "reused_tokens": result.stats.reusedPromptTokens,
        "prompt_ms": result.stats.promptMillis, "generated_tokens": result.stats.generatedTokens,
        "generate_ms": result.stats.generateMillis, "total_ms": result.stats.totalMillis,
        "prefix_from_disk": result.stats.prefixFromDisk,
        "prompt_tps": result.stats.promptTokensPerSecond, "generate_tps": result.stats.generateTokensPerSecond
      ])
    } catch {
      emit(["event": "case", "lang": item.lang, "text": item.text, "error": "\(error)"])
    }
  }
  emit(["event": "done", "peak_footprint_mb": Double(peak) / 1_048_576])
}

try run()
