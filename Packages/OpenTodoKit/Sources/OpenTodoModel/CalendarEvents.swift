import Foundation

// Calendar events in Today and Upcoming (issue #322, owner decision 2026-12-10): like
// Things, the day's events from the device's own calendars sit above the tasks. They are
// read on the device (EventKit, in the app) and never sent anywhere; the server knows
// nothing about them. This file holds the values and the one rule of which events a day
// lists and in what order. Pure, so it is tested on Linux.

/// A calendar on this device (EventKit's `EKCalendar`), as the calendar picker lists it.
public struct DeviceCalendar: Identifiable, Hashable, Sendable {
    /// EventKit's `calendarIdentifier`.
    public var id: String
    /// The calendar's name ("Work").
    public var title: String
    /// The account it belongs to ("iCloud", "On My iPhone"), to group the picker.
    public var sourceTitle: String
    /// The calendar's colour as `#rrggbb`, `nil` when it has none.
    public var color: String?

    public init(id: String, title: String, sourceTitle: String, color: String? = nil) {
        self.id = id
        self.title = title
        self.sourceTitle = sourceTitle
        self.color = color
    }
}

/// When an event takes place.
public enum CalendarEventTime: Hashable, Sendable {
    /// All day, from `first` to `last`, both included. All-day events are floating: the
    /// same dates in every time zone.
    case allDay(first: CalendarDay, last: CalendarDay)
    /// From `start` to `end`: instants, shown on the wall clock of the viewer's zone.
    case timed(start: Date, end: Date)

    /// EventKit's all-day event: it starts at midnight of its first day and ends at the
    /// last second of its last day, or at midnight after it, both in `calendar`'s zone.
    /// Either reading gives the same days.
    public static func allDay(start: Date, end: Date, in calendar: Calendar) -> CalendarEventTime {
        let first = CalendarDay(start, in: calendar)
        // The last instant that is still part of the event.
        let lastInstant = end > start ? end.addingTimeInterval(-1) : start
        let last = max(first, CalendarDay(lastInstant, in: calendar))
        return .allDay(first: first, last: last)
    }
}

/// One event (or one occurrence of a repeating event) from a calendar on this device.
/// Nothing of it is stored or sent: the app reads it from EventKit when a list needs it.
public struct CalendarEvent: Identifiable, Hashable, Sendable {
    /// Unique per occurrence: EventKit's event identifier with the occurrence's start.
    public var id: String
    /// EventKit's `calendarItemIdentifier`, to open the event in Calendar on the Mac;
    /// `nil` when unknown.
    public var itemIdentifier: String?
    /// ``DeviceCalendar/id`` of its calendar.
    public var calendarID: String
    /// The calendar's name, for VoiceOver.
    public var calendarTitle: String
    /// The event's title as the calendar has it; empty for an event without a title.
    public var title: String
    public var time: CalendarEventTime
    /// The calendar's colour as `#rrggbb`, `nil` when it has none.
    public var color: String?

    public init(
        id: String, itemIdentifier: String? = nil, calendarID: String, calendarTitle: String, title: String,
        time: CalendarEventTime, color: String? = nil
    ) {
        self.id = id
        self.itemIdentifier = itemIdentifier
        self.calendarID = calendarID
        self.calendarTitle = calendarTitle
        self.title = title
        self.time = time
        self.color = color
    }

    /// When the event begins, for opening Calendar at it: the start of a timed event, the
    /// start of the first day of an all-day one in `calendar`'s zone.
    public func start(in calendar: Calendar) -> Date? {
        switch time {
        case let .timed(start, _): start
        case let .allDay(first, _): first.start(in: calendar)
        }
    }
}

/// How an event fills one of the account's days.
public enum CalendarEventSpan: Hashable, Sendable {
    /// An all-day event, or a timed event that takes the whole day (it began at or before
    /// the day's start and ends at or after its end).
    case allDay
    /// Begins and ends on this day (a zero-length event: `start == end`).
    case timed(start: Date, end: Date)
    /// Begins on this day and ends on a later one.
    case starts(at: Date)
    /// Began on an earlier day and ends on this one.
    case ends(at: Date)

    /// Listed with the all-day events, above the timed ones.
    public var isAllDay: Bool { self == .allDay }
}

