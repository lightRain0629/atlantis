import Foundation

/// Runs a request with a connect timeout and an overall budget.
///
/// URLSession only has an idle timeout, and the server sends nothing while
/// its parser runs, so it can't tell "can't connect" from "still parsing".
/// A request with a body counts as connected once URLSession reports body
/// bytes sent, which happens right after the connection is up; without that
/// by `connectTimeout`, it's cancelled. Every request also stops at `budget`.
/// Both end as `URLError(.timedOut)`.
public enum FailFastTransport {
  public static func data(
    for request: URLRequest,
    session: URLSession,
    connectTimeout: TimeInterval,
    budget: TimeInterval
  ) async throws -> (Data, URLResponse) {
    let probe = ConnectProbe()
    let needsProbe = request.httpBody != nil
    return try await withThrowingTaskGroup(of: (Data, URLResponse)?.self) { group in
      group.addTask {
        try await session.data(for: request, delegate: probe)
      }
      group.addTask {
        if needsProbe && connectTimeout < budget {
          try await Task.sleep(nanoseconds: nanoseconds(connectTimeout))
          if !probe.connected { throw URLError(.timedOut) }
          try await Task.sleep(nanoseconds: nanoseconds(budget - connectTimeout))
        } else {
          try await Task.sleep(nanoseconds: nanoseconds(budget))
        }
        throw URLError(.timedOut)
      }
      defer { group.cancelAll() }
      guard let result = try await group.next(), let value = result else { throw URLError(.timedOut) }
      return value
    }
  }

  private static func nanoseconds(_ seconds: TimeInterval) -> UInt64 {
    UInt64(max(0, seconds) * 1_000_000_000)
  }

  private final class ConnectProbe: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var sent = false

    var connected: Bool {
      lock.lock()
      defer { lock.unlock() }
      return sent
    }

    func urlSession(
      _ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
      totalBytesSent: Int64, totalBytesExpectedToSend: Int64
    ) {
      lock.lock()
      sent = true
      lock.unlock()
    }
  }
}
