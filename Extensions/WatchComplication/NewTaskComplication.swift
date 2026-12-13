import OpenTodoExtensionBridge
import SwiftUI
import WidgetKit

/// The Watch complication (WP-51; docs/design.md, "Capture"): "New Task" on the watch face
/// and in the Smart Stack. Tapping it opens the Watch app's dictation screen, the same one
/// as Today's "+" (`ExtensionLink.quickAdd`, handled in `WatchTodayView`), and the task goes
/// to the Inbox like any task dictated on the Watch.
///
/// It shows no data, so it reads nothing and needs no App Group: no account, no tasks, no
/// network, no credentials.
@main
struct OpenTodoWatchComplication: WidgetBundle {
    var body: some Widget {
        NewTaskComplication()
    }
}

struct NewTaskComplication: Widget {
    static let kind = "NewTaskComplication"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: NewTaskProvider()) { _ in
            NewTaskComplicationView()
        }
        .configurationDisplayName(Text("New Task", tableName: "WatchComplication"))
        .description(Text("Dictate a task for your Inbox.", tableName: "WatchComplication"))
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryInline, .accessoryRectangular])
    }
}

struct NewTaskEntry: TimelineEntry {
    let date: Date
}

/// One entry that never changes.
struct NewTaskProvider: TimelineProvider {
    func placeholder(in context: Context) -> NewTaskEntry {
        NewTaskEntry(date: Date())
    }

    func getSnapshot(in context: Context, completion: @escaping (NewTaskEntry) -> Void) {
        completion(NewTaskEntry(date: Date()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NewTaskEntry>) -> Void) {
        completion(Timeline(entries: [NewTaskEntry(date: Date())], policy: .never))
    }
}

/// A "+" in the face's tint, labelled "New Task" wherever the family has room for words.
struct NewTaskComplicationView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        content
            .widgetURL(ExtensionLink.quickAdd.url)
            .containerBackground(for: .widget) { Color.clear }
    }

    @ViewBuilder
    private var content: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                plus
                    .font(.title2.weight(.semibold))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("New Task", tableName: "WatchComplication"))
        case .accessoryCorner:
            plus
                .font(.title2.weight(.semibold))
                .widgetLabel {
                    Text("New Task", tableName: "WatchComplication")
                }
                .accessibilityLabel(Text("New Task", tableName: "WatchComplication"))
        case .accessoryInline:
            Label {
                Text("New Task", tableName: "WatchComplication")
            } icon: {
                Image(systemName: "plus")
            }
        default:
            HStack(spacing: 8) {
                Image(systemName: "plus.circle.fill")
                    .font(.title2)
                    .widgetAccentable()
                VStack(alignment: .leading, spacing: 0) {
                    Text("New Task", tableName: "WatchComplication")
                        .font(.headline)
                        .widgetAccentable()
                    Text("Dictate to Inbox", tableName: "WatchComplication")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var plus: some View {
        Image(systemName: "plus")
            .widgetAccentable()
    }
}
