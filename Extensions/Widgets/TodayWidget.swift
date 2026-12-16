import AppIntents
import OpenTodoDesignSystem
import OpenTodoExtensionBridge
import OpenTodoModel
import SwiftUI
import WidgetKit

/// Today on the Home Screen, the Lock Screen (iPhone), the desktop and Notification Center
/// (Mac), with a completion circle per task (WP-51).
///
/// What it shows is ``WidgetTodayContent`` (tested on Linux) from the app's latest state
/// and the completions still queued. The app reloads the widget whenever its Today list
/// changes; the timeline itself only adds an entry at the account's next day start, when
/// tasks turn overdue without new data.
struct TodayWidget: Widget {
    static let kind = "TodayWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: TodayProvider()) { entry in
            TodayWidgetView(entry: entry)
        }
        .configurationDisplayName(Text("Today", tableName: "Widgets"))
        .description(Text("Shows today's tasks and lets you complete them.", tableName: "Widgets"))
        .supportedFamilies(Self.families)
    }

    private static var families: [WidgetFamily] {
        #if os(iOS)
        [.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular]
        #else
        [.systemSmall, .systemMedium, .systemLarge]
        #endif
    }
}

struct TodayEntry: TimelineEntry {
    let date: Date
    let content: WidgetTodayContent
}

struct TodayProvider: TimelineProvider {
    func placeholder(in context: Context) -> TodayEntry {
        TodayEntry(date: Date(), content: .placeholder)
    }

    func getSnapshot(in context: Context, completion: @escaping (TodayEntry) -> Void) {
        if context.isPreview {
            completion(TodayEntry(date: Date(), content: .placeholder))
            return
        }
        let now = Date()
        completion(Self.entry(at: now, state: AppGroup.container?.readState()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<TodayEntry>) -> Void) {
        let now = Date()
        let state = AppGroup.container?.readState()
        var entries = [Self.entry(at: now, state: state)]
        let policy: TimelineReloadPolicy
        if let next = WidgetTodayContent.nextDayStart(state: state, now: now, calendar: .autoupdatingCurrent) {
            entries.append(Self.entry(at: next, state: state))
            policy = .atEnd
        } else {
            // Signed out or nothing from the app yet: the app reloads the widget when that
            // changes.
            policy = .never
        }
        completion(Timeline(entries: entries, policy: policy))
    }

    private static func entry(at date: Date, state: SharedTodayState?) -> TodayEntry {
        let queued = AppGroup.container?.queuedCommands() ?? []
        let content = WidgetTodayContent.make(
            state: state, queued: queued, now: date, calendar: .autoupdatingCurrent)
        return TodayEntry(date: date, content: content)
    }
}

extension WidgetTodayContent {
    /// The gallery's and the system's placeholder: invented rows, drawn redacted.
    static var placeholder: WidgetTodayContent {
        let titles = ["Plan the week", "Call the plumber", "Buy milk", "Water the plants"]
        let rows = titles.enumerated().map { index, title in
            Row(
                id: TaskID("placeholder-\(index)"), title: title, due: nil, deadline: nil, isOverdue: false,
                isEvening: false, priority: TaskItem.defaultPriority, isCompleted: false, canComplete: true)
        }
        return WidgetTodayContent(status: .ready, rows: rows, openCount: rows.count, updatedAt: nil)
    }
}

// MARK: - Views

struct TodayWidgetView: View {
    let entry: TodayEntry

    @Environment(\.redactionReasons) private var redactionReasons
    @Environment(\.widgetFamily) private var family
    @Environment(\.locale) private var locale

    var body: some View {
        Group {
            switch family {
            #if os(iOS)
            case .accessoryRectangular:
                TodayAccessoryView(content: entry.content)
            #endif
            default:
                TodayWidgetContentView(content: entry.content, date: entry.date, size: size) { row, circle in
                    // Only a task the widget can complete, still open, gets here.
                    // The account the row was drawn for goes with it (issue #60).
                    Button(intent: CompleteTaskWidgetIntent(taskID: row.id, account: entry.content.account)) {
                        circle
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(completeLabel(row))
                }
            }
        }
        .widgetURL(ExtensionLink.today.url)
        .containerBackground(.background, for: .widget)
    }

    /// What VoiceOver says for a row's circle: without the title while the system hides
    /// private content, and never the stored value of an encrypted one
    /// (``TaskTitlePresentation``).
    private func completeLabel(_ row: WidgetTodayContent.Row) -> Text {
        if redactionReasons.contains(.privacy) { return Text("Complete Task", tableName: "Widgets") }
        return Text(
            "Complete “\(TaskTitlePresentation.text(row.title, locale: locale))”", tableName: "Widgets")
    }

    /// The Home Screen, desktop and Notification Center sizes.
    private var size: TodayWidgetSize {
        switch family {
        case .systemSmall: .small
        case .systemLarge: .large
        default: .medium
        }
    }
}

#if os(iOS)
/// The Lock Screen: Today's count and the first open task.
private struct TodayAccessoryView: View {
    let content: WidgetTodayContent

    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Image(systemName: "sun.max")
                Text("Today", tableName: "Widgets")
                if content.status == .ready {
                    Text(content.openCount, format: .number)
                }
            }
            .font(.headline)
            .widgetAccentable()
            switch content.status {
            case .ready:
                if let first = content.rows.first(where: { !$0.isCompleted }) {
                    Text(taskTitle: first.title, locale: locale)
                        .lineLimit(2)
                        // Hidden where the system hides private content (a locked device).
                        .privacySensitive()
                } else {
                    Text(verbatim: EmptyStatePresentation(.today).title)
                        .lineLimit(2)
                }
            case .signedOut:
                Text("Sign in to OpenTodo to see Today.", tableName: "Widgets")
                    .lineLimit(2)
            case .notReady:
                Text("Open OpenTodo to show Today here.", tableName: "Widgets")
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif
