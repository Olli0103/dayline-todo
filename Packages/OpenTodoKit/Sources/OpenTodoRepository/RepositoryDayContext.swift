import Foundation
import OpenTodoModel

extension Repository {
    /// The account's day as this repository's lists count it (``DayContext``): the day start
    /// it applies (``dayStartMinutes``) on `now` in the zone of `calendars`, sent again on
    /// every ``dayChanges()`` (the day start passed, the day start or the zone changed) and
    /// every change of `calendars`.
    ///
    /// A model that names today without depending on its rows (Upcoming's today and week
    /// strip, the Completed headings) reads it from here, so it never pairs the day start of
    /// one moment with the clock or zone of another (audit C-1).
    public func dayContexts(
        calendars: CalendarProvider = .system, now: @escaping @Sendable () -> Date = { Date() }
    ) -> DayContextSource {
        DayContextSource(
            calendars: calendars, now: now, dayStartMinutes: { self.dayStartMinutes }, changes: { self.dayChanges() })
    }
}
