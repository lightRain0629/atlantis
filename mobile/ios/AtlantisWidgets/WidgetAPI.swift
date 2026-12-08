import Foundation

/// One entry from the parse context's history: a name the person often uses,
/// with the category, account and latest amount it went with.
struct Preset: Codable, Hashable, Identifiable {
  let name: String
  let categoryID: String?
  let accountID: String
  let kind: String
  let amount: String
  let currency: String

  var id: String { "\(name)|\(accountID)" }

  /// "25" rather than "25.0".
  var amountText: String {
    guard let value = Decimal(string: amount) else { return amount }
    return NSDecimalNumber(decimal: value).stringValue
  }

  enum CodingKeys: String, CodingKey {
    case name, kind, amount, currency
    case categoryID = "category_id"
    case accountID = "account_id"
  }
}

/// The capture API calls the widgets make, with the session the app shared.
struct WidgetAPI {
  struct Failure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
  }

  private struct Context: Decodable { let history: [Preset] }

  private struct Capture: Decodable {
    struct ParseError: Decodable { let message: String? }
    let id: String
    let status: String
    let speech: String?
    let error: ParseError?
  }

  private let credentials: AtlantisSession.Credentials

  init() throws {
    guard let credentials = AtlantisSession.load() else {
      throw Failure(message: String(localized: "Open Atlantis and sign in"))
    }
    self.credentials = credentials
  }

  func presets() async throws -> [Preset] {
    let context: Context = try await send("GET", "api/v1/captures/context")
    return context.history
  }

  /// Records the preset and confirms it, since tapping it is the confirmation.
  func log(_ preset: Preset) async throws -> String {
    var operation: [String: Any] = [
      "kind": preset.kind,
      "amount": preset.amount,
      "currency": preset.currency,
      "account_id": preset.accountID,
      "name": preset.name,
      "confidence": 1.0,
    ]
    operation["category_id"] = preset.categoryID
    let body: [String: Any] = [
      "text": "\(preset.name) \(preset.amountText) \(preset.currency)",
      "source": "shortcut",
      "mode": "auto",
      "client_ref": UUID().uuidString,
      "parser": "device:rules",
      "operations": [operation],
    ]

    var capture: Capture = try await send("POST", "api/v1/captures", body: body)
    if capture.status == "draft" {
      capture = try await send("POST", "api/v1/captures/\(capture.id)/confirm", body: [:])
    }
    switch capture.status {
    case "auto_saved", "confirmed":
      return capture.speech ?? String(localized: "Saved \(preset.name)")
    case "failed":
      throw Failure(message: capture.error?.message ?? String(localized: "Couldn't save \(preset.name)"))
    default:
      throw Failure(message: String(localized: "Open Atlantis to finish \(preset.name)"))
    }
  }

  private func send<T: Decodable>(_ method: String, _ path: String, body: [String: Any]? = nil) async throws -> T {
    var request = URLRequest(url: credentials.baseURL.appending(path: path))
    request.httpMethod = method
    request.timeoutInterval = 30
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue(credentials.value, forHTTPHeaderField: credentials.header)
    if let body {
      request.httpBody = try JSONSerialization.data(withJSONObject: body)
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }

    let (data, response): (Data, URLResponse)
    do {
      (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
    } catch {
      throw Failure(message: String(localized: "Can't reach Atlantis"))
    }
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else {
      if status == 401 { throw Failure(message: String(localized: "Open Atlantis to sign in again")) }
      let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
      throw Failure(message: payload?["message"] as? String ?? "HTTP \(status)")
    }
    return try JSONDecoder().decode(T.self, from: data)
  }
}

/// The last thing a preset tap did, shown on the widget for a few minutes.
enum WidgetStatus {
  private static let defaults = UserDefaults(suiteName: AtlantisSession.appGroup)
  private static let cachedPresetsKey = "cached_presets"

  static func save(_ message: String) {
    defaults?.set(message, forKey: "status_message")
    defaults?.set(Date(), forKey: "status_date")
  }

  static func recent(within interval: TimeInterval = 300) -> String? {
    guard let date = defaults?.object(forKey: "status_date") as? Date, Date().timeIntervalSince(date) < interval else { return nil }
    return defaults?.string(forKey: "status_message")
  }

  static var cachedPresets: [Preset] {
    get {
      guard let data = defaults?.data(forKey: cachedPresetsKey) else { return [] }
      return (try? JSONDecoder().decode([Preset].self, from: data)) ?? []
    }
    set { defaults?.set(try? JSONEncoder().encode(newValue), forKey: cachedPresetsKey) }
  }
}
