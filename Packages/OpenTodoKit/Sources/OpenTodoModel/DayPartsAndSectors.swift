import Foundation

// The last two planning fields of a task (WP-27c, issue #100): `day_part` and `sector`.
// Upstream OpenTodo v1.15.0: docs/api.md "Task fields", docs/day-parts.md,
// docs/time-sectors.md, openspec/specs/day-parts/spec.md and
// openspec/specs/time-sectors/spec.md. The list rules that use them are
// ``TaskItem/isInInbox``, ``TaskItem/isInAnytime`` and ``TodayDayParts``.

/// The stored part of the day of a task: the server's `day_part` field.
///
/// Upstream docs/api.md v1.15.0, "Task fields": "`"morning"`, `"afternoon"` or null: the
/// part of the day besides Evening, which stays `evening`. A task whose `evening` is true
/// reads as Evening whatever this holds." So there is no `evening` case here; a task's
/// part as the lists read it is ``TaskItem/partOfDay``.
///
/// `nil` on ``TaskItem/dayPart`` is Any time. Any other wire value reads as `nil`:
/// "an unknown value reads as none" (upstream web/src/lib/dayParts.ts v1.15.0,
/// `dayPartOf`). Such a value stays on the server untouched until this client sets a part
/// on the task (``Command/setPartOfDay(_:to:id:)``, issue #166).
public enum DayPart: String, Hashable, Sendable, Codable, CaseIterable {
    case morning
    case afternoon

    /// Parses the wire value: `"morning"` or `"afternoon"`; `nil` for anything else.
    public init?(wireValue: String) {
        self.init(rawValue: wireValue)
    }

    /// The wire value.
    public var wireValue: String { rawValue }
}

/// The part of the day a task is in, as Today groups it while day parts are on:
/// Morning, Afternoon or This Evening (``TodayDayParts``).
public enum PartOfDay: String, Hashable, Sendable, Codable, CaseIterable {
    case morning
    case afternoon
    case evening

    /// The part of a wall-clock time: "A task with a time but no part goes to the part of
    /// its time: before 12:00 Morning, from 12:00 to 17:59 Afternoon, from 18:00 This
    /// Evening" (upstream docs/day-parts.md v1.15.0, "Turn them on").
    public init(time: WallTime) {
        if time.hour < 12 {
            self = .morning
        } else if time.hour < 18 {
            self = .afternoon
        } else {
            self = .evening
        }
    }

    /// The stored part as a part of the day.
    public init(_ dayPart: DayPart) {
        switch dayPart {
        case .morning: self = .morning
        case .afternoon: self = .afternoon
        }
    }

    /// The two stored fields that set `part` (`nil` is Any time): "Morning:
    /// `morning`/false; Afternoon: `afternoon`/false; Evening: null/true; Any time:
    /// null/false" (upstream openspec/specs/day-parts/spec.md v1.15.0, "Day part field";
    /// web/src/lib/dayParts.ts, `dayPartFields`: "never `evening: true` with a day_part").
    public static func fields(_ part: PartOfDay?) -> (dayPart: DayPart?, evening: Bool) {
        switch part {
        case nil: (nil, false)
        case .morning?: (.morning, false)
        case .afternoon?: (.afternoon, false)
        case .evening?: (nil, true)
        }
    }

    /// A part's place in a day in the due order: no part first, then Morning, Afternoon
    /// and Evening ("tasks with neither a part nor a due time first, then Morning,
    /// Afternoon and This Evening", upstream openspec/specs/day-parts/spec.md v1.15.0,
    /// "Part of the day in the due order"; web/src/lib/dayLists.ts, `PART_RANK`).
    static func rank(_ part: PartOfDay?) -> Int {
        switch part {
        case nil: 0
        case .morning?: 1
        case .afternoon?: 2
        case .evening?: 3
        }
    }
}

