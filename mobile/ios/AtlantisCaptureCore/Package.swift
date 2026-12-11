// swift-tools-version:5.9
// The phone-side capture ladder's pure logic (tier 0 parser, tier 1 resolver,
// route decision, circuit breaker, outbox), tested here with `swift test`. The
// Runner target compiles the same source files into the app (see
// docs/personal/ai-routing.md). `capture-fm-bench` runs the capture cases
// through Apple Foundation Models on a Mac with Apple Intelligence.
import PackageDescription

let package = Package(
  name: "AtlantisCaptureCore",
  platforms: [.iOS(.v15), .macOS(.v12)],
  products: [
    .library(name: "AtlantisCaptureCore", targets: ["AtlantisCaptureCore"]),
  ],
  targets: [
    .target(name: "AtlantisCaptureCore"),
    .executableTarget(name: "capture-fm-bench", dependencies: ["AtlantisCaptureCore"]),
    .testTarget(name: "AtlantisCaptureCoreTests", dependencies: ["AtlantisCaptureCore"]),
  ]
)
