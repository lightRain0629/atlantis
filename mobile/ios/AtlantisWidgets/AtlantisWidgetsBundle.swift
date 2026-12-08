import SwiftUI
import WidgetKit

@main
struct AtlantisWidgetsBundle: WidgetBundle {
  var body: some Widget {
    LogMoneyWidget()
    PresetsWidget()
    LogMoneyControl()
  }
}

/// Opens the app's quick capture screen, where the person types or dictates.
let quickCaptureURL = URL(string: "sureapp://capture")!
