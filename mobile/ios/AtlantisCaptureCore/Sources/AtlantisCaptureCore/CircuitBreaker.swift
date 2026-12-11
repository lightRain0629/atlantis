import Foundation

/// Marks the server down after repeated connection failures or 5xx answers,
/// so the next capture queues at once instead of waiting for a timeout.
/// Two failures in a row open it for 60 s; each failure after it reopens
/// doubles that, up to 10 minutes. A success closes it and starts over.
/// The Dart `CaptureCircuitBreaker` behaves the same.
public struct CircuitBreaker: Codable, Equatable {
  public static let failureThreshold = 2
  public static let baseDelay: TimeInterval = 60
  public static let maxDelay: TimeInterval = 600

  public private(set) var failures = 0
  /// Times it opened since the last success.
  public private(set) var trips = 0
  public private(set) var openUntil: Date?

  public init() {}

  public func isOpen(now: Date = Date()) -> Bool {
    guard let openUntil else { return false }
    return now < openUntil
  }

  public mutating func recordSuccess() {
    self = CircuitBreaker()
  }

  public mutating func recordFailure(now: Date = Date()) {
    failures += 1
    // After it has opened once, the next failure (the trial request) reopens it.
    guard failures >= Self.failureThreshold || trips > 0 else { return }
    let delay = min(Self.baseDelay * pow(2, Double(trips)), Self.maxDelay)
    trips += 1
    failures = 0
    openUntil = now.addingTimeInterval(delay)
  }
}
