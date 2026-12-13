import Foundation

// Acting on the current occurrence of a repeating series (issue #221, decision D9).
//
// The server plans the next date: this client never parses the rule grammar (issue #221:
// "No recurrence grammar parsing on the client beyond what the server documents"). An
// action is sent as `POST /api/v1/tasks/{id}/occurrences/{date}/complete` or `/skip`
// (upstream docs/api.md v1.15.0, "Acting on one occurrence"), and its result comes back
// through sync. docs/server-contract.md, "Repeating tasks: complete, skip, reopen and
// reschedule (D9)", has the rules and their sources.

/// Completing or skipping the current occurrence of a repeating series.
///
/// Unlike a ``Command`` it is not written locally first: the server plans the series'
/// next date, so the action needs a connection. ``Repository/actOnOccurrence(_:)`` sends
/// it and returns its ``id``, which ``Repository/undo(_:)`` takes back like a command's.
public struct OccurrenceAction: Hashable, Sendable, Codable, Identifiable {
    public enum Kind: String, Hashable, Sendable, Codable, CaseIterable {
        /// Done: the server writes a record of the date with `completed_at` and moves the
        /// series on (or completes the series at its end).
        case complete
        /// Skipped: the server moves the series on; a habit also gets a skipped record.
        case skip
    }

    /// Stable, generated on the device. A repeated request with the same action is never
    /// applied twice: after the first one the date is no longer the current occurrence,
    /// and the server answers `not_an_occurrence`.
    public var id: CommandID
    public var kind: Kind
    /// The series.
    public var seriesID: TaskID
    /// The occurrence acted on: the series' due date as this device showed it. Naming it
    /// keeps a late or repeated request from acting on the next occurrence.
    public var date: CalendarDay
    /// When the user acted: the record's `completed_at`.
    public var at: Date

    public init(id: CommandID = .generate(), kind: Kind, seriesID: TaskID, date: CalendarDay, at: Date) {
        self.id = id
        self.kind = kind
        self.seriesID = seriesID
        self.date = date
        self.at = at
    }

    /// Completes the current occurrence of `task`, or `nil` when `task` has none
    /// (``TaskItem/currentOccurrence``).
    public static func complete(_ task: TaskItem, at date: Date, id: CommandID = .generate()) -> OccurrenceAction? {
        guard let occurrence = task.currentOccurrence else { return nil }
        return OccurrenceAction(id: id, kind: .complete, seriesID: task.id, date: occurrence, at: date)
    }

    /// Skips the current occurrence of `task`, or `nil` when `task` has none.
    public static func skip(_ task: TaskItem, at date: Date, id: CommandID = .generate()) -> OccurrenceAction? {
        guard let occurrence = task.currentOccurrence else { return nil }
        return OccurrenceAction(id: id, kind: .skip, seriesID: task.id, date: occurrence, at: date)
    }

    /// The same action with another ID (a redo is a new request).
    public func withID(_ newID: CommandID) -> OccurrenceAction {
        var copy = self
        copy.id = newID
        return copy
    }
}

extension TaskItem {
    /// The occurrence the series stands on: its due date, while it is an open, not
    /// deleted series. `nil` for every other task, and for a series without a due date:
    /// the server would then act on its own today, which this device cannot name
    /// (upstream internal/sync/occurrences.go v1.15.0, `currentOccurrence`).
    public var currentOccurrence: CalendarDay? {
        guard isRecurring, !isCompleted, !isDeleted else { return nil }
        return due?.date
    }

    /// The current occurrence can be skipped (or completed) through the server.
    public var canActOnOccurrence: Bool { currentOccurrence != nil }
}
