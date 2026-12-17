import OpenTodoModel
import OpenTodoWatchBridge
import SwiftUI
import WidgetKit

/// The Today complication (audit G-20): the open count on the watch face and in the Smart
/// Stack, the next tasks where there is room, one line in the inline family. It draws
/// ``TodayComplicationContent``.
///
/// It reads only the Watch app's file in the Watch's App Group (``WatchComplicationSnapshot``):
/// no account, no server, no network. The timeline has an entry at each of the account's day
/// starts the file covers (audit C-1), and the Watch app reloads it whenever it writes the file
/// (`WatchComplicationWriter`), so the policy is `.never`.
struct TodayComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WatchComplicationKind.today, provider: TodayComplicationProvider()) { entry in
            TodayComplicationView(entry: entry)
        }
        .configurationDisplayName(Text("Today", tableName: "WatchComplication"))
        .description(Text("Your open tasks for today.", tableName: "WatchComplication"))
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryInline, .accessoryRectangular])
    }
}

struct TodayComplicationEntry: TimelineEntry {
    let date: Date
    let display: WatchComplicationSnapshot.Display
}

struct TodayComplicationProvider: TimelineProvider {
    func placeholder(in context: Context) -> TodayComplicationEntry {
        TodayComplicationEntry(date: Date(), display: .day(TodayComplicationSample.day(now: Date())))
    }

    func getSnapshot(in context: Context, completion: @escaping (TodayComplicationEntry) -> Void) {
        let now = Date()
        // The face gallery shows sample tasks, never the user's.
        if context.isPreview {
            completion(placeholder(in: context))
        } else {
            completion(Self.entries(now: now)[0])
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<TodayComplicationEntry>) -> Void) {
        completion(Timeline(entries: Self.entries(now: Date()), policy: .never))
    }

    /// What the file says from `now` on; without a file (no App Group, or the Watch app has not
    /// written one yet), to open Dayline on the iPhone.
    static func entries(now: Date) -> [TodayComplicationEntry] {
        guard let snapshot = WatchAppGroup.complicationFile?.read() else {
            return [TodayComplicationEntry(date: now, display: .openPhone)]
        }
        return snapshot.entries(now: now, calendar: .autoupdatingCurrent).map {
            TodayComplicationEntry(date: $0.date, display: $0.display)
        }
    }
}

/// The sample tasks of the face gallery and the placeholder.
enum TodayComplicationSample {
    static func day(now: Date) -> WatchComplicationSnapshot.Day {
        let items = [
            WatchComplicationSnapshot.Item(
                id: TaskID("sample-1"), title: String(localized: "Water the plants", table: "WatchComplication"),
                isOverdue: false),
            WatchComplicationSnapshot.Item(
                id: TaskID("sample-2"), title: String(localized: "Book the train", table: "WatchComplication"),
                isOverdue: false),
        ]
        return WatchComplicationSnapshot.Day(
            day: CalendarDay(now, in: .autoupdatingCurrent), openCount: items.count, next: items, scheduled: [])
    }
}

struct TodayComplicationView: View {
    let entry: TodayComplicationEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        TodayComplicationContent(display: entry.display, family: family)
            .containerBackground(for: .widget) { Color.clear }
    }
}
