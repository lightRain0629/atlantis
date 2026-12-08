// swift-tools-version: 6.0
import Foundation
import PackageDescription

// llama.cpp's official Apple build (iOS devices and macOS; no simulator slice).
// A local copy at Frameworks/llama.xcframework (gitignored) wins, which saves
// re-downloading 77 MB on a slow connection.
let llamaRelease = "b13056"
let llamaChecksum = "01a20dee49f26a06fd6a7b3579b2371cc42cd4cec0ac8ccef2ab31aa67dd9108"
let localFramework = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
  .appendingPathComponent("Frameworks/llama.xcframework").path

let llama: Target = FileManager.default.fileExists(atPath: localFramework)
  ? .binaryTarget(name: "llama", path: "Frameworks/llama.xcframework")
  : .binaryTarget(
    name: "llama",
    url: "https://github.com/ggml-org/llama.cpp/releases/download/\(llamaRelease)/llama-\(llamaRelease)-xcframework.zip",
    checksum: llamaChecksum
  )

let package = Package(
  name: "AtlantisLocalLLM",
  platforms: [.iOS(.v17), .macOS(.v14)],
  products: [
    .library(name: "AtlantisLocalLLM", targets: ["AtlantisLocalLLM"])
  ],
  targets: [
    llama,
    .target(
      name: "AtlantisLocalLLM",
      dependencies: ["llama"],
      resources: [.copy("Resources/capture_system_prompt.txt")]
    ),
    .executableTarget(name: "capture-eval", dependencies: ["AtlantisLocalLLM"]),
    .testTarget(name: "AtlantisLocalLLMTests", dependencies: ["AtlantisLocalLLM"])
  ],
  swiftLanguageModes: [.v5]
)
