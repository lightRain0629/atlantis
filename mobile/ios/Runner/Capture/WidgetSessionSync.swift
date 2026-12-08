import Foundation
import WidgetKit

/// Keeps the widgets' copy of the session in step with the app's sign-in.
@available(iOS 16.0, *)
enum WidgetSessionSync {
  static func refresh() {
    let current = CaptureClient.savedCredentials()
    guard current != AtlantisSession.load() else { return }

    AtlantisSession.save(current)
    WidgetCenter.shared.reloadAllTimelines()
  }
}
