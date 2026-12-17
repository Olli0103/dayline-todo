import OpenTodoDesignSystem
import OpenTodoExtensionBridge
import OpenTodoModel
import SwiftUI
import WidgetKit

/// The Today widget's Home Screen, desktop and Notification Center sizes.
enum TodayWidgetSize: String, CaseIterable, Sendable {
    case small, medium, large

    /// The most rows the size ever lists; fewer when they do not fit
    /// (``TodayWidgetContentView``).
    var mostRows: Int {
        switch self {
        case .small, .medium: 3
        case .large: 8
        }
    }
}

/// What the Today widget draws in its Home Screen, desktop and Notification Center sizes:
/// "Today" with the open count, the rows and "N more" (WP-51).
///
/// It lists as many rows as fit the widget's height at the current text size (issue #392):
/// the header shows the count. When at least one row fits, the remaining rows are
/// left out and counted in "N more". Before, a fixed number of rows per size could be
/// taller than the widget, which then cut off the header at the top and "N more" at the
/// bottom.
///
/// Compiled into the widget extension, which draws it, and into the app, whose screen
/// snapshot tests draw it at the widget sizes (the extension itself hosts no tests). The
/// completion circle's button belongs to the extension (`CompleteTaskWidgetIntent`), so the
/// extension passes it in.
struct TodayWidgetContentView<CompleteButton: View>: View {
    let content: WidgetTodayContent
    let date: Date
    let size: TodayWidgetSize
    /// Where the "Widgets" strings are: the widget extension, which is the main bundle
    /// there.
    var bundle: Bundle = .main
    var calendar: Calendar = .autoupdatingCurrent
    /// The button around the circle of a task the widget can complete, or reopen while the
    /// app has not taken the completion in.
    @ViewBuilder let completeButton: (WidgetTodayContent.Row, AnyView) -> CompleteButton

