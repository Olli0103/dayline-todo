import Foundation
import OpenTodoModel

/// A list as the Mac prints it (File › Print, audit F-20): the list's title and subtitle,
/// then its sections with their headings, and in each a row per task with its title, its due
/// date and its project, subtasks indented under their task. The Mac lays it out on pages
/// (`MacListPrinter`); this is only what goes on them. Pure, so it is tested on Linux.
///
/// Also what the Mac offers the Services menu for the selected tasks (``servicesText(_:locale:)``).
///
/// Titles follow ``TaskTitlePresentation``: an end-to-end encrypted one is "Encrypted title",
/// never the stored value; so do the names of projects (``StructureNamePresentation``). Due dates read as in a row (``DuePresentation``), always with their
/// day, since a printed page has no heading to imply it.
public struct TaskPrintout: Hashable, Sendable {
    /// A task to print and how deep it sits in its outline: 0 for a task, 1 for its subtask.
    public struct Entry: Hashable, Sendable {
        public var task: TaskItem
        public var depth: Int

        public init(_ task: TaskItem, depth: Int = 0) {
            self.task = task
            self.depth = depth
        }
    }

    /// One printed task.
    public struct Row: Hashable, Sendable {
        /// The title as shown (``TaskTitlePresentation``).
        public var title: String
        /// The title is encrypted and ``title`` the placeholder.
        public var isTitleEncrypted: Bool
        /// After the title, in this order: the due date ("Tomorrow, 18:00") and the project.
        public var details: [String]
        /// 0 for a task, 1 for its subtask, and so on.
        public var depth: Int
        public var isCompleted: Bool

        public init(
            title: String, isTitleEncrypted: Bool = false, details: [String], depth: Int, isCompleted: Bool = false
        ) {
            self.title = title
            self.isTitleEncrypted = isTitleEncrypted
            self.details = details
            self.depth = depth
            self.isCompleted = isCompleted
        }
    }

    /// A section of the list: Overdue, a day under Upcoming, a project's section. `heading` is
    /// `nil` for a list without sections (the Inbox) and a project's tasks outside a section.
    public struct Section: Hashable, Sendable {
        public var heading: String?
        public var rows: [Row]

        public init(heading: String?, rows: [Row]) {
            self.heading = heading
            self.rows = rows
        }
    }

    /// What the rows' details are worked out with.
    public struct Context: Sendable {
        public var now: Date
        public var calendar: Calendar
        public var locale: Locale
        /// The account's day start (``DayStart``), so "Today" is the list's day.
        public var dayStartMinutes: Int
        /// The projects' names; a project without one (deleted, no longer shared) is left out.
        public var projectNames: [ProjectID: String]
        /// The project the whole printout is of: its rows don't repeat its name.
        public var omittingProject: ProjectID?

        public init(
            now: Date, calendar: Calendar, locale: Locale, dayStartMinutes: Int = 0,
            projectNames: [ProjectID: String], omittingProject: ProjectID? = nil
        ) {
            self.now = now
            self.calendar = calendar
            self.locale = locale
            self.dayStartMinutes = dayStartMinutes
            self.projectNames = projectNames
            self.omittingProject = omittingProject
        }
    }

    public var title: String
    public var subtitle: String?
    /// The sections that have rows, in the list's order.
    public var sections: [Section]

    /// A printout of `sections`; those without rows (a day with nothing planned) are left out.
    public init(title: String, subtitle: String?, sections: [Section]) {
        self.title = title
        self.subtitle = subtitle
        self.sections = sections.filter { !$0.rows.isEmpty }
    }

    /// No task to print: the page says so.
    public var isEmpty: Bool { sections.isEmpty }

    /// The rows for `entries`, in their order.
    public static func rows(_ entries: [Entry], context: Context) -> [Row] {
        entries.map { row($0, context: context) }
    }

    private static func row(_ entry: Entry, context: Context) -> Row {
        let task = entry.task
        let title = TaskTitlePresentation(task, locale: context.locale)
        var details: [String] = []
        if let due = task.due {
            details.append(
                DuePresentation(
                    due: due, now: context.now, calendar: context.calendar, locale: context.locale,
                    isCompleted: task.isCompleted, dayStartMinutes: context.dayStartMinutes
                ).text)
        }
        // A subtask is always in its task's project (``TaskTree``): only the task names it.
        if entry.depth == 0, let projectID = task.projectID, projectID != context.omittingProject,
            let name = context.projectNames[projectID]
        {
            // Never the stored value of an encrypted name (``StructureNamePresentation``).
            details.append(StructureNamePresentation.text(.project, name, locale: context.locale))
        }
        return Row(
            title: title.text, isTitleEncrypted: title.isEncrypted, details: details, depth: entry.depth,
            isCompleted: task.isCompleted)
    }

    // MARK: - Services

    /// What the Mac offers the Services menu for the selected tasks: each title on a line
    /// (``TaskTitlePresentation``, like Edit › Copy), and below it the task's notes, each
    /// line indented by two spaces, without the blank lines around them. One task without
    /// notes is only its title, so Look Up or a web search gets just that. Encrypted notes
    /// are left out: their placeholder says nothing to another app.
    public static func servicesText(_ tasks: [TaskItem], locale: Locale = .current) -> String {
        var lines: [String] = []
        for task in tasks {
            lines.append(TaskTitlePresentation.text(task.title, locale: locale))
            guard let notes = task.notes, !EncryptedValue.isEncrypted(notes) else { continue }
            let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            for line in trimmed.components(separatedBy: .newlines) {
                let content = line.trimmingCharacters(in: .whitespaces)
                lines.append(content.isEmpty ? "" : "  " + line.trimmingTrailingWhitespace)
            }
        }
        return lines.joined(separator: "\n")
    }
}

extension String {
    fileprivate var trimmingTrailingWhitespace: String {
        var text = self
        while let last = text.last, last.isWhitespace { text.removeLast() }
        return text
    }
}
