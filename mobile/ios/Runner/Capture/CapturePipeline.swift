import Foundation
import Network

/// The ladder's shared files, in the app group container so Siri, the
/// widgets and the app see one outbox and one parse context.
enum CaptureEnvironment {
  static let store: CaptureStore = {
    let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AtlantisSession.appGroup)
      ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    return CaptureStore(directory: container.appendingPathComponent("Library/Application Support/Capture", isDirectory: true))
  }()
}

/// Sends one capture down the parse ladder (docs/personal/ai-routing.md):
/// a device tier's sure result on the cached context, else the server's LLM,
/// else the outbox. When the server parses, the best device result below the
/// threshold is kept and used if the server can't parse at all.
@available(iOS 16.0, *)
enum CapturePipeline {
  enum Result {
    case sent(CaptureClient.Capture)
    /// In the outbox; it's sent later with the same client_ref.
    case queued
  }

  static func submit(
    text: String,
    source: String,
    client: CaptureClient,
    store: CaptureStore = CaptureEnvironment.store,
    ladder: CaptureLadder = CaptureTiers.ladder()
  ) async throws -> Result {
    let outcome = await ladder.run(for: text, context: store.cachedContext()?.context, today: captureDay())
    let reachable = await NetworkStatus.isOnline() && !store.breaker().isOpen()
    let route = CaptureLadder.route(outcome, reachable: reachable)
    let trail = outcome.trail.joined(separator: ", ")
    CaptureTiers.log.info("capture ladder: \(trail, privacy: .public) -> \(route.name, privacy: .public)")

    var item = OutboxItem(
      clientRef: UUID().uuidString,
      text: text,
      source: source,
      locale: Locale.current.language.languageCode?.identifier ?? "en"
    )
    var fallback: DeviceParseResult?
    switch route {
    case .queue(let device):
      item.operations = device?.operations
      item.parser = device?.parser
      store.enqueue(item)
      return .queued
    case .device(let device):
      item.operations = device.operations
      item.parser = device.parser
    case .server(let best):
      fallback = best
    }

    do {
      let capture = try await client.create(item)
      store.updateBreaker { $0.recordSuccess() }
      return .sent(await keepBetter(capture, item: item, fallback: fallback, client: client))
    } catch let failure as CaptureClient.Failure {
      switch failure.outcome {
      case .unreachable:
        store.updateBreaker { $0.recordFailure() }
        store.enqueue(item)
        return .queued
      case .unauthorized:
        store.enqueue(item)
        throw CaptureClient.Failure.sessionExpiredQueued
      default:
        throw failure
      }
    }
  }

  /// The server's capture, unless it couldn't parse and the phone has
  /// operations of its own (`ServerReplyCheck`). Any error keeps the server's.
  private static func keepBetter(
    _ capture: CaptureClient.Capture, item: OutboxItem, fallback: DeviceParseResult?, client: CaptureClient
  ) async -> CaptureClient.Capture {
    switch ServerReplyCheck.action(status: capture.status, operationCount: capture.operations.count, fallback: fallback) {
    case .keep:
      return capture
    case .resendWithDevice(let device):
      let code = capture.error?.code ?? "-"
      CaptureTiers.log.info("server couldn't parse (\(code, privacy: .public)); sending \(device.parser, privacy: .public) operations")
      var retry = item
      retry.operations = device.operations
      retry.parser = device.parser
      return (try? await client.create(retry)) ?? capture
    case .patchWithDevice(let device):
      CaptureTiers.log.info("server draft is empty; adding \(device.parser, privacy: .public) operations")
      return (try? await client.update(capture.id, operations: device.operations)) ?? capture
    }
  }
}

private extension CaptureRoute {
  var name: String {
    switch self {
    case .device(let result): return "send \(result.parser) \(result.confidence)"
    case .server(let fallback): return "server" + (fallback.map { " (fallback \($0.parser) \($0.confidence))" } ?? "")
    case .queue(let result): return "queue" + (result.map { " with \($0.parser)" } ?? "")
    }
  }
}

/// Refreshes the parse context and sends the outbox in order. Runs when the
/// app becomes active and after a Siri capture reached the server. A queued
/// capture the server returns as a draft stays a draft for the person to
/// confirm in the app; nothing here confirms on its own.
@available(iOS 16.0, *)
actor CaptureSync {
  static let shared = CaptureSync()

  private var running = false

  /// Fire and forget, off the caller's task.
  nonisolated static func runInBackground() {
    Task.detached(priority: .utility) { await shared.run() }
  }

  func run(store: CaptureStore = CaptureEnvironment.store) async {
    guard !running, let client = try? CaptureClient() else { return }
    running = true
    defer { running = false }

    await refreshContext(client: client, store: store)
    await flush(client: client, store: store)
  }

  private func refreshContext(client: CaptureClient, store: CaptureStore) async {
    let cached = store.cachedContext()
    do {
      guard let fresh = try await client.context(etag: cached?.etag) else { return }
      store.saveContext(CachedCaptureContext(etag: fresh.etag, context: fresh.context))
      store.updateBreaker { $0.recordSuccess() }
    } catch let failure as CaptureClient.Failure where failure.outcome == .unreachable {
      store.updateBreaker { $0.recordFailure() }
    } catch {
      // Keep the cached copy.
    }
  }

  private func flush(client: CaptureClient, store: CaptureStore) async {
    for item in store.outbox() {
      if store.breaker().isOpen() { return }
      let outcome: CaptureSendOutcome
      var message: String?
      do {
        _ = try await client.create(item)
        outcome = .delivered
      } catch let failure as CaptureClient.Failure {
        outcome = failure.outcome
        message = String(describing: failure)
      } catch {
        return
      }
      if outcome == .delivered { store.updateBreaker { $0.recordSuccess() } }
      if outcome == .unreachable { store.updateBreaker { $0.recordFailure() } }

      switch OutboxPolicy.step(after: outcome, item: item, error: message) {
      case .remove:
        store.removeFromOutbox(clientRef: item.clientRef)
      case .keep(let updated):
        store.enqueue(updated)
      case .stop(let updated):
        store.enqueue(updated)
        return
      }
    }
  }
}

/// Whether the phone has a network path right now. Unknown counts as online,
/// so a capture still tries the server (and fails fast if it can't).
enum NetworkStatus {
  static func isOnline(timeout: TimeInterval = 0.3) async -> Bool {
    await withCheckedContinuation { continuation in
      let answer = Answer(monitor: NWPathMonitor(), continuation: continuation)
      answer.monitor.pathUpdateHandler = { answer.give($0.status == .satisfied) }
      answer.monitor.start(queue: .global(qos: .userInitiated))
      DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { answer.give(true) }
    }
  }

  /// Resumes the continuation once, from whichever comes first.
  private final class Answer: @unchecked Sendable {
    let monitor: NWPathMonitor
    private let continuation: CheckedContinuation<Bool, Never>
    private let lock = NSLock()
    private var given = false

    init(monitor: NWPathMonitor, continuation: CheckedContinuation<Bool, Never>) {
      self.monitor = monitor
      self.continuation = continuation
    }

    func give(_ online: Bool) {
      lock.lock()
      defer { lock.unlock() }
      guard !given else { return }
      given = true
      monitor.cancel()
      continuation.resume(returning: online)
    }
  }
}
