// swift-tools-version:5.9
// The phone-side capture ladder's pure logic (tier 0 parser, route decision,
// circuit breaker, outbox), tested here with `swift test`. The Runner target
// compiles the same source files into the app (see docs/personal/ai-routing.md).
import PackageDescription

let package = Package(
  name: "AtlantisCaptureCore",
  platforms: [.iOS(.v15), .macOS(.v12)],
  products: [
    .library(name: "AtlantisCaptureCore", targets: ["AtlantisCaptureCore"]),
  ],
  targets: [
    .target(name: "AtlantisCaptureCore"),
    .testTarget(name: "AtlantisCaptureCoreTests", dependencies: ["AtlantisCaptureCore"]),
  ]
)
