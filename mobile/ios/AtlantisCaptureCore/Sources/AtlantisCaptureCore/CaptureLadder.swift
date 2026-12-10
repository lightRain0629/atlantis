import Foundation

/// Where one capture goes (docs/personal/ai-routing.md, "Choosing the tier").
public enum CaptureRoute: Equatable {
  /// Send the phone's operations; the server only validates them.
  case device(DeviceParseResult)
  /// Send the text for the server's LLM (tier 3). `fallback` is the best
  /// on-device result below the threshold, used if the server can't parse.
  case server(fallback: DeviceParseResult?)
  /// Keep it in the outbox (tier 4), with the phone's operations when they
  /// were good enough to send.
  case queue(DeviceParseResult?)
}

/// What the on-device tiers made of one sentence.
public struct LadderResult: Equatable {
  /// The first result at or above the auto threshold.
  public let usable: DeviceParseResult?
  /// The best result below it, when there's no usable one.
  public let fallback: DeviceParseResult?
  /// What each tier asked answered and how long it took
  /// (`device:rules 0.70 0ms`, `device:apple_fm - 2100ms`), for the log.
  public let trail: [String]

  public init(usable: DeviceParseResult?, fallback: DeviceParseResult?, trail: [String] = []) {
    self.usable = usable
    self.fallback = fallback
    self.trail = trail
  }
}

/// The phone side of the parse ladder: asks each on-device tier in order,
/// then picks the route.
public struct CaptureLadder {
  /// The confidence a device result needs to be sent instead of the text.
  public static let autoThreshold = 0.85

  public let tiers: [CaptureDeviceTier]

  public init(tiers: [CaptureDeviceTier] = [RulesTier()]) {
    self.tiers = tiers
  }

  /// Asks the tiers in order until one is sure enough. Below the threshold
  /// the most confident result is kept (the earlier tier on a tie).
  public func run(for text: String, context: CaptureContext?, today: String) async -> LadderResult {
    guard let context else { return LadderResult(usable: nil, fallback: nil, trail: ["no context"]) }
    var fallback: DeviceParseResult?
    var trail: [String] = []
    for tier in tiers {
      let started = Date()
      let result = await tier.parse(text, context: context, today: today)
      let millis = Int(Date().timeIntervalSince(started) * 1000)
      trail.append("\(tier.parser) \(result.map { String(format: "%.2f", $0.confidence) } ?? "-") \(millis)ms")
      guard let result, !result.operations.isEmpty else { continue }
      if Self.usable(result) { return LadderResult(usable: result, fallback: nil, trail: trail) }
      if result.confidence > (fallback?.confidence ?? -1) { fallback = result }
    }
    return LadderResult(usable: nil, fallback: fallback, trail: trail)
  }

  /// The first tier result that is good enough to send, or nil.
  public func deviceResult(for text: String, context: CaptureContext?, today: String) async -> DeviceParseResult? {
    await run(for: text, context: context, today: today).usable
  }

  /// `reachable`: online and the server not marked down by the breaker.
  public static func route(_ result: LadderResult, reachable: Bool) -> CaptureRoute {
    if reachable, let usable = result.usable { return .device(usable) }
    if reachable { return .server(fallback: result.fallback) }
    return .queue(result.usable)
  }

  /// The same, for a single device result.
  public static func route(device: DeviceParseResult?, reachable: Bool) -> CaptureRoute {
    let ladder = device.map { usable($0) ? LadderResult(usable: $0, fallback: nil) : LadderResult(usable: nil, fallback: $0) }
    return route(ladder ?? LadderResult(usable: nil, fallback: nil), reachable: reachable)
  }

  static func usable(_ result: DeviceParseResult) -> Bool {
    !result.operations.isEmpty && result.confidence >= autoThreshold
  }
}

/// "On-device result below 0.85 and online: also send the text to the server
/// and keep the better result." The server's parse wins whenever it produced
/// something (operations or a question); the phone's operations are used
/// only when the server couldn't parse at all.
public enum ServerReplyCheck {
  public enum Action: Equatable {
    /// Keep the server's capture.
    case keep
    /// The capture `failed` (parse error, family key failure, daily quota):
    /// send the same `client_ref` again with the phone's operations, which
    /// the server validates without parsing.
    case resendWithDevice(DeviceParseResult)
    /// A draft with no operations (the server has no AI): put the phone's
    /// operations on it with `PATCH /captures/:id`.
    case patchWithDevice(DeviceParseResult)
  }

  public static func action(status: String, operationCount: Int, fallback: DeviceParseResult?) -> Action {
    guard let fallback, !fallback.operations.isEmpty else { return .keep }
    switch status {
    case "failed":
      return .resendWithDevice(fallback)
    case "draft" where operationCount == 0:
      return .patchWithDevice(fallback)
    default:
      return .keep
    }
  }
}

/// `YYYY-MM-DD` of `date` on the phone's calendar.
public func captureDay(_ date: Date = Date(), timeZone: TimeZone = .current) -> String {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = timeZone
  let c = calendar.dateComponents([.year, .month, .day], from: date)
  return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
}
