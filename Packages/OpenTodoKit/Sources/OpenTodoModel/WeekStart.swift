import Foundation

/// The first day of the week: the account's `user_prefs.week_start`.
///
/// "`week_start` string: `"system"`, `"mon"`, `"sun"` or `"sat"`" (upstream docs/sync.md
/// v1.15.0, "Schema (v1)"); "Week starts on: System, Monday, Sunday or Saturday"
/// (docs/settings-app.md). `user_prefs` arrives only through sync; this client reads it
/// (``Repository/weekStart()`` in OpenTodoRepository) and never writes it: the setting is
/// changed in the web app.
///
/// Used by the When picker's **Next Week**: "the first day of next week (Monday unless you
/// start your week on Sunday or Saturday)" (docs/quick-add.md).
public enum WeekStart: Hashable, Sendable {
    /// The device calendar's first weekday. Also what an account without the setting reads.
    case system
    case monday
    case sunday
    case saturday

    /// Reads a `user_prefs.week_start` value; anything unknown is ``system``, as upstream
    /// reads an unknown value ("a client reads an unknown value … as `"system"`").
    public init(wireValue: String) {
        switch wireValue {
        case "mon": self = .monday
        case "sun": self = .sunday
        case "sat": self = .saturday
        default: self = .system
        }
    }

    /// The first weekday (1 = Sunday … 7 = Saturday, as `Calendar` counts).
    public func firstWeekday(in calendar: Calendar) -> Int {
        switch self {
        case .system: calendar.firstWeekday
        case .monday: 2
        case .sunday: 1
        case .saturday: 7
        }
    }
}
