import Foundation

/// One field of a change the server refused for good, with the value the user wanted
/// (issue #299): what "Keep Server's Version" shows before the user's input is removed.
///
/// The task and its reminders show the server's values; the user's values exist only in
/// the outbox until the user keeps the server's version or edits the field again
/// (docs/design.md, "States every screen must handle" › Conflict). Built by
/// `RefusedChangeSummary` (OpenTodoFeatures) from a `RejectedChange`; put into words by
/// `RefusedChangePresentation` (OpenTodoDesignSystem).
public struct RefusedChangeItem: Hashable, Sendable {
    /// What the user changed, as the task detail names it.
    public enum Field: String, Hashable, Sendable, CaseIterable {
        /// The task itself was new: the server refused to create it.
        case newTask
        case title
        case notes
        /// The plan: due date, start (Someday, a later start day) and This Evening.
        case when
        case deadline
        case priority
        case project
        case section
        case labels
        case location
        /// Morning or Afternoon.
        case partOfDay
        case sector
        /// Completed or reopened.
        case completion
        /// Deleted or restored.
        case deletion
        /// The task's place in a list: its order, parent task or workspace.
        case placement
        /// One of the task's reminders.
        case reminder
    }

    /// The user's value, in terms the presentation can put into words in any language.
    public enum Value: Hashable, Sendable {
        /// Text as the user typed it or a name as the app shows it: a title, notes, a
        /// project, section, label or location name, a time sector.
        case text(String)
        /// No value: no notes, no project, no deadline, no labels, …
        case none
        /// No date and nothing deferred: "No Date".
        case noDate
        case someday
        case thisEvening
        /// A due date (with its time, when it has one).
        case due(Due)
        /// No due date, deferred to a later start day.
        case starts(CalendarDay)
        /// A day, such as a deadline.
        case day(CalendarDay)
        /// 1 to 3, or 4 for no priority.
        case priority(Int)
        case morning
        case afternoon
        /// `true`: completed; `false`: reopened.
        case completed(Bool)
        /// `true`: deleted; `false`: restored.
        case deleted(Bool)
        /// A value without words of its own (a task's order in a list).
        case changed
        /// A location reminder: on arriving (`arrive`) or leaving, within the radius in
        /// metres when known.
        case locationReminder(arrive: Bool, radiusMeters: Int?)
        /// A reminder at a moment.
        case reminderTime(Date)
        /// A reminder that was removed.
        case reminderRemoved
        /// `true`: dismissed; `false`: armed again.
        case reminderDismissed(Bool)
    }

    public var field: Field
    public var value: Value

    public init(field: Field, value: Value) {
        self.field = field
        self.value = value
    }
}
