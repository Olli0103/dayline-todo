import Foundation
import OpenTodoModel

/// How a project's screen orders the tasks inside each heading (its "…" menu). Sorting
/// happens on the device and changes nothing on the server.
public enum ProjectTaskSort: String, Hashable, Sendable, CaseIterable, Codable {
    /// The server's list order `(position, id)`.
    case manual
    /// Earliest due date first (all-day before timed on the same day, by local time);
    /// tasks without a due date last. Ties keep list order.
    case date
    /// Priority 1 first, then 2, 3 and 4. Ties keep list order.
    case priority

    /// `tasks` (in list order) in this order. Stable: equal tasks keep their order.
    public func sorted(_ tasks: [TaskItem], calendar: Calendar) -> [TaskItem] {
        switch self {
        case .manual:
            return tasks
        case .date:
            return Self.stableSorted(tasks) { Self.dueKey($0, calendar: calendar) }
        case .priority:
            return Self.stableSorted(tasks) { Self.priorityKey($0) }
        }
    }

    /// Sort key for ``date``: no due date sorts after every date; an all-day due sorts
    /// before the timed ones of that day.
    private static func dueKey(_ task: TaskItem, calendar: Calendar) -> [Int] {
        guard let due = task.due else { return [1] }
        let local = due.local(in: calendar)
        let minutes = local.time.map { $0.hour * 60 + $0.minute + 1 } ?? 0
        return [0, local.date.year, local.date.month, local.date.day, minutes]
    }

    /// Sort key for ``priority``: 1 (highest) first. Values outside 1...4 sort as 4.
    private static func priorityKey(_ task: TaskItem) -> [Int] {
        [(1...4).contains(task.priority) ? task.priority : 4]
    }

    private static func stableSorted(_ tasks: [TaskItem], by key: (TaskItem) -> [Int]) -> [TaskItem] {
        tasks.enumerated()
            .map { (key: key($0.element), index: $0.offset, task: $0.element) }
            .sorted { lhs, rhs in
                lhs.key == rhs.key ? lhs.index < rhs.index : lhs.key.lexicographicallyPrecedes(rhs.key)
            }
            .map(\.task)
    }
}

/// One heading of a project's screen with its tasks: "No section" or a section.
public struct ProjectSectionItem: Identifiable, Hashable, Sendable {
    /// The section, or `nil` for "No section".
    public var section: ProjectSection?
    /// The heading's open tasks, in the screen's sort order.
    public var tasks: [TaskItem]
    /// Whether the heading is shown. "No section" has a heading only when the project
    /// also has sections; a section always has one.
    public var showsHeading: Bool

    public init(section: ProjectSection?, tasks: [TaskItem], showsHeading: Bool) {
        self.section = section
        self.tasks = tasks
        self.showsHeading = showsHeading
    }

    /// The number the heading shows: its open tasks.
    public var count: Int { tasks.count }

    /// A stable ID: the section's ID, or `no-section`.
    public var id: String { section?.id.rawValue ?? Self.noSectionID }

    /// The ``id`` of "No section".
    public static let noSectionID = "no-section"
}

/// Lays out a project's screen from ``SectionGrouping``'s groups (via
/// `Repository.groupedProject(_:)`): "No section" first (only when it has tasks), then
/// every section in list order, empty ones included, each with its count.
public enum ProjectSectionLayout {
    public static func items(
        _ groups: [SectionGroup],
        sort: ProjectTaskSort = .manual,
        calendar: Calendar = .autoupdatingCurrent
    ) -> [ProjectSectionItem] {
        let hasSections = groups.contains { $0.section != nil }
        return groups.map { group in
            ProjectSectionItem(
                section: group.section,
                tasks: sort.sorted(group.tasks, calendar: calendar),
                showsHeading: group.section != nil || hasSections
            )
        }
    }
}
