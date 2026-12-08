import AppIntents
import SwiftUI
import WidgetKit

/// Logs one preset from the widget with a single tap.
struct LogPresetIntent: AppIntent {
  static let title: LocalizedStringResource = "Log a preset"
  static let isDiscoverable = false

  @Parameter(title: "Name") var name: String
  @Parameter(title: "Kind") var kind: String
  @Parameter(title: "Amount") var amount: String
  @Parameter(title: "Currency") var currency: String
  @Parameter(title: "Account") var accountID: String
  @Parameter(title: "Category") var categoryID: String?

  init() {}

  init(preset: Preset) {
    name = preset.name
    kind = preset.kind
    amount = preset.amount
    currency = preset.currency
    accountID = preset.accountID
    categoryID = preset.categoryID
  }

  func perform() async throws -> some IntentResult {
    let preset = Preset(name: name, categoryID: categoryID, accountID: accountID, kind: kind, amount: amount, currency: currency)
    do {
      WidgetStatus.save(try await WidgetAPI().log(preset))
    } catch {
      WidgetStatus.save(error.localizedDescription)
    }
    return .result()
  }
}

struct PresetsEntry: TimelineEntry {
  let date: Date
  let presets: [Preset]
  let status: String?
  let problem: String?

  static let sample = PresetsEntry(
    date: .now,
    presets: [
      Preset(name: "Coffee", categoryID: nil, accountID: "a", kind: "expense", amount: "25", currency: "TMT"),
      Preset(name: "Taxi", categoryID: nil, accountID: "a", kind: "expense", amount: "15", currency: "TMT"),
      Preset(name: "Groceries", categoryID: nil, accountID: "a", kind: "expense", amount: "180", currency: "TMT"),
      Preset(name: "Water", categoryID: nil, accountID: "a", kind: "expense", amount: "5", currency: "TMT"),
    ],
    status: nil,
    problem: nil
  )
}

struct PresetsProvider: TimelineProvider {
  func placeholder(in context: Context) -> PresetsEntry { .sample }

  func getSnapshot(in context: Context, completion: @escaping (PresetsEntry) -> Void) {
    completion(context.isPreview ? .sample : current(presets: WidgetStatus.cachedPresets, problem: nil))
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<PresetsEntry>) -> Void) {
    Task {
      var entry: PresetsEntry
      do {
        let presets = try await WidgetAPI().presets()
        WidgetStatus.cachedPresets = presets
        entry = current(presets: presets, problem: nil)
      } catch {
        // Keep showing the last presets while the server can't be reached.
        entry = current(presets: WidgetStatus.cachedPresets, problem: error.localizedDescription)
      }
      completion(Timeline(entries: [entry], policy: .after(.now.addingTimeInterval(30 * 60))))
    }
  }

  private func current(presets: [Preset], problem: String?) -> PresetsEntry {
    PresetsEntry(date: .now, presets: presets, status: WidgetStatus.recent(), problem: problem)
  }
}

struct PresetsWidgetView: View {
  @Environment(\.widgetFamily) private var family
  let entry: PresetsEntry

  private var limit: Int {
    switch family {
    case .systemSmall: 2
    case .systemLarge: 8
    default: 4
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      header
      if entry.presets.isEmpty {
        Spacer()
        Text(entry.problem ?? String(localized: "Log a few entries and they show up here"))
          .font(.caption)
          .foregroundStyle(.secondary)
        Spacer()
      } else {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: family == .systemSmall ? 1 : 2), spacing: 6) {
          ForEach(entry.presets.prefix(limit)) { preset in
            Button(intent: LogPresetIntent(preset: preset)) {
              PresetLabel(preset: preset)
            }
            .buttonStyle(.plain)
          }
        }
        Spacer(minLength: 0)
      }
      if let status = entry.status ?? entry.problem.flatMap({ entry.presets.isEmpty ? nil : $0 }) {
        Text(status)
          .font(.caption2)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
    }
    .containerBackground(.fill.tertiary, for: .widget)
  }

  @ViewBuilder private var header: some View {
    HStack {
      Text("Atlantis").font(.caption.weight(.bold))
      Spacer()
      if family != .systemSmall {
        Link(destination: quickCaptureURL) {
          Image(systemName: "square.and.pencil")
            .font(.caption.weight(.semibold))
        }
      }
    }
  }
}

private struct PresetLabel: View {
  let preset: Preset

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(preset.name)
        .font(.caption.weight(.semibold))
        .lineLimit(1)
      Text("\(preset.kind == "income" ? "+" : "")\(preset.amountText) \(preset.currency)")
        .font(.caption2)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 8)
    .padding(.vertical, 6)
    .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
  }
}

struct PresetsWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "dev.umyt.atlantis.presets", provider: PresetsProvider()) { entry in
      PresetsWidgetView(entry: entry)
    }
    .configurationDisplayName("Quick log")
    .description("Your most frequent entries. Tap one to log it.")
    .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
  }
}
