import Foundation
import Security

/// Talks to the Sure capture API (docs/personal/capture-api.md) using the
/// session the Flutter app saved: the server URL in UserDefaults
/// (shared_preferences) and the credentials in the Keychain
/// (flutter_secure_storage's default service).
///
/// Requests fail fast, well inside Siri's patience: connecting gives up after
/// 4 seconds and each call has a total budget (`FailFastTransport`), so an
/// unreachable server queues the capture instead of leaving Siri hanging.
@available(iOS 16.0, *)
struct CaptureClient {
  enum Failure: Error, CustomLocalizedStringResourceConvertible {
    case notSignedIn
    case sessionExpired
    /// The session expired, and the capture waits in the outbox.
    case sessionExpiredQueued
    /// No answer in time, no connection, or a 5xx.
    case unreachable(code: Int?)
    /// Still parsing the same client_ref, or rate limited, past the budget.
    case busy
    case server(String)

    var localizedStringResource: LocalizedStringResource {
      switch self {
      case .notSignedIn: return "Open Atlantis and sign in first."
      case .sessionExpired: return "Your Atlantis session has expired. Open the app to sign in again."
      case .sessionExpiredQueued: return "Your Atlantis session has expired. I kept this and will sync it after you open the app."
      case .unreachable(let code?): return "I can't reach your Atlantis server right now (error \(code))."
      case .unreachable: return "I can't reach your Atlantis server right now."
      case .busy: return "Atlantis is still working on the previous request."
      case .server(let message): return "Atlantis couldn't do that: \(message)"
      }
    }

    /// How the ladder treats it (breaker, outbox).
    var outcome: CaptureSendOutcome {
      switch self {
      case .unreachable: return .unreachable
      case .sessionExpired, .sessionExpiredQueued, .notSignedIn: return .unauthorized
      case .busy: return .busy
      case .server: return .rejected
      }
    }
  }

  struct Capture: Decodable {
    struct Operation: Decodable {
      let summary: String?
    }

    struct Question: Decodable {
      let id: String
      let text: String
    }

    struct ParseError: Decodable {
      let code: String?
      let message: String?
    }

    let id: String
    let status: String
    let speech: String?
    let error: ParseError?
    let operations: [Operation]
    let questions: [Question]
  }

  /// A fresh parse context, or nil when the server says it's unchanged.
  struct ContextResponse {
    let context: CaptureContext
    let etag: String?
  }

  private static let keychainService = "flutter_secure_storage_service"
  private static let backendURLKey = "flutter.backend_url"
  /// Failures a second attempt on a new connection can fix: while Siri waits
  /// for the person, the app is suspended and its kept-alive connection dies.
  private static let reconnectErrors: Set<URLError.Code> = [.networkConnectionLost, .cannotConnectToHost]
  /// Server error codes that are answers, not an unreachable server.
  private static let answeredErrors: Set<String> = ["parse_failed", "family_ai_key_failed"]

  static let connectTimeout: TimeInterval = 4
  /// Create with text and answer run the server's parser.
  static let parseBudget: TimeInterval = 8
  static let budget: TimeInterval = 6

