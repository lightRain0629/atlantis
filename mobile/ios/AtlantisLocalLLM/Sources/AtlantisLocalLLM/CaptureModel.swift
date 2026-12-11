import Foundation
import llama

/// Tier 2 of the parse ladder: a small GGUF model run through llama.cpp that
/// turns one sentence into capture operations, with grammar-constrained output.
///
/// Not thread-safe: use one instance from one queue (or wrap it in an actor).
/// The system prompt and parse context are kept in the KV cache between calls,
/// so only the first parse for a context pays for the long prompt.
public final class CaptureModel: @unchecked Sendable {
  public struct Options: Sendable {
    public var contextLength: UInt32 = 4096
    public var batchSize: UInt32 = 1024
    public var gpuLayers: Int32 = -1
    public var maxNewTokens: Int = 400
    public var threads: Int32 = Int32(max(1, min(6, ProcessInfo.processInfo.activeProcessorCount - 2)))
    /// Where the KV state of the system prompt + context is saved, so a fresh
    /// process (a Siri intent) loads it instead of re-reading the long prompt.
    public var prefixCacheDirectory: URL?
    public init() {}
  }

  public struct Stats: Sendable, Codable {
    public var promptTokens: Int = 0
    public var reusedPromptTokens: Int = 0
    public var promptMillis: Double = 0
    public var generatedTokens: Int = 0
    public var generateMillis: Double = 0
    public var totalMillis: Double = 0
    public var prefixFromDisk = false
    public var promptTokensPerSecond: Double { promptMillis > 0 ? Double(promptTokens) / promptMillis * 1000 : 0 }
    public var generateTokensPerSecond: Double { generateMillis > 0 ? Double(generatedTokens) / generateMillis * 1000 : 0 }
  }

  public struct Result: Sendable {
    /// Operations ready for `POST /api/v1/captures` with `parser: "device:local_model"`.
    public let operationsJSON: Data
    public let questions: [Question]
    /// What the model wrote, before names were mapped to ids.
    public let raw: String
    public let stats: Stats

    public var operations: [[String: Any]] {
      (try? JSONSerialization.jsonObject(with: operationsJSON)) as? [[String: Any]] ?? []
    }
  }

  public struct Question: Sendable, Codable {
    public let text: String
    public let options: [String]
  }

  public enum Failure: Error, CustomStringConvertible {
    case modelLoad(String)
    case context
    case grammar
    case tokenize
    case decode(Int32)
    case output(String)

    public var description: String {
      switch self {
      case .modelLoad(let path): "could not load the model at \(path)"
      case .context: "could not create a llama context"
      case .grammar: "the capture grammar did not parse"
      case .tokenize: "tokenization failed"
      case .decode(let code): "llama_process failed with \(code)"
      case .output(let raw): "the model output did not decode: \(raw.prefix(200))"
      }
    }
  }

  public let loadMillis: Double
  public let modelPath: String
  private let options: Options
  private let model: OpaquePointer
  private let context: OpaquePointer
  private let vocab: OpaquePointer
  private var cachedPrefix: [llama_token] = []

  public init(modelPath: String, options: Options = Options()) throws {
    let start = DispatchTime.now()
    llama_backend_init()
    llama_log_set({ level, text, _ in
      guard level.rawValue >= GGML_LOG_LEVEL_ERROR.rawValue, let text else { return }
      FileHandle.standardError.write(Data(String(cString: text).utf8))
    }, nil)

    // CPU-only must mean no Metal at all: with only n_gpu_layers = 0, llama.cpp
    // still keeps the KV cache and large ops on the GPU, which is very slow on
    // a Mac and impossible for an iOS app in the background.
    let cpuOnly = options.gpuLayers == 0
    var modelParams = llama_model_default_params()
    modelParams.n_gpu_layers = options.gpuLayers
    // No weight repacking: the official xcframework is built without I8MM, so
    // the repacked Q4_K kernels fall back to scalar code (about 30x slower on
    // the CPU), and repacking copies the weights out of the mmap into dirty
    // memory that counts against the iOS memory limit.
    modelParams.use_extra_bufts = false
    var noDevices: [ggml_backend_dev_t?] = [nil]
    let loaded: OpaquePointer? = noDevices.withUnsafeMutableBufferPointer { devices in
      if cpuOnly { modelParams.devices = devices.baseAddress }
      return llama_model_load_from_file(modelPath, modelParams)
    }
    guard let model = loaded else { throw Failure.modelLoad(modelPath) }

    var contextParams = llama_context_default_params()
    contextParams.n_ctx = options.contextLength
    contextParams.n_batch = options.batchSize
    contextParams.n_ubatch = min(options.batchSize, 512)
    contextParams.n_threads = options.threads
    contextParams.n_threads_batch = options.threads
    contextParams.no_perf = false
    if cpuOnly {
      contextParams.offload_kqv = false
      contextParams.op_offload = false
    }
    guard let context = llama_init_from_model(model, contextParams) else {
      llama_model_free(model)
      throw Failure.context
    }

    self.model = model
    self.context = context
    self.vocab = llama_model_get_vocab(model)
    self.options = options
    self.modelPath = modelPath
    self.loadMillis = Self.millis(since: start)
  }

