import Foundation
import OpenTodoModel

/// A property of the task detail that is shown as a chip (issue #318, owner decision
/// 2026-12-10: "Chips wie Todoist"). Project and section are not among them: they are the
/// breadcrumb above the title (``TaskDetailBreadcrumb``).
public enum TaskDetailProperty: String, Hashable, Sendable, CaseIterable, Identifiable {
    case when
    case deadline
    case `repeat`
    case priority
    /// Who the task is assigned to (issue #159): in a shared project, or a task that has
    /// an assignee.
    case assignee
    case labels
    case location
    case reminder

    public var id: String { rawValue }
}

/// The chips of the task detail (issue #318) on iPhone, iPhone Duo and the Mac inspector:
/// one wrapping row below the notes with only the values that are set, in this order: the
/// plan (When), the deadline, the repeat rule (issue #312), the priority, the assignee
/// (issue #159), each label, the location and each location reminder, then a **+** chip
/// that offers what is not set yet (``addable``). Each chip opens the property's editor;
/// its × clears it (``canClear``).
///
/// In a project the user may only view (issue #159, owner decision Q6) the chips still
/// show the values, but only the user's own location reminders can be added, changed or
/// removed (``isReadOnly``).
///
/// Pure: everything comes from ``TaskDetailRows``, the Repeat menu's choices, the task and
/// its ``TaskAssignment``.
public struct TaskDetailChips: Hashable, Sendable {
    /// One chip.
    public enum Chip: Hashable, Sendable, Identifiable {
        /// A due date, This Evening, Someday or a start day (never "No Date").
        case when(TaskDetailWhen)
        case deadline(TaskDetailDeadline)
        /// The task repeats; its rule in words and the menu's presets.
        case `repeat`(RepeatChoices)
        /// 1 (highest) to 3.
        case priority(Int)
        /// The task's assignee (issue #159), never "Unassigned": an unassigned task offers
        /// Assignee on the + chip instead.
        case assignee(TaskAssignment)
        case label(TaskLabel)
        /// A location, also one that is encrypted or can't be read here.
        case location(TaskDetailWhere)
        /// One `arrive` or `leave` reminder.
        case locationReminder(TaskDetailLocationReminder)
        /// The reminders of other kinds, counted: this client doesn't change them.
        case otherReminders(Int)

        /// The property the chip shows.
        public var property: TaskDetailProperty {
            switch self {
            case .when: .when
            case .deadline: .deadline
            case .repeat: .repeat
            case .priority: .priority
            case .assignee: .assignee
            case .label: .labels
            case .location: .location
            case .locationReminder, .otherReminders: .reminder
            }
        }

        /// Stable within one task: the property, and the label's or reminder's ID.
        public var id: String {
            switch self {
            case let .label(label): "label-\(label.id.rawValue)"
            case let .locationReminder(reminder): "reminder-\(reminder.id.rawValue)"
            case .otherReminders: "reminder-other"
            default: property.rawValue
            }
        }
    }

    /// The chips, in order.
    public let chips: [Chip]
    /// What the + chip offers, in ``TaskDetailProperty`` order: each property without a
    /// chip that can be set here, and Labels while a label is not on the task yet.
    public let addable: [TaskDetailProperty]
    /// The user may only view the task's project: nothing but the location reminders can
    /// change (``isEditable(_:)``).
    public let isReadOnly: Bool
    private let task: TaskItem
    private let assignment: TaskAssignment?

    /// - Parameters:
    ///   - task: The task.
    ///   - rows: The task's values (``TaskDetailModel/rows(calendar:)``).
    ///   - repeatChoices: The Repeat menu (``TaskDetailModel/repeatChoices(calendar:)``).
    ///   - labelOptions: Every label that is not deleted (``TaskDetailModel/labelOptions``).
    ///   - assignment: The Assignee (``TaskDetailModel/assignment``); `nil` where the task
    ///     has no assignee and the account shares no project.
    ///   - isReadOnly: The user may only view the task's project (``TaskDetailModel/isReadOnly``).
    public init(
        task: TaskItem, rows: TaskDetailRows, repeatChoices: RepeatChoices?, labelOptions: [TaskLabel],
        assignment: TaskAssignment? = nil, isReadOnly: Bool = false
    ) {
        self.task = task
        self.assignment = assignment
        self.isReadOnly = isReadOnly
        var chips: [Chip] = []
        if rows.when != .noDate { chips.append(.when(rows.when)) }
        if let deadline = rows.deadline { chips.append(.deadline(deadline)) }
        if let repeatChoices, repeatChoices.stored != nil { chips.append(.repeat(repeatChoices)) }
        if rows.priority < TaskItem.defaultPriority { chips.append(.priority(rows.priority)) }
        if let assignment, assignment.assignee != .nobody { chips.append(.assignee(assignment)) }
        chips += rows.labels.map(Chip.label)
        if rows.location != .none { chips.append(.location(rows.location)) }
        chips += rows.reminders.location.map(Chip.locationReminder)
        if rows.reminders.otherCount > 0 { chips.append(.otherReminders(rows.reminders.otherCount)) }
        self.chips = chips

        let shown = Set(chips.map(\.property))
        let unusedLabels = labelOptions.contains { !task.labelIDs.contains($0.id) }
        addable = TaskDetailProperty.allCases.filter { property in
            if isReadOnly { return property == .reminder && !shown.contains(.reminder) }
            return switch property {
            case .when: !shown.contains(.when) && task.canChangeDue
            case .deadline, .priority: !shown.contains(property)
            case .assignee:
                !shown.contains(.assignee) && assignment.map { $0.isEditable && !$0.members.isEmpty } == true
            case .repeat: !shown.contains(.repeat) && repeatChoices != nil && task.canEditRepeat
            case .labels: unusedLabels
            case .location: !shown.contains(.location) && task.canEditLocation
            case .reminder: !shown.contains(.reminder)
            }
        }
    }

    /// Whether the chip's × clears it here: the plan of a task whose due date can change,
    /// the deadline, the rule of a task that can repeat here, the priority, a label, a location this client can change,
    /// a location reminder, the assignee where it can be changed. The other reminders are
    /// only counted, never changed. In a project the user may only view, only a location
    /// reminder.
    public func canClear(_ chip: Chip) -> Bool {
        guard isEditable(chip) else { return false }
        return switch chip {
        case .when: task.canChangeDue
        case .deadline, .priority, .label, .locationReminder: true
        case .repeat: task.canEditRepeat
        case .location: task.canEditLocation
        case let .assignee(assignment): assignment.isEditable
        case .otherReminders: false
        }
    }

    /// Whether the chip opens its editor: every chip, except in a project the user may only
    /// view, where only the reminders do (owner decision Q6), and an assignee that can't be
    /// changed.
    public func isEditable(_ chip: Chip) -> Bool {
        if case let .assignee(assignment) = chip, !assignment.isEditable { return false }
        return !isReadOnly || chip.property == .reminder
    }
}

/// "Project › Section" above the title (issue #318); tapping it moves the task with the
/// project and section pickers. "Inbox" without a project.
public struct TaskDetailBreadcrumb: Hashable, Sendable {
    /// The project's name; `nil` for none (the Inbox) or a project not known yet.
    public var projectName: String?
    /// The section's name; `nil` without one.
    public var sectionName: String?
    /// The task has a project.
    public var hasProject: Bool

    public init(rows: TaskDetailRows, hasProject: Bool) {
        projectName = rows.projectName
        sectionName = rows.section?.current?.name
        self.hasProject = hasProject
    }
}
