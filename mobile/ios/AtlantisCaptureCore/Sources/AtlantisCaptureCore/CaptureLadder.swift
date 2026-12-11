import Foundation

/// Where one capture goes (docs/personal/ai-routing.md, "Choosing the tier").
public enum CaptureRoute: Equatable {
  /// Send the phone's operations; the server only validates them.
  case device(DeviceParseResult)
  /// Send the text for the server's LLM (tier 3).
  case server
  /// Keep it in the outbox (tier 4), with the phone's operations when they
  /// were good enough to send.
  case queue(DeviceParseResult?)
}

/// The phone side of the parse ladder: asks each on-device tier in order,
/// then picks the route.
public struct CaptureLadder {
  /// The confidence a device result needs to be sent instead of the text.
  public static let autoThreshold = 0.85

  public let tiers: [CaptureDeviceTier]

  /// Tier 0 only for now; tier 1 goes after it.
  public init(tiers: [CaptureDeviceTier] = [RulesTier()]) {
    self.tiers = tiers
  }

  /// The first tier result that is good enough to send, or nil.
  public func deviceResult(for text: String, context: CaptureContext?, today: String) async -> DeviceParseResult? {
    guard let context else { return nil }
    for tier in tiers {
      if let result = await tier.parse(text, context: context, today: today), Self.usable(result) {
        return result
      }
    }
    return nil
  }

  /// `reachable`: online and the server not marked down by the breaker.
  public static func route(device: DeviceParseResult?, reachable: Bool) -> CaptureRoute {
    let usableDevice = device.flatMap { usable($0) ? $0 : nil }
    if reachable, let usableDevice { return .device(usableDevice) }
    if reachable { return .server }
    return .queue(usableDevice)
  }

  static func usable(_ result: DeviceParseResult) -> Bool {
    !result.operations.isEmpty && result.confidence >= autoThreshold
  }
}

/// `YYYY-MM-DD` of `date` on the phone's calendar.
public func captureDay(_ date: Date = Date(), timeZone: TimeZone = .current) -> String {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = timeZone
  let c = calendar.dateComponents([.year, .month, .day], from: date)
  return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
}