  /// No shared connection cache, so a request after a pause opens a new connection.
  private static let session: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.waitsForConnectivity = false
    configuration.timeoutIntervalForRequest = parseBudget
    // The context's 304 must reach us, not be answered from a cache.
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    return URLSession(configuration: configuration)
  }()

  private let baseURL: URL
  private let auth: (header: String, value: String)

  init() throws {
    guard let credentials = Self.savedCredentials() else { throw Failure.notSignedIn }
    baseURL = credentials.baseURL
    auth = (credentials.header, credentials.value)
  }

  /// The server URL and auth header the Flutter app saved, or nil while signed out.
  static func savedCredentials() -> AtlantisSession.Credentials? {
    guard let raw = UserDefaults.standard.string(forKey: backendURLKey), let url = URL(string: raw) else { return nil }

    if keychainString("auth_mode") == "api_key", let key = keychainString("api_key") {
      return .init(baseURL: url, header: "X-Api-Key", value: key)
    }
    if let json = keychainString("auth_tokens")?.data(using: .utf8),
       let tokens = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
       let accessToken = tokens["access_token"] as? String {
      return .init(baseURL: url, header: "Authorization", value: "Bearer \(accessToken)")
    }
    return nil
  }

  /// Creates the capture in the outbox item (a fresh one or a queued one):
  /// with the phone's operations when it has them, otherwise the text.
  func create(_ item: OutboxItem) async throws -> Capture {
    let budget = item.operations == nil ? Self.parseBudget : Self.budget
    return try await decode(send("POST", "api/v1/captures", body: item.requestBody, budget: budget))
  }

  func answer(_ captureID: String, questionID: String, text: String) async throws -> Capture {
    let body: [String: Any] = ["answers": [["question_id": questionID, "text": text]]]
    return try await decode(send("POST", "api/v1/captures/\(captureID)/answer", body: body, budget: Self.parseBudget))
  }

  /// Replaces a draft's operations (`PATCH /captures/:id`).
  func update(_ captureID: String, operations: [DeviceOperation]) async throws -> Capture {
    let body: [String: Any] = ["operations": operations.map(\.jsonObject)]
    return try await decode(send("PATCH", "api/v1/captures/\(captureID)", body: body, budget: Self.budget))
  }

  func confirm(_ captureID: String) async throws -> Capture {
    try await decode(send("POST", "api/v1/captures/\(captureID)/confirm", body: [:], budget: Self.budget))
  }

  /// The parse context, revalidated with `etag` (304 → nil).
  func context(etag: String?) async throws -> ContextResponse? {
    var headers: [String: String] = [:]
    headers["If-None-Match"] = etag
    let (data, response) = try await send("GET", "api/v1/captures/context", body: nil, headers: headers, budget: Self.budget)
    if response.statusCode == 304 { return nil }
    let context = try JSONDecoder().decode(CaptureContext.self, from: data)
    return ContextResponse(context: context, etag: response.value(forHTTPHeaderField: "ETag"))
  }

  private func decode(_ result: (Data, HTTPURLResponse)) throws -> Capture {
    do {
      return try JSONDecoder().decode(Capture.self, from: result.0)
    } catch {
      // A 2xx that isn't the API (a captive portal, say): the server wasn't reached.
      throw Failure.unreachable(code: nil)
    }
  }

  /// Sends one request within `budget` seconds in all. A 409
  /// `capture_in_progress` (the same client_ref is still being parsed) is
  /// waited out while the budget allows.
  private func send(
    _ method: String, _ path: String, body: [String: Any]?, headers: [String: String] = [:], budget: TimeInterval
  ) async throws -> (Data, HTTPURLResponse) {
    var request = URLRequest(url: baseURL.appending(path: path))
    request.httpMethod = method
    request.timeoutInterval = budget
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue(auth.value, forHTTPHeaderField: auth.header)
    for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
    if let body {
      request.httpBody = try JSONSerialization.data(withJSONObject: body)
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }

    let deadline = Date().addingTimeInterval(budget)
    var reconnected = false
    while true {
      let remaining = deadline.timeIntervalSinceNow
      guard remaining > 0.5 else { throw Failure.unreachable(code: URLError.Code.timedOut.rawValue) }
      let data: Data
      let response: URLResponse
      do {
        (data, response) = try await FailFastTransport.data(
          for: request, session: Self.session, connectTimeout: min(Self.connectTimeout, remaining), budget: remaining
        )
      } catch let error as URLError where Self.reconnectErrors.contains(error.code) && !reconnected {
        // Safe to repeat: create is idempotent on client_ref, confirm on its entries.
        reconnected = true
        try await Task.sleep(for: .milliseconds(300))
        continue
      } catch let error as URLError {
        throw Failure.unreachable(code: error.code.rawValue)
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        throw Failure.unreachable(code: nil)
      }

      guard let http = response as? HTTPURLResponse else { throw Failure.unreachable(code: nil) }
      let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
      let code = payload?["error"] as? String
      switch http.statusCode {
      case 200..<300, 304:
        return (data, http)
      case 401:
        throw Failure.sessionExpired
      case 409 where code == "capture_in_progress":
        let wait = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 2
        guard deadline.timeIntervalSinceNow > wait + 1 else { throw Failure.busy }
        try await Task.sleep(for: .seconds(wait))
      case 429:
        throw Failure.busy
      case 500...:
        if let code, Self.answeredErrors.contains(code) {
          throw Failure.server(payload?["message"] as? String ?? code)
        }
        throw Failure.unreachable(code: http.statusCode)
      default:
        throw Failure.server(CaptureErrorReason.spoken(from: payload) ?? "HTTP \(http.statusCode)")
      }
    }
  }

  private static func keychainString(_ account: String) -> String? {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecAttrAccount as String: account,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
          let data = item as? Data else {
      return nil
    }
    return String(data: data, encoding: .utf8)
  }
}
