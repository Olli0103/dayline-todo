import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The names of the When choices, from the `When` String Catalog (When.xcstrings).
///
/// The keys are literals, so Xcode keeps them in the catalog. They are the same keys as
/// ``WhenChoice/titleKey``; `WhenStringsTests` (Linux) checks that each has English and
/// German text and builds the VoiceOver label from the German one.
extension WhenChoice {
    /// The name as a `Text`. A calendar date has no name; it is shown by its date.
    var title: Text {
        switch self {
        case .today: Text("Today", tableName: "When")
        case .thisEvening: Text("This Evening", tableName: "When")
        case .tomorrow: Text("Tomorrow", tableName: "When")
        case .weekend: Text("Weekend", tableName: "When")
        case .nextWeek: Text("Next Week", tableName: "When")
        case .someday: Text("Someday", tableName: "When")
        case let .date(day): Text(verbatim: day.description)
        case .noDate: Text("No Date", tableName: "When")
        }
    }

    /// The name as a string, for the VoiceOver label (``WhenPlanner/accessibilityLabel(for:title:locale:)``).
    func localizedTitle(locale: Locale) -> String {
        switch self {
        case .today: String(localized: "Today", table: "When", locale: locale)
        case .thisEvening: String(localized: "This Evening", table: "When", locale: locale)
        case .tomorrow: String(localized: "Tomorrow", table: "When", locale: locale)
        case .weekend: String(localized: "Weekend", table: "When", locale: locale)
        case .nextWeek: String(localized: "Next Week", table: "When", locale: locale)
        case .someday: String(localized: "Someday", table: "When", locale: locale)
        case let .date(day): day.description
        case .noDate: String(localized: "No Date", table: "When", locale: locale)
        }
    }

    // MARK: - Undo (issue #121)

    // The keys are the same as ``WhenChoice/undoTextKey`` and
    // ``WhenChoice/undoActionNameKey``; `WhenStringsTests` checks that each has English
    // and German text.

    /// What the iPhone's undo toast says after this choice (``UndoAction/scheduled(_:)``):
    /// "Moved to Tomorrow", "Moved to Tue 8 Dec".
    var undoText: Text {
        switch self {
        case .today: Text("Moved to Today", tableName: "When")
        case .thisEvening: Text("Moved to This Evening", tableName: "When")
        case .tomorrow: Text("Moved to Tomorrow", tableName: "When")
        case .weekend: Text("Moved to the Weekend", tableName: "When")
        case .nextWeek: Text("Moved to Next Week", tableName: "When")
        case .someday: Text("Moved to Someday", tableName: "When")
        case let .date(day): Text("Moved to \(Self.shortDate(day, locale: .current))", tableName: "When")
        case .noDate: Text("Due date removed", tableName: "When")
        }
    }

    /// The Mac's undo action name after this choice: Edit › Undo Move to Tomorrow.
    var undoActionName: String {
        switch self {
        case .today: String(localized: "Move to Today", table: "When")
        case .thisEvening: String(localized: "Move to This Evening", table: "When")
        case .tomorrow: String(localized: "Move to Tomorrow", table: "When")
        case .weekend: String(localized: "Move to the Weekend", table: "When")
        case .nextWeek: String(localized: "Move to Next Week", table: "When")
        case .someday: String(localized: "Move to Someday", table: "When")
        case .date: String(localized: "Move to Date", table: "When")
        case .noDate: String(localized: "Remove Due Date", table: "When")
        }
    }

    /// "Tue 8 Dec" / "Di. 8. Dez." (``WhenPlanner/shortDate(_:locale:)``), in the device's
    /// calendar: the toast has no window calendar at hand.
    private static func shortDate(_ day: CalendarDay, locale: Locale) -> String {
        WhenPlanner(now: Date(), calendar: .current).shortDate(day, locale: locale)
    }

    /// The symbol's colour. Decorative: the name says what the choice is. Only the sun
    /// and the moon keep a colour of their own (they mean the day and the evening); the
    /// other choices are in the accent the user chose, so they don't compete with the
    /// status colours (design review W-4). The accent is `.tint`, set by
    /// `View.appAccent()`, not the asset catalog's accent colour, which is the system blue
    /// (issue #296).
    var tint: AnyShapeStyle {
        switch self {
        case .today: AnyShapeStyle(Color.orange)
        case .thisEvening: AnyShapeStyle(Color.indigo)
        case .tomorrow, .weekend, .nextWeek, .someday, .date: AnyShapeStyle(.accentText)
        case .noDate: AnyShapeStyle(.secondary)
        }
    }
}
