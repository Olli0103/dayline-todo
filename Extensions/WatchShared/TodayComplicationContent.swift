import OpenTodoWatchBridge
import SwiftUI
import WidgetKit

/// What the Today complication draws in each family (audit G-20): the number of open tasks
/// in the circular and the corner family, the next tasks in the rectangular one, one line in
/// the inline one. Signed out on the iPhone, or with its sample data, it shows no task and asks
/// to sign in; before the first Today, or with one too old for today, it asks to open Dayline
/// on the iPhone.
///
/// - **Privacy.** Titles are `.privacySensitive()`, so the system hides them while the Watch is
///   locked, and in Always On (wrist down) they are redacted as in the Watch app (audit G-5).
///   The count is not a secret and stays.
/// - **Text sizes.** Text is never shrunk: the rectangular family leaves out task lines that
///   do not fit (`ViewThatFits`), and a count above 99 reads "99+". VoiceOver reads the whole
///   count and each overdue task as "Overdue: …", never only a symbol.
///
/// Compiled into the complication extension, which draws it, and into the Watch app, whose
/// snapshot tests draw it (the extension hosts no tests). Its strings are in the WatchShared
/// table, which both bundles have.
struct TodayComplicationContent: View {
    let display: WatchComplicationSnapshot.Display
    let family: WidgetFamily

    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular: circular
            case .accessoryCorner: corner
            case .accessoryInline: inline
            default: rectangular
            }
        }
        // Always On: titles hidden, as in the Watch app (audit G-5).
        .redacted(reason: isLuminanceReduced ? .privacy : [])
    }

    // MARK: - Circular and corner: the count

    private var circular: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 0) {
                if case let .day(day) = display, day.openCount > 0 {
                    Image(systemName: "checklist")
                        .font(.caption2.weight(.semibold))
                    WatchComplicationCount(day.openCount)
                        .font(.title3.weight(.semibold))
                } else {
                    symbol
                        .font(.title3.weight(.semibold))
                }
            }
            .widgetAccentable()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary)
    }

    private var corner: some View {
        Group {
            if case let .day(day) = display, day.openCount > 0 {
                WatchComplicationCount(day.openCount)
            } else {
                symbol
            }
        }
        .font(.title2.weight(.semibold))
        .widgetAccentable()
        .widgetLabel {
            Self.cornerLabel(for: display)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary)
    }

    /// The corner's curved label: "Today", or the app's name in the empty states.
    static func cornerLabel(for display: WatchComplicationSnapshot.Display) -> Text {
        switch display {
        case .day: Text("Today", tableName: "WatchShared")
        case .signIn, .openPhone: Text(verbatim: "Dayline")
        }
    }

    /// The symbol when there is no count to show.
    private var symbol: Image {
        switch display {
        case .day: Image(systemName: "checkmark")
        case .signIn: Image(systemName: "person.crop.circle")
        case .openPhone: Image(systemName: "iphone")
        }
    }

    // MARK: - Inline: one line

    private var inline: some View {
        Label {
            switch display {
            case let .day(day) where day.openCount > 0:
                Text("Today: \(day.openCount) open", tableName: "WatchShared")
            case .day:
                Text("Today: nothing open", tableName: "WatchShared")
            case .signIn, .openPhone:
                message
            }
        } icon: {
            Image(systemName: "checklist")
        }
    }

    // MARK: - Rectangular: the next tasks

    @ViewBuilder
    private var rectangular: some View {
        // As many task lines as fit at the text size; never shrunk (audit H-4).
        switch display {
        case let .day(day):
            ViewThatFits(in: .vertical) {
                rectangular(day, lines: 3)
                rectangular(day, lines: 2)
                rectangular(day, lines: 1)
                rectangular(day, lines: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case .signIn, .openPhone:
            // The request whole, under the app's name when there is room; at the largest
            // sizes without the name, and cut short only when even that does not fit.
            ViewThatFits(in: .vertical) {
                VStack(alignment: .leading, spacing: 1) {
                    header
                    wrappingMessage
                }
                .fixedSize(horizontal: false, vertical: true)
                wrappingMessage
                message
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func rectangular(_ day: WatchComplicationSnapshot.Day, lines: Int) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            header
            if !day.next.isEmpty {
                ForEach(day.next.prefix(lines)) { item in
                    WatchComplicationTaskLine(item: item)
                }
            } else if lines > 0 {
                Text("Nothing open", tableName: "WatchShared")
                    .foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The empty states' request on as many lines as it takes.
    private var wrappingMessage: some View {
        message
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// "Today" and the count, or the app's name in the empty states.
    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if case let .day(day) = display {
                Text("Today", tableName: "WatchShared")
                Spacer(minLength: 0)
                WatchComplicationCount(day.openCount)
            } else {
                Text(verbatim: "Dayline")
                Spacer(minLength: 0)
            }
        }
        .font(.headline)
        .lineLimit(1)
        .widgetAccentable()
        .accessibilityElement(children: .ignore)
        // The count in words; in the empty states the name, as the request follows.
        .accessibilityLabel(isDay ? summary : Text(verbatim: "Dayline"))
    }

    private var isDay: Bool {
        if case .day = display { true } else { false }
    }

    // MARK: - Words

    /// The empty states' request.
    private var message: Text {
        switch display {
        case .signIn: Text("Sign in on iPhone", tableName: "WatchShared")
        default: Text("Open Dayline on iPhone", tableName: "WatchShared")
        }
    }

    /// What VoiceOver reads for the count or the empty state.
    private var summary: Text {
        switch display {
        case let .day(day) where day.openCount > 0:
            Text("\(day.openCount) open tasks today", tableName: "WatchShared")
        case .day:
            Text("No open tasks today", tableName: "WatchShared")
        case .signIn, .openPhone:
            message
        }
    }
}

/// The open count; above 99 "99+", so it is never shrunk to fit.
struct WatchComplicationCount: View {
    let count: Int

    init(_ count: Int) {
        self.count = count
    }

    var body: some View {
        if count > 99 {
            Text(verbatim: "99+")
        } else {
            Text(count, format: .number)
        }
    }
}

/// One task line of the rectangular complication: a circle, or a filled exclamation mark when it
/// is overdue, and the title, hidden while the Watch is locked and in Always On.
struct WatchComplicationTaskLine: View {
    let item: WatchComplicationSnapshot.Item

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: item.isOverdue ? "exclamationmark.circle.fill" : "circle")
                .font(.caption2)
                .foregroundStyle(item.isOverdue ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
            Text(verbatim: item.title)
                .lineLimit(1)
                .privacySensitive()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            item.isOverdue
                ? Text("Overdue: \(item.title)", tableName: "WatchShared")
                : Text(verbatim: item.title))
    }
}

/// The Smart Stack's card of a task due at a time (audit G-20): its time and title. When the
/// task is done or moved by now, the card shows Today as the rectangular complication does.
struct DueTaskCardContent: View {
    let item: WatchComplicationSnapshot.Item?
    /// What Today shows, for a card whose task is gone.
    let display: WatchComplicationSnapshot.Display

    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    var body: some View {
        Group {
            if let item, let dueAt = item.dueAt {
                ViewThatFits(in: .vertical) {
                    card(item, dueAt: dueAt, lines: 2)
                    card(item, dueAt: dueAt, lines: 1)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                TodayComplicationContent(display: display, family: .accessoryRectangular)
            }
        }
        // Always On: the title hidden, as in the Watch app (audit G-5).
        .redacted(reason: isLuminanceReduced ? .privacy : [])
    }

    private func card(_ item: WatchComplicationSnapshot.Item, dueAt: Date, lines: Int) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            // "Due 6:00 PM", or only the time where the words do not fit on one line.
            ViewThatFits(in: .horizontal) {
                dueLabel(Text("Due \(time(dueAt))", tableName: "WatchShared"))
                dueLabel(time(dueAt))
            }
            .font(.headline)
            .widgetAccentable()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Due \(time(dueAt))", tableName: "WatchShared"))
            Text(verbatim: item.title)
                .lineLimit(lines)
                .fixedSize(horizontal: false, vertical: true)
                .privacySensitive()
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private func time(_ date: Date) -> Text {
        Text(date, format: Date.FormatStyle(date: .omitted, time: .shortened))
    }

    private func dueLabel(_ text: Text) -> some View {
        Label {
            text.lineLimit(1)
        } icon: {
            Image(systemName: "clock")
        }
    }
}
