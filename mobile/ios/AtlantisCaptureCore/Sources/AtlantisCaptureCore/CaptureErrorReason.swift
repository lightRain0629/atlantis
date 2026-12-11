import Foundation

/// The short reason Siri speaks when the capture API refuses a request
/// (docs/personal/capture-api.md, "Validation errors"): a problem the server
/// names by code in Siri's English, else the server's own words for it, else
/// the error's message, else its first per-operation error.
public enum CaptureErrorReason {
  public static func spoken(from payload: [String: Any]?) -> String? {
    guard let payload else { return nil }
    if let detail = (payload["details"] as? [[String: Any]])?.first {
      if let text = englishText(detail) { return text }
      if let message = nonEmpty(detail["message"]) { return message }
    }
    if let message = nonEmpty(payload["message"]) { return message }
    return (payload["errors"] as? [Any])?.lazy.compactMap(nonEmpty).first
  }

  /// "Trust Wallet (USDT)", or just the name when it already ends with its
  /// currency ("Cash (TMT)"), as the server writes it.
  public static func accountLabel(name: String, currency: String?) -> String {
    guard let currency, !currency.isEmpty else { return name }
    let suffix = "(\(currency))"
    return name.hasSuffix(suffix) ? name : "\(name) \(suffix)"
  }

  static func englishText(_ detail: [String: Any]) -> String? {
    let account = label(detail["account"])
    let toAccount = label(detail["to_account"])
    let currency = nonEmpty(detail["currency"])
    switch nonEmpty(detail["code"]) {
    case "currency_mismatch":
      guard let account, let toAccount else { return nil }
      return "\(account) and \(toAccount) use different currencies. Say how much arrived, or log it as an exchange."
    case "same_currency":
      guard let account, let toAccount, let currency else { return nil }
      return "\(account) and \(toAccount) both use \(currency). Log it as a transfer instead."
    case "currency_not_source":
      guard let account, let currency,
            let accountCurrency = nonEmpty((detail["account"] as? [String: Any])?["currency"]) else { return nil }
      return "The money leaves \(account), so the amount must be in \(accountCurrency), not \(currency)."
    default:
      return nil
    }
  }

  private static func label(_ value: Any?) -> String? {
    guard let account = value as? [String: Any], let name = nonEmpty(account["name"]) else { return nil }
    return accountLabel(name: name, currency: nonEmpty(account["currency"]))
  }

  private static func nonEmpty(_ value: Any?) -> String? {
    guard let text = value as? String, !text.isEmpty else { return nil }
    return text
  }
}
