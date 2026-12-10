import Foundation

/// How one capture request ended, as far as the ladder cares.
public enum CaptureSendOutcome: Equatable {
  /// The server answered with the capture (whatever its status).
  case delivered
  /// No answer: offline, a timeout, a dropped connection or a 5xx. Counts
  /// against the circuit breaker.
  case unreachable
  /// The session is gone (401); retry after the person signs in again.
  case unauthorized
  /// Try later without counting a failure (409 still parsing, 429).
  case busy
  /// The server refused the request itself (another 4xx).
  case rejected
}

/// What sending the outbox does after each item. Shared with the Dart outbox.
public enum OutboxPolicy {
  public enum Step: Equatable {
    /// Remove the item and go on with the next.
    case remove
    /// Keep this updated item and go on with the next.
    case keep(OutboxItem)
    /// Keep this updated item and stop for now.
    case stop(OutboxItem)
  }

  public static func step(after outcome: CaptureSendOutcome, item: OutboxItem, error: String? = nil) -> Step {
    var updated = item
    updated.attempts += 1
    updated.lastError = error
    switch outcome {
    case .delivered:
      return .remove
    case .unreachable, .unauthorized, .busy:
      return .stop(updated)
    case .rejected:
      // Phone operations the server refuses: let it parse the text instead.
      guard item.operations != nil else { return .remove }
      updated.operations = nil
      updated.parser = nil
      return .keep(updated)
    }
  }
}