extension TaskItem {
    /// The task's own part of the day, from its stored fields only: This Evening when
    /// ``evening`` is set, else ``dayPart``, else `nil` (Any time).
    ///
    /// "A task's part SHALL be Evening when `evening` is set, else its `day_part`"
    /// (upstream openspec/specs/day-parts/spec.md v1.15.0, "Day part field").
    public var partOfDay: PartOfDay? {
        if evening { return .evening }
        return dayPart.map(PartOfDay.init)
    }

    /// Where Today places the task while day parts are on: its own part
    /// (``partOfDay``), else the part of its due time in the viewer's zone (`calendar`),
    /// else `nil` (the "Today" group).
    ///
    /// "A task without a part that has a due time SHALL be placed by its time in the
    /// viewer's zone: before 12:00 Morning, 12:00 to 17:59 Afternoon, from 18:00 This
    /// Evening; a stored part or the evening flag SHALL win over the time" (upstream
    /// openspec/specs/day-parts/spec.md v1.15.0, "Today grouped by part of the day").
    public func placedPartOfDay(calendar: Calendar) -> PartOfDay? {
        if let partOfDay { return partOfDay }
        return due?.local(in: calendar).time.map(PartOfDay.init(time:))
    }

    /// `true` when the task belongs in Anytime: open, not deleted, no due date, no
    /// deadline, no start date or Someday, and no time sector.
    ///
    /// Upstream docs/built-in-views.md v1.15.0, "Anytime, for when you have time": "Anytime
    /// lists every open task that has no due date, no deadline and no start date"; and
    /// docs/time-sectors.md v1.15.0, "What a sector is": "A task with a sector and no do-on
    /// date is planned. It leaves the Inbox and Anytime". Any sector value counts, also
    /// one this client cannot read (``TimeSector/period`` `nil`), as upstream
    /// (web/src/lib/views.ts v1.15.0, `inAnytime`: `!item.sector`).
    ///
    /// This client has no Anytime list yet; the rule is here so that one can follow it.
    public var isInAnytime: Bool {
        !isCompleted && !isDeleted && due == nil && deadline == nil && start == nil && sector == nil
    }
}

/// A time sector: the ISO week, month or quarter a task is planned for without a date,
/// the server's `sector` field.
///
/// Upstream docs/api.md v1.15.0, "Task fields": "`"2026-W45"`, `"2026-11"`, `"2026-Q4"` or
/// null: the time sector: the ISO week, month or quarter the task is planned for without
/// a date; null when none. A sector with no `due` takes the task out of the Inbox and
/// Anytime and is never overdue. `POST` and `PATCH` accept a period (`YYYY-Www` with `W53`
/// only in a year that has one, `YYYY-MM` or `YYYY-Qn`, years 2000–2999), or `null` or
/// `""` to clear … Written exactly as sent: setting a sector does not clear `due` …, and a
/// task with both is placed by its `due`."
///
/// Lenient: every non-empty string is kept as it came (``wireValue``), so a value this
/// client cannot read (from a newer server) still takes the task out of the Inbox, as
/// upstream does, and is never rewritten. ``period`` is the value read as a week, month
/// or quarter, or `nil` when it is not one.
///
/// The stored value never changes by itself: "This week" and carry-over are derived on
/// each device (``isCarriedOver(today:firstWeekday:)``) and write nothing.
public struct TimeSector: Hashable, Sendable, Codable, CustomStringConvertible {
    /// The value exactly as stored on the server.
    public let wireValue: String
    /// The period, or `nil` when ``wireValue`` is not a valid week, month or quarter.
    public let period: Period?

    /// A stored value; `nil` for the empty string, which means "no sector" ("A REST `null`
    /// SHALL be stored as empty", upstream openspec/specs/time-sectors/spec.md v1.15.0).
    public init?(wireValue: String) {
        guard !wireValue.isEmpty else { return nil }
        self.wireValue = wireValue
        self.period = Period(wireValue: wireValue)
    }

