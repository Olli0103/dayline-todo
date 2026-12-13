import Foundation
import OpenTodoModel

/// Invented device calendars and events (issue #322), for previews, the snapshot tests and
/// the prototype's calendar events. No real calendar data: the names, times and colours
/// are made up, and nothing is read from a device.
extension Fixtures {
    /// The invented calendars of the sample device.
    public enum SampleCalendar: String, CaseIterable, Sendable {
        case personal
        case work
        case family
        /// Turned off in ``calendarEventsHiddenCalendars``: its event is never listed.
        case holidays

        public var id: String { "fixture-calendar-\(rawValue)" }

        /// Invented colours, as `#rrggbb`.
        public var color: String {
            switch self {
            case .personal: "#e64980"
            case .work: "#1c7ed6"
            case .family: "#2f9e44"
            case .holidays: "#f59f00"
            }
        }

        func title(_ language: FixtureLanguage) -> String {
            switch (self, language) {
            case (.personal, .english): "Personal"
            case (.personal, .german): "Privat"
            case (.work, .english): "Work"
            case (.work, .german): "Arbeit"
            case (.family, .english): "Family"
            case (.family, .german): "Familie"
            case (.holidays, .english): "Holidays"
            case (.holidays, .german): "Feiertage"
            }
        }

        func sourceTitle(_ language: FixtureLanguage) -> String {
            switch (self, language) {
            case (.personal, .english): "On this device"
            case (.personal, .german): "Auf diesem Gerät"
            case (_, .english): "Example account"
            case (_, .german): "Beispielkonto"
            }
        }
    }

    /// The sample device's calendars, in the order EventKit might list them.
    public static func deviceCalendars(_ language: FixtureLanguage = .english) -> [DeviceCalendar] {
        SampleCalendar.allCases.map { calendar in
            DeviceCalendar(
                id: calendar.id, title: calendar.title(language), sourceTitle: calendar.sourceTitle(language),
                color: calendar.color)
        }
    }

    /// The calendar the sample settings turn off.
    public static let calendarEventsHiddenCalendars: Set<String> = [SampleCalendar.holidays.id]

    /// Invented events around `now`, in `calendar`'s zone:
    ///
    /// - today: an all-day event, a meeting already over and an appointment this afternoon;
    /// - tomorrow: a call set up in New York's zone (shown at the viewer's time) and a night
    ///   train from 22:30 to 06:15 the day after (listed on both days);
    /// - the day after tomorrow to four days from now: an all-day trip over three days;
    /// - today, in the calendar that the sample settings turn off: a holiday.
    public static func calendarEvents(
        _ language: FixtureLanguage = .english,
        now: Date = referenceDate,
        calendar: Calendar = referenceCalendar
    ) -> [CalendarEvent] {
        let english = language == .english
        let today = CalendarDay(now, in: calendar)
        var newYork = Calendar(identifier: .gregorian)
        newYork.timeZone = TimeZone(identifier: "America/New_York") ?? calendar.timeZone

        func at(_ day: CalendarDay, _ hour: Int, _ minute: Int = 0, in zone: Calendar? = nil) -> Date {
            let zone = zone ?? calendar
            return zone.date(
                from: DateComponents(year: day.year, month: day.month, day: day.day, hour: hour, minute: minute))
                ?? now
        }

        func event(
            _ name: String, _ sample: SampleCalendar, _ title: String, _ time: CalendarEventTime
        ) -> CalendarEvent {
            CalendarEvent(
                id: "fixture-\(language.rawValue)-event-\(name)", itemIdentifier: "fixture-event-\(name)",
                calendarID: sample.id, calendarTitle: sample.title(language), title: title, time: time,
                color: sample.color)
        }

        let tomorrow = today.adding(days: 1)
        return [
            event(
                "recycling", .personal, english ? "Recycling collection" : "Altpapier-Abholung",
                .allDay(first: today, last: today)),
            event(
                "stand-up", .work, english ? "Team stand-up" : "Teambesprechung",
                .timed(start: at(today, 9, 30), end: at(today, 9, 45))),
            event(
                "dentist", .personal, english ? "Dentist" : "Zahnarzt",
                .timed(start: at(today, 15), end: at(today, 16))),
            event(
                "holiday", .holidays, english ? "Spring holiday" : "Frühlingsfest",
                .allDay(first: today, last: today)),
            event(
                "new-york-call", .work, english ? "Call with the New York office" : "Telefonat mit dem Büro in New York",
                .timed(start: at(tomorrow, 9, in: newYork), end: at(tomorrow, 10, in: newYork))),
            event(
                "night-train", .family, english ? "Night train to the coast" : "Nachtzug an die Küste",
                .timed(start: at(tomorrow, 22, 30), end: at(today.adding(days: 2), 6, 15))),
            event(
                "trip", .family, english ? "Trip to the coast" : "Ausflug an die Küste",
                .allDay(first: today.adding(days: 2), last: today.adding(days: 4))),
        ]
    }
}