/// Where a day is in an event that spans several days: day `index` of `count`.
public struct CalendarEventDayPosition: Hashable, Sendable {
    /// 1 for the first day.
    public var index: Int
    public var count: Int

    public init(index: Int, count: Int) {
        self.index = index
        self.count = count
    }
}

/// An event as one day lists it.
public struct CalendarEventOccurrence: Identifiable, Hashable, Sendable {
    public var event: CalendarEvent
    public var day: CalendarDay
    public var span: CalendarEventSpan
    /// Which day of the event this is; `nil` for an event of a single day.
    public var position: CalendarEventDayPosition?

    public init(
        event: CalendarEvent, day: CalendarDay, span: CalendarEventSpan, position: CalendarEventDayPosition? = nil
    ) {
        self.event = event
        self.day = day
        self.span = span
        self.position = position
    }

    public var id: String { "\(event.id)@\(day)" }
}

/// Which events a day of the account lists, and in what order (issue #322). The days are
/// the account's (``DayStart``): with a day start of 04:30, day `D` runs from 04:30 on
/// `D` to 04:30 on the next day, so an event at 02:00 is listed on the day before, like a
/// task due then.
///
/// - **All-day events** are listed on each of their dates, whatever the zone: they float,
///   as all-day events do in Calendar.
/// - **Timed events** are instants: they are listed on every day of the account that they
///   overlap in the viewer's zone (`calendar`), so an event made in New York at 09:00 is
///   on the Berlin afternoon of that day. An event that ends exactly when a day begins is
///   not listed on that day; an event without length is listed on the day of its start.
/// - **Order:** all-day ones first (by their first day, then title), then the timed ones
///   by their start on that day (an event that began the day before starts at the day's
///   start), then end, then title; the identifier breaks the last ties, so the order is
///   always the same.
public enum CalendarEventGrouping {
    /// The events of the account's `day`, in list order.
    public static func occurrences(
        of events: [CalendarEvent], on day: CalendarDay, dayStart: DayStart = .midnight, calendar: Calendar
    ) -> [CalendarEventOccurrence] {
        guard let dayBegins = dayStart.start(of: day, in: calendar),
            let nextBegins = dayStart.start(of: day.adding(days: 1), in: calendar)
        else { return [] }
        let dayEnds = max(nextBegins, dayBegins.addingTimeInterval(1))
        let listed = events.compactMap { event in
            occurrence(of: event, on: day, from: dayBegins, to: dayEnds, dayStart: dayStart, calendar: calendar)
        }
        return listed.sorted { lhs, rhs in
            precedes(lhs, rhs, dayBegins: dayBegins, calendar: calendar)
        }
    }

    /// The events of each of `days`, in list order; days without events are left out.
    public static func byDay(
        _ events: [CalendarEvent], days: [CalendarDay], dayStart: DayStart = .midnight, calendar: Calendar
    ) -> [CalendarDay: [CalendarEventOccurrence]] {
        var result: [CalendarDay: [CalendarEventOccurrence]] = [:]
        for day in days {
            let listed = occurrences(of: events, on: day, dayStart: dayStart, calendar: calendar)
            if !listed.isEmpty { result[day] = listed }
        }
        return result
    }

    /// The days of `days` that list at least one of `events` (those ``occurrences(of:on:dayStart:calendar:)``
    /// is not empty for), earliest first. Works from each event's own days, so a long range
    /// costs no more than its events.
    public static func days(
        with events: [CalendarEvent], in days: ClosedRange<CalendarDay>, dayStart: DayStart = .midnight,
        calendar: Calendar
    ) -> [CalendarDay] {
        var found = Set<CalendarDay>()
        for event in events {
            let first: CalendarDay
            var last: CalendarDay
            switch event.time {
            case let .allDay(start, end):
                first = start
                last = max(start, end)
            case let .timed(start, end):
                let end = max(start, end)
                first = dayStart.day(of: start, in: calendar)
                last = dayStart.day(of: end, in: calendar)
                // An event that ends exactly when a day begins is not listed on that day.
                if end > start, last > first, let begins = dayStart.start(of: last, in: calendar), begins >= end {
                    last = last.adding(days: -1)
                }
            }
            var day = max(first, days.lowerBound)
            let stop = min(last, days.upperBound)
            while day <= stop {
                found.insert(day)
                day = day.adding(days: 1)
            }
        }
        return found.sorted()
    }