    /// The sector of a period.
    public init(_ period: Period) {
        self.wireValue = period.wireValue
        self.period = period
    }

    /// The ISO week that contains `day`.
    public static func week(containing day: CalendarDay) -> TimeSector {
        TimeSector(Period.containing(day, kind: .week))
    }

    /// The month that contains `day`.
    public static func month(containing day: CalendarDay) -> TimeSector {
        TimeSector(Period.containing(day, kind: .month))
    }

    /// The quarter that contains `day`.
    public static func quarter(containing day: CalendarDay) -> TimeSector {
        TimeSector(Period.containing(day, kind: .quarter))
    }

    public var description: String { wireValue }

    /// Carried over: the sector's period ended before the viewer's current period of the
    /// same kind. Such a sector "is shown quietly, never in the overdue colour, and nothing
    /// is rewritten" (upstream docs/time-sectors.md v1.15.0, "What a sector is").
    ///
    /// "This week SHALL be the ISO week that contains the Monday falling inside the
    /// viewer's current week" (upstream openspec/specs/time-sectors/spec.md v1.15.0,
    /// "Relative names and carry-over"). `firstWeekday` is the viewer's first day of the
    /// week in `Calendar` numbering (1 Sunday, 2 Monday, …, 7 Saturday); Monday by
    /// default. `false` for a value this client cannot read.
    public func isCarriedOver(today: CalendarDay, firstWeekday: Int = 2) -> Bool {
        guard let period else { return false }
        let current = Period.current(period.kind, today: today, firstWeekday: firstWeekday)
        return (period.year, period.number) < (current.year, current.number)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let string = try container.decode(String.self)
        guard let value = TimeSector(wireValue: string) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "An empty sector is no sector")
        }
        self = value
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wireValue)
    }

    /// A week, month or quarter, as the server validates it: years 2000–2999, ISO weeks 1
    /// to 52, and 53 "only in a year that has one", months 1–12, quarters 1–4.
    public struct Period: Hashable, Sendable, Comparable {
        public enum Kind: String, Hashable, Sendable, CaseIterable {
            /// An ISO 8601 week, `YYYY-Www`; its year is the ISO week-numbering year.
            case week
            /// A month, `YYYY-MM`.
            case month
            /// A quarter, `YYYY-Qn`.
            case quarter
        }

        public let kind: Kind
        public let year: Int
        /// The week (1–53), month (1–12) or quarter (1–4).
        public let number: Int

        /// A valid period, or `nil`.
        public init?(kind: Kind, year: Int, number: Int) {
            guard (2000...2999).contains(year) else { return nil }
            let maximum =
                switch kind {
                case .week: Self.isoWeeks(in: year)
                case .month: 12
                case .quarter: 4
                }
            guard (1...maximum).contains(number) else { return nil }
            self.kind = kind
            self.year = year
            self.number = number
        }

        /// Parses `YYYY-Www`, `YYYY-MM` or `YYYY-Qn` exactly (two-digit weeks and months);
        /// `nil` for anything else, relative words such as `this week` included.
        public init?(wireValue: String) {
            let parts = wireValue.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0].count == 4, parts[0].allSatisfy(\.isASCIIDigit),
                let year = Int(parts[0])
            else { return nil }
            let rest = parts[1]
            if rest.first == "W", rest.count == 3, rest.dropFirst().allSatisfy(\.isASCIIDigit),
                let week = Int(rest.dropFirst())
            {
                self.init(kind: .week, year: year, number: week)
            } else if rest.first == "Q", rest.count == 2, rest.dropFirst().allSatisfy(\.isASCIIDigit),
                let quarter = Int(rest.dropFirst())
            {
                self.init(kind: .quarter, year: year, number: quarter)
            } else if rest.count == 2, rest.allSatisfy(\.isASCIIDigit), let month = Int(rest) {
                self.init(kind: .month, year: year, number: month)
            } else {
                return nil
            }
        }

        /// `2026-W45`, `2026-11` or `2026-Q4`.
        public var wireValue: String {
            let yearText = String(year)
            switch kind {
            case .week: return yearText + "-W" + (number < 10 ? "0" : "") + String(number)
            case .month: return yearText + "-" + (number < 10 ? "0" : "") + String(number)
            case .quarter: return yearText + "-Q" + String(number)
            }
        }

        /// The first day of the period (a Monday for a week).
        public var firstDay: CalendarDay {
            switch kind {
            case .week:
                // ISO week 1 is the week with 4 January in it.
                let fourth = CalendarDay(year: year, month: 1, day: 4)
                let monday = fourth.adding(days: 1 - Self.isoWeekday(fourth))
                return monday.adding(days: (number - 1) * 7)
            case .month:
                return CalendarDay(year: year, month: number, day: 1)
            case .quarter:
                return CalendarDay(year: year, month: (number - 1) * 3 + 1, day: 1)
            }
        }

        /// The last day of the period (a Sunday for a week).
        public var lastDay: CalendarDay {
            switch kind {
            case .week:
                return firstDay.adding(days: 6)
            case .month, .quarter:
                let months = kind == .month ? 1 : 3
                let first = firstDay
                let nextMonth = first.month + months
                let next =
                    nextMonth > 12
                    ? CalendarDay(year: first.year + 1, month: nextMonth - 12, day: 1)
                    : CalendarDay(year: first.year, month: nextMonth, day: 1)
                return next.adding(days: -1)
            }
        }

        /// The period of `kind` that contains `day`. Outside the years 2000–2999 the
        /// value is still built (for arithmetic) but would not be accepted by the server.
        public static func containing(_ day: CalendarDay, kind: Kind) -> Period {
            switch kind {
            case .week:
                let (year, week) = isoWeek(of: day)
                return Period(unchecked: .week, year: year, number: week)
            case .month:
                return Period(unchecked: .month, year: day.year, number: day.month)
            case .quarter:
                return Period(unchecked: .quarter, year: day.year, number: (day.month - 1) / 3 + 1)
            }
        }

        /// The viewer's current period of `kind`. A week is the ISO week that contains the
        /// Monday inside the viewer's current week, which starts on `firstWeekday`.
        static func current(_ kind: Kind, today: CalendarDay, firstWeekday: Int) -> Period {
            guard kind == .week else { return containing(today, kind: kind) }
            // Calendar weekday numbering: 1 Sunday … 7 Saturday.
            let weekday = isoWeekday(today) % 7 + 1
            let first = ((firstWeekday - 1) % 7 + 7) % 7 + 1
            let weekStart = today.adding(days: -((weekday - first + 7) % 7))
            let monday = weekStart.adding(days: (2 - first + 7) % 7)
            return containing(monday, kind: .week)
        }

        public static func < (lhs: Period, rhs: Period) -> Bool {
            (lhs.firstDay, lhs.kind.order) < (rhs.firstDay, rhs.kind.order)
        }

        private init(unchecked kind: Kind, year: Int, number: Int) {
            self.kind = kind
            self.year = year
            self.number = number
        }

        /// 1 Monday … 7 Sunday.
        static func isoWeekday(_ day: CalendarDay) -> Int {
            // 2000-01-03 was a Monday.
            let offset = CalendarDay(year: 2000, month: 1, day: 3).days(until: day)
            return ((offset % 7) + 7) % 7 + 1
        }

        /// The ISO week-numbering year and week of `day`: the week of its Thursday.
        static func isoWeek(of day: CalendarDay) -> (year: Int, week: Int) {
            let thursday = day.adding(days: 4 - isoWeekday(day))
            let firstOfYear = CalendarDay(year: thursday.year, month: 1, day: 1)
            return (thursday.year, firstOfYear.days(until: thursday) / 7 + 1)
        }

        /// 52 or 53: 28 December is always in the last ISO week of its year.
        static func isoWeeks(in year: Int) -> Int {
            isoWeek(of: CalendarDay(year: year, month: 12, day: 28)).week
        }
    }
}