  deinit {
    llama_free(context)
    llama_model_free(model)
  }

  /// The CPU features and backends this llama.cpp build uses.
  public static var systemInfo: String { String(cString: llama_print_system_info()) }

  /// Bytes of model weights, for choosing whether a device can hold it.
  public var modelBytes: UInt64 { llama_model_size(model) }

  public func parse(text: String, context parseContext: ParseContext) throws -> Result {
    let start = DispatchTime.now()
    var stats = Stats()
    let (prefixText, suffixText) = try render(context: parseContext, text: text)

    let prefix = try tokenize(prefixText, addSpecial: true)
    let suffix = try tokenize(suffixText, addSpecial: false)
    let memory = llama_get_memory(context)

    var reuse = 0
    if cachedPrefix == prefix {
      reuse = prefix.count
      llama_memory_seq_rm(memory, 0, Int32(reuse), -1)
    } else {
      llama_memory_clear(memory, true)
      cachedPrefix = []
    }

    let promptStart = DispatchTime.now()
    if reuse == 0, loadPrefixState(prefix) {
      reuse = prefix.count
      stats.prefixFromDisk = true
    }
    if reuse == 0 {
      try process(prefix, startingAt: 0)
      savePrefixState(prefix)
    }
    cachedPrefix = prefix
    try process(suffix, startingAt: prefix.count)
    llama_synchronize(context)
    stats.promptTokens = (reuse == 0 ? prefix.count : 0) + suffix.count
    stats.reusedPromptTokens = reuse
    stats.promptMillis = Self.millis(since: promptStart)

    guard let grammar = llama_sampler_init_grammar(vocab, CaptureGrammar.build(context: parseContext), "root") else {
      throw Failure.grammar
    }
    let sampler = llama_sampler_chain_init(llama_sampler_chain_default_params())!
    defer { llama_sampler_free(sampler) }
    llama_sampler_chain_add(sampler, grammar)
    llama_sampler_chain_add(sampler, llama_sampler_init_greedy())

    let generateStart = DispatchTime.now()
    var output = [CChar]()
    var position = prefix.count + suffix.count
    for _ in 0..<options.maxNewTokens {
      let token = llama_sampler_sample(sampler, context, -1)
      if llama_vocab_is_eog(vocab, token) { break }
      output.append(contentsOf: piece(token))
      stats.generatedTokens += 1
      if isComplete(output) { break }
      try process([token], startingAt: position)
      position += 1
    }
    stats.generateMillis = Self.millis(since: generateStart)

    let raw = String(decoding: output.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    let (operations, questions) = try CaptureOutput.resolve(raw: raw, context: parseContext, text: text)
    stats.totalMillis = Self.millis(since: start)
    return Result(operationsJSON: operations, questions: questions, raw: raw, stats: stats)
  }

  // MARK: - Prefix state on disk

  private func prefixStateURL(_ prefix: [llama_token]) -> URL? {
    guard let directory = options.prefixCacheDirectory else { return nil }
    // Swift's Hasher is seeded per process, so use FNV-1a over the tokens.
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for token in prefix {
      hash = (hash ^ UInt64(UInt32(bitPattern: token))) &* 0x0000_0100_0000_01b3
    }
    let name = URL(fileURLWithPath: modelPath).deletingPathExtension().lastPathComponent
    return directory.appendingPathComponent("\(name)-\(options.contextLength)-\(String(hash, radix: 16)).kv")
  }

  private func loadPrefixState(_ prefix: [llama_token]) -> Bool {
    guard let url = prefixStateURL(prefix), FileManager.default.fileExists(atPath: url.path) else { return false }
    var tokens = [llama_token](repeating: 0, count: prefix.count + 1)
    var count = 0
    let read = llama_state_seq_load_file(context, url.path, 0, &tokens, tokens.count, &count)
    guard read > 0, count == prefix.count, Array(tokens.prefix(count)) == prefix else {
      llama_memory_clear(llama_get_memory(context), true)
      try? FileManager.default.removeItem(at: url)
      return false
    }
    return true
  }

  private func savePrefixState(_ prefix: [llama_token]) {
    guard let url = prefixStateURL(prefix) else { return }
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    _ = llama_state_seq_save_file(context, url.path, 0, prefix, prefix.count)
  }

  // MARK: - llama.cpp plumbing

  /// The chat-formatted prompt, split before the sentence so the part that
  /// only depends on the context can stay in the KV cache.
  private func render(context: ParseContext, text: String) throws -> (String, String) {
    let system = CapturePrompt.systemPrompt(context: context)
    let user = CapturePrompt.userMessage(context: context, text: CapturePrompt.sentinel)
    var rendered = applyTemplate(system: system, user: user)
    // Qwen-style templates start a thinking block; an empty one means "answer now".
    if let template = llama_model_chat_template(model, nil).map({ String(cString: $0) }),
       template.contains("<think>"), !rendered.hasSuffix("</think>\n\n") {
      rendered += "<think>\n\n</think>\n\n"
    }
    guard let range = rendered.range(of: CapturePrompt.sentinel) else { throw Failure.tokenize }
    return (String(rendered[..<range.lowerBound]), text + String(rendered[range.upperBound...]))
  }

  private func applyTemplate(system: String, user: String) -> String {
    let template = llama_model_chat_template(model, nil)
    return system.withCString { systemPtr in
      user.withCString { userPtr in
        "system".withCString { systemRole in
          "user".withCString { userRole in
            var messages = [
              llama_chat_message(role: systemRole, content: systemPtr),
              llama_chat_message(role: userRole, content: userPtr)
            ]
            var buffer = [CChar](repeating: 0, count: (system.utf8.count + user.utf8.count) * 2 + 512)
            var length = llama_chat_apply_template(template, &messages, messages.count, true, &buffer, Int32(buffer.count))
            if length > buffer.count {
              buffer = [CChar](repeating: 0, count: Int(length) + 1)
              length = llama_chat_apply_template(template, &messages, messages.count, true, &buffer, Int32(buffer.count))
            }
            guard length > 0 else { return "\(system)\n\n\(user)\n\n" }
            return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
          }
        }
      }
    }
  }

  private func tokenize(_ text: String, addSpecial: Bool) throws -> [llama_token] {
    let utf8Count = Int32(text.utf8.count)
    var tokens = [llama_token](repeating: 0, count: Int(utf8Count) + 8)
    var count = llama_tokenize(vocab, text, utf8Count, &tokens, Int32(tokens.count), addSpecial, true)
    if count < 0 {
      tokens = [llama_token](repeating: 0, count: Int(-count))
      count = llama_tokenize(vocab, text, utf8Count, &tokens, Int32(tokens.count), addSpecial, true)
    }
    guard count >= 0 else { throw Failure.tokenize }
    return Array(tokens.prefix(Int(count)))
  }

  /// Decodes tokens at consecutive positions, in batches, with logits only for the last one.
  private func process(_ tokens: [llama_token], startingAt start: Int) throws {
    guard !tokens.isEmpty else { return }
    let batch = llama_batch_ext_init(context)!
    defer { llama_batch_ext_free(batch) }
    let chunk = Int(options.batchSize)
    var offset = 0
    while offset < tokens.count {
      llama_batch_ext_clear(batch)
      let end = min(offset + chunk, tokens.count)
      for index in offset..<end {
        let slot = llama_batch_ext_add_token(batch, 0, tokens[index])
        guard slot >= 0 else { throw Failure.decode(slot) }
        var pos = llama_pos(start + index)
        llama_batch_ext_set_pos(batch, slot, &pos)
        llama_batch_ext_set_output_logits(batch, slot, index == tokens.count - 1)
      }
      let code = llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch)
      guard code == 0 else { throw Failure.decode(code) }
      offset = end
    }
  }

  private func piece(_ token: llama_token) -> [CChar] {
    var buffer = [CChar](repeating: 0, count: 64)
    var length = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
    if length < 0 {
      buffer = [CChar](repeating: 0, count: Int(-length))
      length = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
    }
    return Array(buffer.prefix(Int(max(0, length))))
  }

  /// The grammar ends at the root object's closing brace; stop there instead
  /// of waiting for an end-of-turn token.
  private func isComplete(_ output: [CChar]) -> Bool {
    guard output.last == CChar(UInt8(ascii: "}")) else { return false }
    var depth = 0
    var inString = false
    var escaped = false
    for byte in output.map({ UInt8(bitPattern: $0) }) {
      if inString {
        if escaped { escaped = false } else if byte == UInt8(ascii: "\\") { escaped = true } else if byte == UInt8(ascii: "\"") { inString = false }
        continue
      }
      switch byte {
      case UInt8(ascii: "\""): inString = true
      case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
      case UInt8(ascii: "}"), UInt8(ascii: "]"): depth -= 1
      default: break
      }
    }
    return depth == 0
  }

  private static func millis(since start: DispatchTime) -> Double {
    Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
  }
}
