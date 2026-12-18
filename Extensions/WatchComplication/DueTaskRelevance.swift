import AppIntents
import OpenTodoModel
import OpenTodoWatchBridge
import SwiftUI
import WidgetKit

/// The Smart Stack's card of a task due at a time (audit G-20): from half an hour before its
/// time to half an hour after it (``WatchComplicationSnapshot/relevanceMargin``), the Smart
/// Stack may offer a card with its time and title, in place of the Today card
/// (`associatedKind`). It draws ``DueTaskCardContent``.
///
/// Like the Today complication, it reads only the Watch app's file in the Watch's App Group.
/// A card names its task by ID and time only (``DueTaskIntent``), never by title, and finds it
/// again in the file; a task completed or moved by then shows Today instead. The Watch app asks
/// for the cards again whenever it writes the file (`WatchComplicationWriter`).
struct DueTaskRelevanceWidget: Widget {
    var body: some WidgetConfiguration {
        RelevanceConfiguration(kind: WatchComplicationKind.dueTask, provider: DueTaskRelevanceProvider()) { entry in
            DueTaskCardContent(item: entry.item, display: entry.display)
                .containerBackground(for: .widget) { Color.clear }
        }
        .configurationDisplayName(Text("Due Soon", tableName: "WatchComplication"))
        .description(Text("A task due soon, in the Smart Stack.", tableName: "WatchComplication"))
        .supportedFamilies([.accessoryRectangular])
        .associatedKind(WatchComplicationKind.today)
    }
}

/// Which task a Smart Stack card is for: its ID and time, never its title.
struct DueTaskIntent: WidgetConfigurationIntent {
    static let title = LocalizedStringResource("Due Soon", table: "WatchComplication")
    static let isDiscoverable = false

    @Parameter(title: LocalizedStringResource("Task", table: "WatchComplication"))
    var taskID: String?

    @Parameter(title: LocalizedStringResource("Due", table: "WatchComplication"))
    var dueAt: Date?

    init() {}

    init(taskID: TaskID, dueAt: Date) {
        self.taskID = taskID.rawValue
        self.dueAt = dueAt
    }
}

struct DueTaskEntry: RelevanceEntry {
    /// The task, while it is still open at its time; `nil` shows Today.
    let item: WatchComplicationSnapshot.Item?
    let display: WatchComplicationSnapshot.Display
}

struct DueTaskRelevanceProvider: RelevanceEntriesProvider {
    func relevance() async -> WidgetRelevance<DueTaskIntent> {
        let tasks = WatchAppGroup.complicationFile?.read()?.relevantTasks(now: Date(), calendar: .autoupdatingCurrent)
        return WidgetRelevance(
            (tasks ?? []).map {
                WidgetRelevanceAttribute(
                    configuration: DueTaskIntent(taskID: $0.item.id, dueAt: $0.dueAt),
                    context: .date(interval: $0.interval, kind: .scheduled))
            })
    }

    func entry(configuration: DueTaskIntent, context: Context) async throws -> DueTaskEntry {
        if context.isPreview { return placeholder(context: context) }
        let now = Date()
        guard let snapshot = WatchAppGroup.complicationFile?.read() else {
            return DueTaskEntry(item: nil, display: .openPhone)
        }
        var item: WatchComplicationSnapshot.Item?
        if let taskID = configuration.taskID, let dueAt = configuration.dueAt {
            item = snapshot.scheduledItem(id: TaskID(taskID), dueAt: dueAt)
        }
        return DueTaskEntry(item: item, display: snapshot.display(at: now, calendar: .autoupdatingCurrent))
    }

    /// A sample task due in a quarter of an hour, never the user's.
    func placeholder(context: Context) -> DueTaskEntry {
        let now = Date()
        let day = TodayComplicationSample.day(now: now)
        var item = day.next.first
        item?.dueAt = now.addingTimeInterval(15 * 60)
        return DueTaskEntry(item: item, display: .day(day))
    }
}
