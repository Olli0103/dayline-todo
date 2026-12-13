import Foundation
import OpenTodoModel

/// What an event's row says about its time (issue #322), before the app puts it into
/// words from its `CalendarEvents` String Catalog (`CalendarEventText` in the app). Pure,
/// so the rule is tested on Linux.
public enum CalendarEventTimeLine: Hashable, Sendable {
    /// "All day".
    case allDay
    /// "All day · Day 2 of 3": a day of an event over several days.
    case allDayOfSeveral(CalendarEventDayPosition)
    /// "09:00 – 10:30" (the locale's interval format), or one time for an event without
    /// length (`start == end`).
    case range(start: Date, end: Date)
    /// "From 22:30": begins this day, ends on a later one.
    case from(Date)
    /// "Until 06:15": began on an earlier day, ends this day.
    case until(Date)

    public init(_ occurrence: CalendarEventOccurrence) {
        switch occurrence.span {
        case .allDay:
            self = occurrence.position.map { .allDayOfSeveral($0) } ?? .allDay
        case let .timed(start, end): self = .range(start: start, end: end)
        case let .starts(at): self = .from(at)
        case let .ends(at): self = .until(at)
        }
    }
}

/// How the app opens an event in Calendar when its row is tapped (issue #322). Read-only:
/// the app never changes an event.
public enum CalendarEventLink {
    /// Where Calendar is opened.
    public enum Platform: Sendable {
        case iPhone
        case mac
    }

    /// - **iPhone:** Calendar's `calshow:` address, at the event's start (seconds since
    ///   2001-01-01): Calendar opens on that day and time.
    /// - **Mac:** Calendar's `ical://ekevent/<id>?method=show&options=more` address, which
    ///   shows the event itself; the `calshow:` address without an identifier. When Calendar
    ///   does not answer it, the app opens Calendar.
    ///
    /// Neither address is documented by Apple; both are what Calendar answers on the
    /// current systems, and the owner checks them on the devices (issue #288).
    public static func url(
        for event: CalendarEvent, platform: Platform, calendar: Calendar
    ) -> URL? {
        switch platform {
        case .iPhone:
            return dayURL(for: event, calendar: calendar)
        case .mac:
            guard let identifier = event.itemIdentifier, !identifier.isEmpty,
                let encoded = identifier.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(["-"]))
            else { return dayURL(for: event, calendar: calendar) }
            return URL(string: "ical://ekevent/\(encoded)?method=show&options=more")
        }
    }

    /// `calshow:<seconds since 2001-01-01>` at the event's start.
    public static func dayURL(for event: CalendarEvent, calendar: Calendar) -> URL? {
        guard let start = event.start(in: calendar) else { return nil }
        return URL(string: "calshow:\(Int(start.timeIntervalSinceReferenceDate.rounded(.down)))")
    }
}

/// The keys of the app's `CalendarEvents` String Catalog that the views build from these
/// presentations and the setting; `CalendarEventStringsTests` (Linux) checks that each has
/// English and German text.
public enum CalendarEventText {
    public static let localizationKeys: [String] = [
        // Rows.
        "All day",
        "All day · Day %lld of %lld",
        "From %@",
        "Until %@",
        "Untitled event",
        "Calendar event: %@, %@, calendar %@",
        "Opens the event in Calendar",
        // The setting.
        "Calendar Events",
        "Show Calendar Events",
        "Calendars",
        "%lld of %lld",
        "Allow Calendar Access…",
        "Open Settings",
        "Choose the calendars whose events appear in Today and Upcoming.",
        "Your calendars' events appear above your tasks in Today and Upcoming, read-only. Dayline reads them on this device and never sends them anywhere.",
        "Dayline can't read your calendars: calendar access is off. Allow full access in the system Settings.",
        "Dayline can only add events, not read them. Allow full access in the system Settings.",
        "Calendar access isn't allowed on this device.",
        "Dayline needs access to your calendars to show their events.",
        "No calendar is chosen, so no events are shown.",
        // The Privacy page.
        "Calendar events",
        "Only on this device",
        "Read from this device's calendars to show them in Today and Upcoming. Never sent to your server.",
    ]
}
