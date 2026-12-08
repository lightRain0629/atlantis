import Foundation
import Security

/// Talks to the Sure capture API (docs/personal/capture-api.md) using the
/// session the Flutter app saved: the server URL in UserDefaults
/// (shared_preferences) and the credentials in the Keychain
/// (flutter_secure_storage's default service).
@available(iOS 16.0, *)
struct CaptureClient {
  enum Failure: Error, CustomLocalizedStringResourceConvertible {
    case notSignedIn
    case sessionExpired
    case unreachable(code: Int?)
    case server(String)

    var localizedStringResource: LocalizedStringResource {
      switch self {
      case .notSignedIn: return "Open Atlantis and sign in first."
      case .sessionExpired: return "Your Atlantis session has expired. Open the app to sign in again."
      case .unreachable(let code?): return "I can't reach your Atlantis server right now (error \(code))."
      case .unreachable: return "I can't reach your Atlantis server right now."
      case .server(let message): return "Atlantis couldn't do that: \(message)"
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
      let message: String?
    }

    let id: String
    let status: String
    let speech: String?
    let error: ParseError?
    let operations: [Operation]
    let questions: [Question]
  }

  private static let keychainService = "flutter_secure_storage_service"
  private static let backendURLKey = "flutter.backend_url"
  private static let maxInProgressRetries = 10
  /// Failures a second attempt on a new connection can fix: while Siri waits
  /// for the person, the app is suspended and its kept-alive connection dies.
  private static let reconnectErrors: Set<URLError.Code> = [.networkConnectionLost, .cannotConnectToHost]

  /// No shared connection cache, so a request after a pause opens a new connection.
  private static let session: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.waitsForConnectivity = false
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

  func create(text: String, source: String) async throws -> Capture {
    let body: [String: Any] = [
      "text": text,
      "source": source,
      "mode": "auto",
      "client_ref": UUID().uuidString,
      "locale": Locale.current.language.languageCode?.identifier ?? "en",
    ]
    return try await send("POST", "api/v1/captures", body: body)
  }

  func answer(_ captureID: String, questionID: String, text: String) async throws -> Capture {
    let body: [String: Any] = ["answers": [["question_id": questionID, "text": text]]]
    return try await send("POST", "api/v1/captures/\(captureID)/answer", body: body)
  }

  func confirm(_ captureID: String) async throws -> Capture {
    try await send("POST", "api/v1/captures/\(captureID)/confirm", body: [:])
  }

  /// Sends one request. A 409 `capture_in_progress` (the same client_ref is
  /// still being parsed) is retried after the server's Retry-After.
  private func send(_ method: String, _ path: String, body: [String: Any]?) async throws -> Capture {
    var request = URLRequest(url: baseURL.appending(path: path))
    request.httpMethod = method
    request.timeoutInterval = 45
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue(auth.value, forHTTPHeaderField: auth.header)
    if let body {
      request.httpBody = try JSONSerialization.data(withJSONObject: body)
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }

    var reconnected = false
    for _ in 0..<Self.maxInProgressRetries {
      let data: Data
      let response: URLResponse
      do {
        (data, response) = try await Self.session.data(for: request)
      } catch let error as URLError where Self.reconnectErrors.contains(error.code) && !reconnected {
        // Safe to repeat: create is idempotent on client_ref, confirm on its entries.
        reconnected = true
        try await Task.sleep(for: .milliseconds(300))
        continue
      } catch let error as URLError {
        throw Failure.unreachable(code: error.code.rawValue)
      } catch {
        throw Failure.unreachable(code: nil)
      }

      let http = response as? HTTPURLResponse
      let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
      switch http?.statusCode ?? 0 {
      case 200..<300:
        return try JSONDecoder().decode(Capture.self, from: data)
      case 401:
        throw Failure.sessionExpired
      case 409 where payload?["error"] as? String == "capture_in_progress":
        let wait = Double(http?.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 2
        try await Task.sleep(for: .seconds(wait))
      default:
        throw Failure.server(payload?["message"] as? String ?? "HTTP \(http?.statusCode ?? 0)")
      }
    }
    throw Failure.server("it is still working on the previous request")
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
