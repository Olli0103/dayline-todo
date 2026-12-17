#if canImport(SwiftUI)
import OpenTodoModel
import SwiftUI

/// A due date in words, with a symbol, and red only as an addition for overdue
/// (docs/design.md: overdue is always stated in text, never by colour alone). The red
/// is ``StatusTint`` (``StatusRole/overdue``), which keeps 4.5:1 contrast in every
/// mode; any other due is ``SecondaryText`` (4.5:1 too). On a selected row both give
/// way to the selected-row foreground (``RowTint``).
///
/// Reads the viewer's calendar, time zone and locale from the environment
/// (`\.calendar`, `\.locale`), and the account's day start
/// (``EnvironmentValues/accountDayStartMinutes``). Pass `now` explicitly; screens refresh it (for example
/// with a `MinuteTimeline`) so "Today" turns into "Overdue since yesterday" at the day start.
/// See ``DuePresentation`` for the rules.
public struct DueLabel: View {
    private let due: Due?
    private let now: Date
    private let isCompleted: Bool
    private let fixedPresentation: DuePresentation?
    private let fixedText: String?

    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.accountDayStartMinutes) private var dayStartMinutes

    public init(due: Due, now: Date = Date(), isCompleted: Bool = false) {
        self.due = due
        self.now = now
        self.isCompleted = isCompleted
        fixedPresentation = nil
        fixedText = nil
    }

    /// Shows a presentation computed by the caller (``TaskRow`` passes one that
    /// leaves out what the list already says), with `text` instead of its
    /// ``DuePresentation/displayText`` when given (its short form).
    init(presentation: DuePresentation, text: String? = nil) {
        due = nil
        now = Date()
        isCompleted = false
        fixedPresentation = presentation
        fixedText = text
    }

    private var computedPresentation: DuePresentation? {
        due.map {
            DuePresentation(
                due: $0, now: now, calendar: calendar, locale: locale, isCompleted: isCompleted,
                dayStartMinutes: dayStartMinutes)
        }
    }

    public var body: some View {
        if let presentation = fixedPresentation ?? computedPresentation {
            Label {
                Text(verbatim: fixedText ?? presentation.displayText)
                    .fontWeight(presentation.overdueGroupText != nil ? .medium : (presentation.isOverdue ? .semibold : nil))
            } icon: {
                Image(systemName: presentation.symbolName)
            }
            .taskRowFont(.subheadline)
            .foregroundStyle(presentation.isOverdue ? AnyShapeStyle(RowTint(.overdue)) : AnyShapeStyle(.secondaryText))
            .typesettingLanguage(locale.language)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: presentation.accessibilityLabel))
        }
    }
}
#endif
