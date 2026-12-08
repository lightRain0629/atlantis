import Foundation
import Security

/// The server URL and credentials the widgets use, copied by the app into a
/// keychain item its app group shares each time the app becomes active
/// (the widgets can't read the Flutter app's own keychain items).
enum AtlantisSession {
  static let appGroup = "group.dev.umyt.atlantis"
  private static let account = "widget_session"

  struct Credentials: Codable, Equatable {
    let baseURL: URL
    let header: String
    let value: String
  }

  static func load() -> Credentials? {
    var query = baseQuery
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var item: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
    return try? JSONDecoder().decode(Credentials.self, from: data)
  }

  /// Saves the credentials, or removes them when signed out.
  static func save(_ credentials: Credentials?) {
    SecItemDelete(baseQuery as CFDictionary)
    guard let credentials, let data = try? JSONEncoder().encode(credentials) else { return }

    var item = baseQuery
    item[kSecValueData as String] = data
    // Widgets refresh while the phone is locked, after the first unlock since boot.
    item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
    SecItemAdd(item as CFDictionary, nil)
  }

  private static var baseQuery: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "dev.umyt.atlantis.widgets",
      kSecAttrAccount as String: account,
      kSecAttrAccessGroup as String: appGroup,
    ]
  }
}