    var body: some View {
        Group {
            switch content.status {
            case .notReady:
                message(Text("Open OpenTodo to show Today here.", tableName: "Widgets", bundle: bundle))
            case .signedOut:
                message(Text("Sign in to OpenTodo to see Today.", tableName: "Widgets", bundle: bundle))
            case .ready where content.rows.isEmpty:
                VStack(alignment: .leading, spacing: 6) {
                    header
                    TodayWidgetAge(content: content, date: date, bundle: bundle, calendar: calendar)
                    // Too old to know: not "nothing planned".
                    if content.freshness != .outdated { TodayWidgetEmpty() }
                }
            case .ready:
                // The first list that fits the height: the most rows first, then one row
                // fewer each time. The header alone already reports the full count (#38).
                ViewThatFits(in: .vertical) {
                    ForEach(rowCounts, id: \.self) { count in
                        list(rows: count)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// The numbers of rows to try, the most first.
    private var rowCounts: [Int] {
        Array((0...min(size.mostRows, content.rows.count)).reversed())
    }

    private var header: some View {
        TodayWidgetHeader(content: content, showsAdd: size != .small, bundle: bundle)
    }

    /// The header, the first `count` rows and, when tasks are left out, "N more".
    private func list(rows count: Int) -> some View {
        let more = content.rows.count - count + max(0, content.openCount - openRows)
        return VStack(alignment: .leading, spacing: 6) {
            header
            TodayWidgetAge(content: content, date: date, bundle: bundle, calendar: calendar)
            ForEach(content.rows.prefix(count)) { row in
                TodayWidgetRow(
                    row: row, link: content.link(to: row), date: date, compact: size == .small, bundle: bundle, calendar: calendar,
                    completeButton: completeButton)
            }
            if count > 0 && more > 0 {
                Text("\(more) more", tableName: "Widgets", bundle: bundle)
                    .font(.caption)
                    .foregroundStyle(.secondaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
        }
    }

    private func message(_ text: Text) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            Spacer(minLength: 0)
            text
                .font(.subheadline)
                .foregroundStyle(.secondaryText)
            Spacer(minLength: 0)
        }
    }

    /// Open rows the widget has (the count can include tasks the app did not send).
    private var openRows: Int {
        content.rows.count { !$0.isCompleted }
    }
}

/// How old the list is, when it is not of today: "As of …" while it still covers today, or
/// the request to open the app. Nothing otherwise.
struct TodayWidgetAge: View {
    let content: WidgetTodayContent
    let date: Date
    var bundle: Bundle = .main
    var calendar: Calendar = .autoupdatingCurrent

    @Environment(\.locale) private var locale

    var body: some View {
        switch content.freshness {
        case .current: EmptyView()
        case .earlierDay:
            if let time = content.updatedText(at: date, locale: locale, calendar: calendar) {
                line(Text("As of \(time)", tableName: "Widgets", bundle: bundle))
            }
        case .outdated:
            line(Text("Open the app to update Today.", tableName: "Widgets", bundle: bundle), lines: 2)
        }
    }

    private func line(_ text: Text, lines: Int = 1) -> some View {
        text
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(lines)
            .minimumScaleFactor(0.8)
    }
}

/// "Today" with the number of open tasks, and an Add button on the larger sizes.
private struct TodayWidgetHeader: View {
    let content: WidgetTodayContent
    let showsAdd: Bool
    let bundle: Bundle

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            // Measure the words and digits together, leaving Add its own target. The
            // vertical fallback can scale each line independently on narrow widgets.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) { heading }
                VStack(alignment: .leading, spacing: 0) { heading }
            }
            .accessibilityElement(children: .combine)
            if showsAdd || !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            if showsAdd, content.status == .ready {
                Link(destination: ExtensionLink.quickAdd.url) {
                    Image(systemName: "plus.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.tint)
                        .widgetAccentable()
                }
                .accessibilityLabel(Text("Add Task", tableName: "Widgets", bundle: bundle))
            }
        }
        // Keep the day and count readable together even on a small widget at AX sizes.
        .minimumScaleFactor(0.5)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var heading: some View {
        Text("Today", tableName: "Widgets", bundle: bundle)
            .font(.headline)
            .foregroundStyle(.tint)
            .widgetAccentable()
            .lineLimit(1)
        if content.status == .ready {
            Text(content.openCount, format: .number)
                .font(.headline)
                .foregroundStyle(.secondaryText)
                .lineLimit(1)
                .contentTransition(.numericText())
        }
    }
}

/// One task: the completion circle (a button) and the title with its due line (a link to
/// the task).
private struct TodayWidgetRow<CompleteButton: View>: View {
    let row: WidgetTodayContent.Row
    /// The row's task in the account the list was drawn for (``WidgetTodayContent/link(to:)``).
    let link: ExtensionLink
    let date: Date
    let compact: Bool
    let bundle: Bundle
    let calendar: Calendar
    let completeButton: (WidgetTodayContent.Row, AnyView) -> CompleteButton

    @Environment(\.locale) private var locale

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            circle
                // Tinted and clear Home Screens draw in two colours: the circle is the
                // row's control, so it takes the accent.
                .widgetAccentable()
            Link(destination: link.url) {
                VStack(alignment: .leading, spacing: 1) {
                    // Never the stored value of an encrypted title (``TaskTitlePresentation``).
                    Text(taskTitle: row.title, locale: locale)
                        .font(compact ? .caption : .subheadline)
                        .lineLimit(compact ? 1 : 2)
                        .strikethrough(row.isCompleted)
                        // Colours, not the hierarchical styles: inside a Link those resolve
                        // to levels of the tint where the link is styled (the app's snapshots).
                        .foregroundStyle(
                            row.isCompleted ? AnyShapeStyle(.secondaryText) : AnyShapeStyle(Color.primary))
                        .multilineTextAlignment(.leading)

                    if !compact, let due = dueText {
                        Text(verbatim: due.text)
                            .font(.caption2)
                            .foregroundStyle(
                                due.isOverdue ? AnyShapeStyle(StatusTint(.overdue)) : AnyShapeStyle(.secondaryText))
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // Hidden where the system hides private content (a locked device).
                .privacySensitive()
            }
            // The circle shows the priority as a colour only.
            .accessibilityValue(Text(verbatim: spokenPriority))
            PriorityCue(priority: row.priority, isCompleted: row.isCompleted)
                .font(.caption2)
        }
    }

    /// "Priority 1" for an open task that has one, otherwise empty.
    private var spokenPriority: String {
        guard !row.isCompleted else { return "" }
        return PriorityPresentation(priority: row.priority, locale: locale)?.accessibilityLabel ?? ""
    }

    /// How far the circle's tap area reaches beyond the symbol: up to the title on one side
    /// and into the widget's margin on the other, and no further up and down than half the
    /// space to the next row's. The layout does not change.
    private static var hitInsets: EdgeInsets { EdgeInsets(top: 3, leading: 12, bottom: 3, trailing: 8) }

    @ViewBuilder private var circle: some View {
        let presentation = CompletionPresentation(isCompleted: row.isCompleted, priority: row.priority, locale: locale)
        let image = Image(systemName: row.canComplete ? presentation.symbolName : "repeat.circle")
            .font(compact ? .body : .title3)
            .foregroundStyle(Self.style(tint: presentation.tint, isCompleted: row.isCompleted))
        if row.canComplete {
            let insets = Self.hitInsets
            completeButton(row, AnyView(image.padding(insets).contentShape(.rect)))
                .padding(
                    EdgeInsets(
                        top: -insets.top, leading: -insets.leading, bottom: -insets.bottom, trailing: -insets.trailing))
        } else if row.isCompleted {
            image.accessibilityLabel(Text("Completed", tableName: "Widgets", bundle: bundle))
        } else {
            image.accessibilityLabel(Text("Repeats", tableName: "Widgets", bundle: bundle))
        }
    }

    /// The due line: overdue in words, otherwise the time (Today is the list's own day).
    private var dueText: DuePresentation? {
        guard let due = row.due else { return nil }
        let presentation = DuePresentation(
            due: due, now: date, calendar: calendar, locale: locale, isCompleted: row.isCompleted,
            omittingDay: CalendarDay(date, in: calendar))
        return presentation.isImpliedByContext ? nil : presentation
    }

    /// The iPhone's `CompletionButton` colours: the priority colour when tinted, otherwise
    /// neutral when open and the accent colour when done.
    private static func style(tint: PriorityPresentation.Tint?, isCompleted: Bool) -> AnyShapeStyle {
        if let tint { return AnyShapeStyle(PriorityTint(tint)) }
        return isCompleted ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary)
    }
}

/// Nothing left for today.
private struct TodayWidgetEmpty: View {
    @Environment(\.locale) private var locale

    var body: some View {
        let empty = EmptyStatePresentation(.today, locale: locale)
        VStack(alignment: .leading, spacing: 4) {
            Spacer(minLength: 0)
            Image(systemName: empty.symbolName)
                .font(.title2)
                .foregroundStyle(.tint)
            Text(verbatim: empty.title)
                .font(.subheadline)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}