extension TimeSector.Period.Kind {
    /// Week before month before quarter, for periods that start on the same day.
    fileprivate var order: Int {
        switch self {
        case .week: 0
        case .month: 1
        case .quarter: 2
        }
    }
}

extension Character {
    fileprivate var isASCIIDigit: Bool { isASCII && isNumber }
}

/// Today's tasks grouped by part of the day, for an account with day parts on
/// (``TodayBuckets/groupedByDayPart(calendar:)``).
///
/// Upstream openspec/specs/day-parts/spec.md v1.15.0, "Today grouped by part of the day":
/// "While day parts are on, Today SHALL list the day's tasks (not Earlier, not Blocked)
/// under **Today** (no part and no due time), **Morning**, **Afternoon** and **This
/// Evening**, in that order, leaving out empty groups and keeping Today's usual order
/// within each group." Overdue (upstream "Earlier") stays ``TodayBuckets/overdue``.
///
/// Whether the account has day parts on is the synced preference `user_prefs.day_parts`
/// (the repository's `groupsTodayByDayPart()`); while it is off, Today is exactly
/// ``TodayBuckets`` ("While it is off, Today SHALL be exactly as before this change",
/// same spec, "Day parts preference"). Grouping writes nothing.
public struct TodayDayParts: Hashable, Sendable {
    /// The day's tasks without a part and without a due time (heading "Today").
    public var anyTime: [TaskItem]
    public var morning: [TaskItem]
    public var afternoon: [TaskItem]
    /// This Evening: the evening flag, or no part and a due time from 18:00.
    public var evening: [TaskItem]

