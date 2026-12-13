import Foundation
import OpenTodoModel

/// A date or time that a task's title names, as the task detail offers it while the
/// title is edited (issue #350): "Set When: Fri 14:00?". Nothing is applied until the
/// user taps the suggestion, and the title is never changed.
///
/// The words are read on the device (``LocalDuePhrase``: English and German, the
/// device's time zone, the account's day start), also online: the suggestion needs no
/// request and never waits for one.
///
/// What a tap sets:
/// - a day ("Friday", "24.12."): that day; a task that has a time keeps it, as with a
///   day picked in the When sheet;
/// - a day and a time ("Friday 14:00"): both;
/// - a time alone ("15 Uhr"): that time on the task's due day when it has one that has
///   not passed, else at the time's next occurrence.
///
/// A timed due is floating, or stays in the zone the task's due date already had
/// (``WhenPlanner/due(for:time:existing:)``).
public struct TitleWhenSuggestion: Hashable, Sendable {
    /// The due date a tap sets.
    public let due: Due
    /// The recognised words as typed: `["Friday", "at 14:00"]`.
    public let words: [String]
    /// The When choice a tap applies (``WhenPlanner/command(for:choice:time:id:)``).
    public let choice: WhenChoice
    /// The time it applies with.
    public let time: WhenTime

    /// `nil` when the title names no date or time, when the task is completed, or when
    /// the suggestion would change nothing (the task is already planned that way).
    public init?(title: String, task: TaskItem, planner: WhenPlanner) {
        guard !task.isCompleted,
            let phrase = LocalDuePhrase(
                in: title, now: planner.now, calendar: planner.calendar, dayStart: planner.dayStart)
        else { return nil }
        var day = phrase.due.date
        if !phrase.namesDay, let existing = task.due?.local(in: planner.calendar).date, existing >= planner.today {
            day = existing
        }
        let choice = WhenChoice.date(day)
        let time: WhenTime = phrase.due.time.map(WhenTime.at) ?? .keep
        guard let due = planner.due(for: choice, time: time, existing: task.due),
            planner.command(for: task, choice: choice, time: time) != nil
        else { return nil }
        self.due = due
        self.words = phrase.words
        self.choice = choice
        self.time = time
    }
}
