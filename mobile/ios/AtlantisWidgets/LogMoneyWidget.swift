import AppIntents
import SwiftUI
import WidgetKit

struct LogMoneyEntry: TimelineEntry {
  let date: Date
}

struct LogMoneyProvider: TimelineProvider {
  func placeholder(in context: Context) -> LogMoneyEntry { LogMoneyEntry(date: .now) }

  func getSnapshot(in context: Context, completion: @escaping (LogMoneyEntry) -> Void) {
    completion(LogMoneyEntry(date: .now))
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<LogMoneyEntry>) -> Void) {
    completion(Timeline(entries: [LogMoneyEntry(date: .now)], policy: .never))
  }
}

struct LogMoneyWidgetView: View {
  @Environment(\.widgetFamily) private var family

  var body: some View {
    Group {
      switch family {
      case .accessoryCircular:
        ZStack {
          AccessoryWidgetBackground()
          Image(systemName: "banknote").font(.title3)
        }
      case .accessoryRectangular:
        Label("Log money", systemImage: "banknote")
          .font(.headline)
      case .accessoryInline:
        Label("Log money", systemImage: "banknote")
      default:
        VStack(alignment: .leading, spacing: 6) {
          Image(systemName: "banknote")
            .font(.title2)
          Spacer()
          Text("Log money")
            .font(.headline)
          Text("Type or dictate")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .containerBackground(.fill.tertiary, for: .widget)
    .widgetURL(quickCaptureURL)
  }
}

struct LogMoneyWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "dev.umyt.atlantis.log-money", provider: LogMoneyProvider()) { _ in
      LogMoneyWidgetView()
    }
    .configurationDisplayName("Log money")
    .description("Opens Atlantis to log money in your own words.")
    .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular, .accessoryInline])
  }
}

/// Control Center, Lock Screen and Action button control that opens quick capture.
struct LogMoneyControl: ControlWidget {
  var body: some ControlWidgetConfiguration {
    StaticControlConfiguration(kind: "dev.umyt.atlantis.log-money-control") {
      ControlWidgetButton(action: OpenURLIntent(quickCaptureURL)) {
        Label("Log money", systemImage: "banknote")
      }
    }
    .displayName("Log money")
    .description("Opens Atlantis to log money in your own words.")
  }
}