    public init(
        anyTime: [TaskItem] = [], morning: [TaskItem] = [], afternoon: [TaskItem] = [], evening: [TaskItem] = []
    ) {
        self.anyTime = anyTime
        self.morning = morning
        self.afternoon = afternoon
        self.evening = evening
    }

    /// The group of `part` (`nil` is the "Today" group).
    public subscript(part: PartOfDay?) -> [TaskItem] {
        switch part {
        case nil: anyTime
        case .morning?: morning
        case .afternoon?: afternoon
        case .evening?: evening
        }
    }

    /// The parts of the non-empty groups in display order (`nil` for "Today", then
    /// Morning, Afternoon, This Evening): "leaving out empty groups".
    public var parts: [PartOfDay?] {
        ([nil] + PartOfDay.allCases.map { Optional($0) }).filter { !self[$0].isEmpty }
    }

    /// Every task, in display order.
    public var all: [TaskItem] { anyTime + morning + afternoon + evening }
}

extension TodayBuckets {
    /// The day's tasks (``today`` and ``evening``) grouped by part of the day
    /// (``TaskItem/placedPartOfDay(calendar:)``), each group in Today's order while day
    /// parts are on (``DayPartOrder``: by local date, part, then the timed tasks by time
    /// before the untimed ones, then `(position, id)`). `calendar` is the viewer's: a due
    /// time is placed in the viewer's zone. ``overdue`` is not part of it.
    public func groupedByDayPart(calendar: Calendar) -> TodayDayParts {
        var groups: [PartOfDay?: [TaskItem]] = [:]
        for task in today + evening {
            groups[task.placedPartOfDay(calendar: calendar), default: []].append(task)
        }
        func sorted(_ part: PartOfDay?) -> [TaskItem] {
            DayPartOrder.sortedByDue(groups[part] ?? [], calendar: calendar)
        }
        return TodayDayParts(
            anyTime: sorted(nil), morning: sorted(.morning), afternoon: sorted(.afternoon), evening: sorted(.evening))
    }

