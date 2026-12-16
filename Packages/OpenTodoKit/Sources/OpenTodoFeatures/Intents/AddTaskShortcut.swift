import Foundation
import OpenTodoModel
import OpenTodoRepository

// The parts of Add Task (Siri, Shortcuts) that are not AppIntents API. The intent is app
// code (App/Shared/QuickAdd/Intents), because AppIntents is Apple-only.

/// The due date Add Task writes for the moment picked in Shortcuts or said to Siri.
public enum ShortcutDue {
    /// `date` as the user reads it in `timeZone`: its day and its time, floating like a
    /// time typed in Quick Add ("the same date and wall time in every zone").
    ///
    /// App Intents hands over one `Date` whether or not a time was given, and a date alone
    /// arrives as the start of its day. So the start of the day is an all-day due; a task
    /// for exactly midnight cannot be told apart from it and is all-day too. The start of
    /// the day is the calendar's, not 00:00: where the clocks change at midnight, the day
    /// begins at 01:00.
    ///
    /// The day is always a Gregorian one, whatever calendar the device shows: that is what
    /// ``CalendarDay`` stores and the server reads.
    public static func due(for date: Date, in timeZone: TimeZone = .autoupdatingCurrent) -> Due {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let day = CalendarDay(date, in: calendar)
        guard date != calendar.startOfDay(for: date) else { return .allDay(day) }
        let time = calendar.dateComponents([.hour, .minute], from: date)
        return .floating(day, hour: time.hour ?? 0, minute: time.minute ?? 0)
    }
}

/// How Add Task's project parameter finds projects: in the local copy, and never an
/// archived one (issue #418, ``ProjectDestinations``).
public enum ProjectShortcutQuery {
    /// The projects offered to pick from, in list order: the chosen workspace's, as in the
    /// app.
    public static func suggestedProjects(in repository: any Repository) async -> [Project] {
        ProjectDestinations.projects(in: (await currentValue(of: repository.projects()) ?? []).sortedForList())
    }

    /// The projects with these IDs, in list order. A shortcut keeps the project it was made
    /// with, so it is found in whichever workspace the app shows now; otherwise the saved
    /// project would be gone after a switch.
    public static func projects(for ids: [ProjectID], in repository: any Repository) async -> [Project] {
        let wanted = Set(ids)
        return await suggestedProjects(in: repository.unscoped).filter { wanted.contains($0.id) }
    }
}
