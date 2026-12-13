import Foundation

// The planning fields besides `due` (WP-27b, issue #85): `deadline`, `start` and
// `evening`. Upstream OpenTodo v1.15.0, docs/sync.md "Schema (v1)", docs/api.md "Task
// fields", docs/today-and-upcoming.md and docs/deadlines-and-start-dates.md. The rules
// that place a task in Today, Upcoming and the Inbox are in ``TodayBucketing``,
// ``UpcomingGrouping`` and ``TaskItem/isInInbox``.

/// When a task becomes relevant: the server's `start` field.
///
/// Upstream docs/sync.md v1.15.0, "Schema (v1)": "null (anytime), `"someday"` (parked)
/// or `"YYYY-MM-DD"`, the day before which the task is deferred". docs/api.md, "Task
/// fields": "`someday` parks the task (out of Today, Upcoming, Anytime and the counts);
/// a date defers it until that day. Anything else is refused with `invalid_input`."
///
/// `nil` on ``TaskItem/start`` is "no start date" (anytime). The `Codable` conformance is
/// the wire value: the string `"someday"` or a `"YYYY-MM-DD"` date. Any other string does
/// not decode (a value from a newer server is kept as a register by the sync engine and
/// never overwritten by this client unless the user changes the start).
public enum StartValue: Hashable, Sendable, Codable, CustomStringConvertible {
    /// Parked: "Someday parks the task: it moves to the Someday view and its project's
    /// Later group" (docs/deadlines-and-start-dates.md).
    case someday
    /// Deferred until this day: "A start date defers the task until that day … On its
    /// start day it appears in Today with a **Started** chip and stays there until you
    /// deal with it" (docs/deadlines-and-start-dates.md).
    case date(CalendarDay)

    /// The wire string for Someday.
    public static let somedayWireValue = "someday"

    /// Parses the wire value: `"someday"` or an existing `"YYYY-MM-DD"` date; `nil` for
    /// anything else.
    public init?(wireValue: String) {
        if wireValue == Self.somedayWireValue {
            self = .someday
        } else if let day = CalendarDay(wireValue) {
            self = .date(day)
        } else {
            return nil
        }
    }

    /// The wire value: `"someday"` or `"YYYY-MM-DD"`.
    public var wireValue: String {
        switch self {
        case .someday: Self.somedayWireValue
        case let .date(day): day.description
        }
    }

    public var description: String { wireValue }

    /// The start day, or `nil` for Someday.
    public var day: CalendarDay? {
        if case let .date(day) = self { return day }
        return nil
    }

    /// `true` for Someday (parked).
    public var isSomeday: Bool { self == .someday }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let string = try container.decode(String.self)
        guard let value = StartValue(wireValue: string) else {
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "Expected \"someday\" or a date as YYYY-MM-DD")
        }
        self = value
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wireValue)
    }
}

extension TaskItem {
    /// Parked in Someday (`start: "someday"`).
    public var isSomeday: Bool { start == .someday }

    /// Deferred: the start date is after `today` ("`deferred`: tasks whose start date is
    /// after today", upstream docs/filters.md v1.15.0).
    public func isDeferred(today: CalendarDay) -> Bool {
        guard let day = start?.day else { return false }
        return day > today
    }

    /// Started: the start date has come (it is `today` or earlier). Such a task without a
    /// due date is in Today with a "Started" chip (docs/today-and-upcoming.md: "A task
    /// whose start date has come shows up in Today too, with a **Started** chip, and
    /// stays until you complete it, give it a date or defer it again").
    public func hasStarted(today: CalendarDay) -> Bool {
        guard let day = start?.day else { return false }
        return day <= today
    }
}