    /// The instants to read from the device's calendars to list `first` through `last`:
    /// from the start of the account's `first` day to the start of the day after `last`.
    public static func interval(
        from first: CalendarDay, through last: CalendarDay, dayStart: DayStart = .midnight, calendar: Calendar
    ) -> Range<Date>? {
        guard let start = dayStart.start(of: first, in: calendar),
            let end = dayStart.start(of: max(first, last).adding(days: 1), in: calendar), start < end
        else { return nil }
        return start..<end
    }

    // MARK: - Rules

    private static func occurrence(
        of event: CalendarEvent, on day: CalendarDay, from dayBegins: Date, to dayEnds: Date, dayStart: DayStart,
        calendar: Calendar
    ) -> CalendarEventOccurrence? {
        switch event.time {
        case let .allDay(first, last):
            guard first <= day, day <= last else { return nil }
            let count = first.days(until: last) + 1
            let position = count > 1 ? CalendarEventDayPosition(index: first.days(until: day) + 1, count: count) : nil
            return CalendarEventOccurrence(event: event, day: day, span: .allDay, position: position)
        case let .timed(start, end):
            let end = max(start, end)
            let overlaps = start == end ? (dayBegins <= start && start < dayEnds) : (start < dayEnds && end > dayBegins)
            guard overlaps else { return nil }
            let span: CalendarEventSpan =
                if start < end, start <= dayBegins, end >= dayEnds {
                    // The whole day, midnight to midnight included.
                    .allDay
                } else if start >= dayBegins, end <= dayEnds {
                    .timed(start: start, end: end)
                } else if start >= dayBegins {
                    .starts(at: start)
                } else {
                    .ends(at: end)
                }
            // The days of the account it touches (its end is not part of it).
            let firstDay = dayStart.day(of: start, in: calendar)
            let lastDay = end > start ? dayStart.day(of: end.addingTimeInterval(-1), in: calendar) : firstDay
            let count = firstDay.days(until: lastDay) + 1
            let position =
                count > 1 ? CalendarEventDayPosition(index: firstDay.days(until: day) + 1, count: count) : nil
            return CalendarEventOccurrence(event: event, day: day, span: span, position: position)
        }
    }

    private static func precedes(
        _ lhs: CalendarEventOccurrence, _ rhs: CalendarEventOccurrence, dayBegins: Date, calendar: Calendar
    ) -> Bool {
        if lhs.span.isAllDay != rhs.span.isAllDay { return lhs.span.isAllDay }
        if lhs.span.isAllDay {
            let lhsFirst = firstDay(of: lhs.event, calendar: calendar)
            let rhsFirst = firstDay(of: rhs.event, calendar: calendar)
            if lhsFirst != rhsFirst { return lhsFirst < rhsFirst }
        } else {
            let lhsStart = start(of: lhs.span, dayBegins: dayBegins)
            let rhsStart = start(of: rhs.span, dayBegins: dayBegins)
            if lhsStart != rhsStart { return lhsStart < rhsStart }
            let lhsEnd = end(of: lhs.event)
            let rhsEnd = end(of: rhs.event)
            if lhsEnd != rhsEnd { return lhsEnd < rhsEnd }
        }
        let order = lhs.event.title.compare(rhs.event.title, options: [.caseInsensitive, .numeric])
        if order != .orderedSame { return order == .orderedAscending }
        return lhs.event.id < rhs.event.id
    }

    /// Where an event begins on the day: its start, or the day's start when it began before.
    private static func start(of span: CalendarEventSpan, dayBegins: Date) -> Date {
        switch span {
        case let .timed(start, _), let .starts(start): start
        case .ends, .allDay: dayBegins
        }
    }

    private static func end(of event: CalendarEvent) -> Date {
        switch event.time {
        case let .timed(_, end): end
        case .allDay: .distantFuture
        }
    }

    private static func firstDay(of event: CalendarEvent, calendar: Calendar) -> CalendarDay {
        switch event.time {
        case let .allDay(first, _): first
        case let .timed(start, _): CalendarDay(start, in: calendar)
        }
    }
}
