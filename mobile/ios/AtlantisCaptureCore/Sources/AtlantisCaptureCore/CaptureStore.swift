import Foundation

/// A capture waiting in the outbox (tier 4). Sending it again is safe:
/// create is idempotent on `clientRef`.
public struct OutboxItem: Codable, Equatable {
  public let clientRef: String
  public let text: String
  public let source: String
  public let mode: String
  public let locale: String?
  /// The phone's operations, when a device tier was sure enough.
  public var operations: [DeviceOperation]?
  public var parser: String?
  public let createdAt: Date
  public var attempts: Int
  public var lastError: String?

  public init(
    clientRef: String, text: String, source: String, mode: String = "auto", locale: String? = nil,
    device: DeviceParseResult? = nil, createdAt: Date = Date(), attempts: Int = 0, lastError: String? = nil
  ) {
    self.clientRef = clientRef
    self.text = text
    self.source = source
    self.mode = mode
    self.locale = locale
    operations = device?.operations
    parser = device?.parser
    self.createdAt = createdAt
    self.attempts = attempts
    self.lastError = lastError
  }

  enum CodingKeys: String, CodingKey {
    case text, source, mode, locale, operations, parser, attempts
    case clientRef = "client_ref"
    case createdAt = "created_at"
    case lastError = "last_error"
  }

  /// The `POST /api/v1/captures` body.
  public var requestBody: [String: Any] {
    var body: [String: Any] = ["text": text, "source": source, "mode": mode, "client_ref": clientRef]
    body["locale"] = locale
    if let operations, let parser, !operations.isEmpty {
      body["operations"] = operations.map(\.jsonObject)
      body["parser"] = parser
    }
    return body
  }
}

/// The parse context as last fetched, with the ETag to revalidate it.
public struct CachedCaptureContext: Codable, Equatable {
  public let etag: String?
  public let fetchedAt: Date
  public let context: CaptureContext

  public init(etag: String?, fetchedAt: Date = Date(), context: CaptureContext) {
    self.etag = etag
    self.fetchedAt = fetchedAt
    self.context = context
  }
}

/// The ladder's files (outbox, context cache, breaker) in one directory.
/// The app passes its app group container, so Siri, the widgets and the app
/// share one copy. Each call reads or writes the whole file under a lock.
public final class CaptureStore {
  private let directory: URL
  private let lock = NSLock()

  public init(directory: URL) {
    self.directory = directory
  }

  private var outboxURL: URL { directory.appendingPathComponent("capture-outbox.json") }
  private var contextURL: URL { directory.appendingPathComponent("capture-context.json") }
  private var breakerURL: URL { directory.appendingPathComponent("capture-breaker.json") }

  // MARK: Outbox

  public func outbox() -> [OutboxItem] {
    locked { read([OutboxItem].self, from: outboxURL) ?? [] }
  }

  /// Adds the item at the end, or replaces the one with its client_ref.
  public func enqueue(_ item: OutboxItem) {
    locked {
      var items = read([OutboxItem].self, from: outboxURL) ?? []
      if let index = items.firstIndex(where: { $0.clientRef == item.clientRef }) {
        items[index] = item
      } else {
        items.append(item)
      }
      write(items, to: outboxURL)
    }
  }

  public func removeFromOutbox(clientRef: String) {
    locked {
      let items = (read([OutboxItem].self, from: outboxURL) ?? []).filter { $0.clientRef != clientRef }
      write(items, to: outboxURL)
    }
  }

  // MARK: Context

  public func cachedContext() -> CachedCaptureContext? {
    locked { read(CachedCaptureContext.self, from: contextURL) }
  }

  public func saveContext(_ cached: CachedCaptureContext) {
    locked { write(cached, to: contextURL) }
  }

  // MARK: Breaker

  public func breaker() -> CircuitBreaker {
    locked { read(CircuitBreaker.self, from: breakerURL) ?? CircuitBreaker() }
  }

  /// Reads, changes and saves the breaker in one step.
  public func updateBreaker(_ change: (inout CircuitBreaker) -> Void) {
    locked {
      var breaker = read(CircuitBreaker.self, from: breakerURL) ?? CircuitBreaker()
      change(&breaker)
      write(breaker, to: breakerURL)
    }
  }

  /// Forgets everything (sign-out).
  public func clear() {
    locked {
      for url in [outboxURL, contextURL, breakerURL] { try? FileManager.default.removeItem(at: url) }
    }
  }

  // MARK: Files

  private func locked<T>(_ body: () -> T) -> T {
    lock.lock()
    defer { lock.unlock() }
    return body()
  }

  private func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try? decoder.decode(type, from: data)
  }

  private func write<T: Encodable>(_ value: T, to url: URL) {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    guard let data = try? encoder.encode(value) else { return }
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }
}
