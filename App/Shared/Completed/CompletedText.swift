import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// Texts of the Completed list and a project's "Show completed" on iPhone and Mac
/// (issue #89), from the `Completed` String Catalog (Completed.xcstrings, EN + DE).
enum CompletedText {
    /// "Completed": the list's title, its row under Projects and its sidebar item.
    static var title: Text { Text("Completed", tableName: "Completed") }

    /// The menu switch on a project's screen.
    static var showCompleted: Text { Text("Show Completed", tableName: "Completed") }

    /// The swipe and context menu action that reopens a task.
    static var markAsNotDone: Text { Text("Mark as Not Done", tableName: "Completed") }

    static var emptyTitle: Text { Text("Nothing completed yet", tableName: "Completed") }

    static var emptyMessage: Text {
        Text("Tasks you complete show up here, newest first.", tableName: "Completed")
    }

    /// Under the list: where the rows come from (issue #89: "the list shows what the
    /// local copy has and says so").
    static var footer: Text {
        Text(
            "Completed tasks come from the copy on this device, so this list also works offline.",
            tableName: "Completed")
    }

    /// Under a Completed list that holds more than it shows (issue #168).
    static var showMore: Text { Text("Show More", tableName: "Completed") }

    /// Under a project's open tasks while Show Completed is on and none is completed.
    static var noneInProject: Text { Text("No completed tasks", tableName: "Completed") }

    /// "Completed, 3": what VoiceOver reads for the project's Completed heading.
    static func headingLabel(count: Int) -> Text {
        Text("Completed, \(count)", tableName: "Completed")
    }

    /// "12 completed": the Mac window's subtitle.
    static func count(_ count: Int) -> Text {
        Text("\(count) completed", tableName: "Completed")
    }

    /// Why the circle of a completed task is off (``CompletedModel/reopenRefusal(for:)``).
    /// Since issue #221 every completed task can be reopened, a skipped repetition and a
    /// repeating task that ended included, so this shows only if a reopening is refused
    /// again. The rules are in docs/architecture.md, "Writes this client refuses".
    static func refusal(_ refusal: UnsupportedWrite) -> Text {
        Text("This task can't be reopened here.", tableName: "Completed")
    }
}

/// "Show More" at the end of a Completed list while it holds more than it shows (issue
/// #168): asks for the next page (``CompletedModel/showMore()``, ``CompletedList/pageSize``
/// more). While that page loads it shows a spinner and is off, so a second click or tap
/// does not skip a page.
struct CompletedShowMoreButton: View {
    let model: CompletedModel

    var body: some View {
        Button {
            model.showMore()
        } label: {
            HStack(spacing: 8) {
                CompletedText.showMore
                if model.isLoadingMore {
                    ProgressView()
                        .controlSize(.small)
                }
            }
        }
        .disabled(model.isLoadingMore)
        .accessibilityIdentifier("completed-show-more")
    }
}

/// A day of the Completed list (``CompletedSchedule``): "Today  11 Mar", "Yesterday
/// 10 Mar", "Monday  9 Mar", then "27 February  Fri" (with the year when it is not this
/// year's). VoiceOver reads it as one heading, short dates in full.
struct CompletedDayHeading: View {
    let day: CalendarDay
    let today: CalendarDay

    @Environment(\.calendar) private var calendar

    var body: some View {
        if let date = day.start(in: calendar) {
            let title = CompletedSchedule.title(for: day, today: today)
            ListHeading(titleText(title, date), detail: detailText(title, date))
            .accessibilityIdentifier("completed-day-\(day)")
        }
    }

    private func titleText(_ title: CompletedDayTitle, _ date: Date) -> Text {
        switch title {
        case .today:
            Text("Today", tableName: "Completed")
        case .yesterday:
            Text("Yesterday", tableName: "Completed")
        case .weekday:
            Text(date, format: .dateTime.weekday(.wide))
        case let .date(showsYear):
            showsYear
                ? Text(date, format: .dateTime.day().month(.wide).year())
                : Text(date, format: .dateTime.day().month(.wide))
        }
    }

    private func detailText(_ title: CompletedDayTitle, _ date: Date) -> Text {
        switch title {
        case .today, .yesterday, .weekday:
            Text(date, format: .dateTime.day().month(.abbreviated))
                .accessibilityLabel(Text(date, format: .dateTime.day().month(.wide)))
        case .date:
            Text(date, format: .dateTime.weekday(.abbreviated))
                .accessibilityLabel(Text(date, format: .dateTime.weekday(.wide)))
        }
    }
}