    /// The same buckets in the due order by part of the day (``DayPartOrder``), for an
    /// account with day parts on: Overdue ("in Earlier (each day apart)"), the day and This
    /// Evening. While day parts are off, show the buckets as they are.
    ///
    /// Overdue is then ordered by due date as upstream orders Earlier
    /// (web/src/lib/dayLists.ts v1.15.0: Today's list sorted by `compareDueWithParts`, then
    /// split into groups), so a task overdue only by its deadline comes after the dated
    /// ones; with day parts off it stays in ``TodayBucketing``'s order by the day it became
    /// overdue.
    public func orderedByDayPart(calendar: Calendar) -> TodayBuckets {
        TodayBuckets(
            overdue: DayPartOrder.sortedByDue(overdue, calendar: calendar),
            today: DayPartOrder.sortedByDue(today, calendar: calendar),
            evening: DayPartOrder.sortedByDue(evening, calendar: calendar))
    }
}

extension UpcomingDay {
    /// The day's tasks in the due order by part of the day (``DayPartOrder``), for an
    /// account with day parts on; the tasks listed by their deadline or start day stay
    /// after the tasks due that day.
    public func orderedByDayPart(calendar: Calendar) -> UpcomingDay {
        UpcomingDay(day: day, tasks: DayPartOrder.sortedByDue(tasks, calendar: calendar))
    }
}

/// The due order by part of the day (issue #166), for an account with day parts on
/// (`user_prefs.day_parts`, the repository's `groupsTodayByDayPart()`).
///
/// Upstream openspec/specs/day-parts/spec.md v1.15.0, "Part of the day in the due order":
/// "While day parts are on, ordered by Due date, the tasks of one day SHALL be listed by
/// part of the day, in the order Time of day groups them: tasks with neither a part nor a
/// due time first, then Morning, Afternoon and This Evening, a task's part being its
/// stored part or, without one, the part its due time falls in. Within a part, tasks with
/// a due time SHALL come by time, then those without, then by the existing tie-breaks.
/// This SHALL apply in Upcoming's days, in Today under every grouping and in Earlier (each
/// day apart) … It SHALL apply only while day parts are on; with them off, the order SHALL
/// be as before. The order is computed on the device without writes". Scenario
/// "Upcoming's Thursday": "the untimed task, the 09:00 task, the Morning task and the
/// Evening task, in that order".
///
/// A task's part is ``TaskItem/placedPartOfDay(calendar:)`` (upstream
/// web/src/lib/dayLists.ts, `compareDueWithParts`: the stored part, else the part of the
/// due time). The day is the task's local due date; tasks without a due date come after
/// the dated ones, as upstream (`compareDueWithParts` puts a task without a date after the
/// dated ones), and the tie-break is this client's `(position, id)`. Upstream's "Manual
/// order" of Upcoming does not exist in this client.
public enum DayPartOrder {
    /// By local due date, part, time (timed before untimed), then `(position, id)`; tasks
    /// without a due date last.
    public static func sortedByDue(_ tasks: [TaskItem], calendar: Calendar) -> [TaskItem] {
        let keyed = tasks.map { task -> (key: Key, task: TaskItem) in
            let local = task.due?.local(in: calendar)
            let key = Key(
                day: local?.date, part: PartOfDay.rank(task.placedPartOfDay(calendar: calendar)), time: local?.time,
                position: task.position, id: task.id)
            return (key, task)
        }
        return keyed.sorted { $0.key < $1.key }.map(\.task)
    }

    private struct Key: Comparable {
        var day: CalendarDay?
        var part: Int
        var time: WallTime?
        var position: Double
        var id: TaskID

        static func < (a: Key, b: Key) -> Bool {
            if a.day != b.day {
                guard let x = a.day else { return false }
                guard let y = b.day else { return true }
                return x < y
            }
            if a.part != b.part { return a.part < b.part }
            if a.time != b.time {
                // "tasks with a due time SHALL come by time, then those without".
                guard let x = a.time else { return false }
                guard let y = b.time else { return true }
                return x < y
            }
            return (a.position, a.id) < (b.position, b.id)
        }
    }
}
