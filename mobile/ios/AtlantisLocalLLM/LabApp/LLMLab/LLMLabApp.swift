import AtlantisLocalLLM
import SwiftUI

/// A throwaway test bench for the on-device capture model (bundle id
/// dev.umyt.atlantis.llmlab), so the real Atlantis app is never overwritten.
/// Launch arguments: --run-eval runs the GPU, then the CPU eval on start.
@main
struct LLMLabApp: App {
  var body: some Scene {
    WindowGroup { LabView() }
  }
}

struct LabView: View {
  @State private var log: [String] = []
  @State private var running = false

  var body: some View {
    NavigationStack {
      List {
        Section {
          Button("Run eval (GPU)") { run(gpu: true) }.disabled(running)
          Button("Run eval (CPU only)") { run(gpu: false) }.disabled(running)
        } footer: {
          Text("Needs Documents/model.gguf and Documents/context.json. Results go to Documents/results-*.jsonl.")
        }
        Section("Log") {
          ForEach(Array(log.enumerated()), id: \.offset) { Text($0.element).font(.caption.monospaced()) }
        }
      }
      .navigationTitle("LLM Lab")
    }
    .onAppear {
      log.append("RAM \(MemoryProbe.megabytes(ProcessInfo.processInfo.physicalMemory)), headroom \(MemoryProbe.megabytes(MemoryProbe.availableBytes()))")
      if CommandLine.arguments.contains("--run-eval") { run(gpu: true, thenCPU: true) }
    }
  }

  private func run(gpu: Bool, thenCPU: Bool = false) {
    running = true
    Task.detached(priority: .userInitiated) {
      let say: (String) -> Void = { line in Task { @MainActor in log.append(line) } }
      let out = LabRunner.runEval(gpuLayers: gpu ? -1 : 0, usePrefixCache: false, log: say)
      say("wrote \(out.lastPathComponent)")
      if thenCPU {
        let cpu = LabRunner.runEval(gpuLayers: 0, usePrefixCache: true, tag: "-cold", log: say)
        say("wrote \(cpu.lastPathComponent)")
        // A second CPU pass starts from the saved prefix state, like a fresh Siri process would.
        let cached = LabRunner.runEval(gpuLayers: 0, usePrefixCache: true, tag: "-diskprefix", log: say)
        say("wrote \(cached.lastPathComponent) (prefix from disk)")
      }
      await MainActor.run { running = false }
    }
  }
}
