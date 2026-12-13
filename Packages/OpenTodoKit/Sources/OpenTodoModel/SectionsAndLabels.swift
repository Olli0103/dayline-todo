import Foundation

// Sections and labels (WP-27). Named `ProjectSection` and `TaskLabel`, not `Section` and
// `Label`: SwiftUI has views with those names, and every SwiftUI file of the app imports
// this module, so plain `Section { … }` and `Label(…)` would become ambiguous there.

/// A section of a project: a named, ordered heading inside one project
/// (server-contract.md, "Nesting and sections"; pinned schema `Section`, v1.15.0).
///
/// Modelled: `id`, `name`, `project_id`, `position`, `color`, `deleted_at`. Known server
/// fields that are deliberately not modelled: `icon`, `flow_mode`, `aisle`, `created_at`.
/// The API layer ignores them.
///
/// Deleting a section on the server tombstones it and moves its open tasks to "No
/// section" (`section_id: null`) in the same batch. Tasks that still point at a missing
/// or deleted section are shown under "No section" (``SectionGrouping``); nothing is
/// repaired.
public struct ProjectSection: Identifiable, Hashable, Sendable, Codable {
    /// Opaque ID.
    public var id: SectionID
    /// `name`. On end-to-end encrypted accounts the server sends an `enc:v1:` string;
    /// decryption is not modelled yet.
    public var name: String
    /// `project_id`: the project the section belongs to. It never changes after creation.
    public var projectID: ProjectID
    /// `position`: sections sort by `(position, id)` within their project.
    public var position: Double
    /// `color`, exactly as the server sends it, or `nil`. The pinned schema documents "a
    /// palette colour (#rrggbb) … or null"; nothing here relies on the format.
    public var color: String?
    /// `deleted_at`: deletes are tombstones. Queries never show deleted sections.
    public var deletedAt: Date?

    public init(
        id: SectionID,
        name: String,
        projectID: ProjectID,
        position: Double = 0,
        color: String? = nil,
        deletedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.projectID = projectID
        self.position = position
        self.color = color
        self.deletedAt = deletedAt
    }

    /// `true` when the section is a tombstone.
    public var isDeleted: Bool { deletedAt != nil }
}

/// A label: personal per account; tasks reference labels by ID in ``TaskItem/labelIDs``
/// (server-contract.md, "Labels"; pinned schema `Label`, v1.15.0).
///
/// Modelled: `id`, `name`, `color`, `position`, `deleted_at`. Known server fields that are
/// deliberately not modelled: `created_at`, `group_by`, `sort_by`, `sort_dir`,
/// `row_layout`, `manual_order`, `workspace_id`. The API layer ignores them.
///
/// A task keeps the IDs of deleted labels and of labels this device has not received yet;
/// they are hidden, never shown as raw IDs (``LabelLookup``).
public struct TaskLabel: Identifiable, Hashable, Sendable, Codable {
    /// Opaque ID.
    public var id: LabelID
    /// `name`. On end-to-end encrypted accounts the server sends an `enc:v1:` string;
    /// decryption is not modelled yet.
    public var name: String
    /// `color`, exactly as the server sends it, or `nil` when it sends none. The pinned
    /// schema types it as a plain `string` with no format (the same as ``Project/color``);
    /// the value is stored and passed on unchanged.
    public var color: String?
    /// `position`: labels sort by `(position, id)`.
    public var position: Double
    /// `deleted_at`: deletes are tombstones. Queries never show deleted labels.
    public var deletedAt: Date?
    /// `workspace_id`: the workspace the label belongs to, `nil` for the account's default
    /// workspace (issue #196; upstream docs/labels-and-filters.md v1.15.0: "Labels and saved
    /// views belong to one workspace").
    public var workspaceID: WorkspaceID?

    public init(
        id: LabelID,
        name: String,
        color: String? = nil,
        position: Double = 0,
        deletedAt: Date? = nil,
        workspaceID: WorkspaceID? = nil
    ) {
        self.id = id
        self.name = name
        self.color = color
        self.position = position
        self.deletedAt = deletedAt
        self.workspaceID = workspaceID
    }

    /// `true` when the label is a tombstone.
    public var isDeleted: Bool { deletedAt != nil }
}

extension Array where Element == ProjectSection {
    /// Server list order: `(position, id)` ascending.
    public func sortedForList() -> [ProjectSection] {
        sorted { ($0.position, $0.id) < ($1.position, $1.id) }
    }
}

extension Array where Element == TaskLabel {
    /// Server list order: `(position, id)` ascending.
    public func sortedForList() -> [TaskLabel] {
        sorted { ($0.position, $0.id) < ($1.position, $1.id) }
    }
}

// MARK: - Grouping a project by section

/// The tasks of one heading of a project: a section, or "No section" (`section == nil`).
public struct SectionGroup: Identifiable, Hashable, Sendable, Codable {
    /// The section, or `nil` for "No section".
    public var section: ProjectSection?
    /// The group's tasks in list order `(position, id)`. Empty for a section without
    /// tasks; never empty for "No section".
    public var tasks: [TaskItem]

    public init(section: ProjectSection?, tasks: [TaskItem]) {
        self.section = section
        self.tasks = tasks
    }

    /// The section's ID, or `nil` for "No section".
    public var id: SectionID? { section?.id }
}

/// Pure grouping of a project's tasks under its sections (docs/design.md, "Information
/// architecture": "A project shows its tasks under section headings, tasks without a
/// section first").
///
/// Rules:
/// - "No section" comes first and only when it has tasks. It holds the tasks without a
///   `section_id` and the tasks whose section is unknown, deleted or belongs to another
///   project (orphans are shown, not repaired; server-contract.md, "Nesting and
///   sections").
/// - Then every visible section of the project in `(position, id)` order, **including
///   empty ones** (a section is a heading the user made; the UI may still hide empty
///   ones).
/// - Inside a group, tasks keep list order `(position, id)`. Subtasks are grouped by
///   their own `section_id`, like any other task.
public enum SectionGrouping {
    /// The sections of `projectID` that a list shows: not deleted, in `(position, id)`
    /// order. Whether the project itself is deleted is the caller's concern (the stores
    /// hide the sections of a deleted project).
    public static func visibleSections(
        of projectID: ProjectID,
        in sections: some Sequence<ProjectSection>
    ) -> [ProjectSection] {
        sections.filter { $0.projectID == projectID && !$0.isDeleted }.sortedForList()
    }

    /// The groups of `projectID`. `tasks` are the tasks the project list shows (open, not
    /// deleted); tasks of other projects are ignored. `sections` may contain any sections;
    /// only the visible ones of `projectID` become headings.
    public static func groups(
        of projectID: ProjectID,
        tasks: some Sequence<TaskItem>,
        sections: some Sequence<ProjectSection>
    ) -> [SectionGroup] {
        let headings = visibleSections(of: projectID, in: sections)
        let known = Set(headings.map(\.id))
        var bySection: [SectionID: [TaskItem]] = [:]
        var unsectioned: [TaskItem] = []
        for task in tasks where task.projectID == projectID {
            if let sectionID = task.sectionID, known.contains(sectionID) {
                bySection[sectionID, default: []].append(task)
            } else {
                unsectioned.append(task)
            }
        }
        var groups: [SectionGroup] = []
        if !unsectioned.isEmpty {
            groups.append(SectionGroup(section: nil, tasks: unsectioned.sortedForList()))
        }
        for section in headings {
            groups.append(SectionGroup(section: section, tasks: (bySection[section.id] ?? []).sortedForList()))
        }
        return groups
    }
}

// MARK: - Resolving a task's labels

/// Resolves label IDs to the labels a row shows: known and not deleted only. IDs of
/// deleted labels and of labels this device has not received yet are hidden, never shown
/// as raw IDs (server-contract.md, "Labels").
///
/// Order: label list order `(position, id)`, not the order of the task's `labels` array,
/// so the same labels always appear in the same order on every row. Duplicate IDs count
/// once. Showing at most two chips and "+n" (docs/design.md, task row) is presentation and
/// left to the row; ``labels(for:)`` returns all of them.
public struct LabelLookup: Hashable, Sendable {
    private var byID: [LabelID: TaskLabel]

    /// - Parameter labels: any labels; deleted ones are dropped.
    public init(_ labels: some Sequence<TaskLabel>) {
        var byID: [LabelID: TaskLabel] = [:]
        for label in labels where !label.isDeleted { byID[label.id] = label }
        self.byID = byID
    }

    /// No labels known: every ID is hidden.
    public static let empty = LabelLookup([])

    /// The visible label with `id`, or `nil` when it is unknown or deleted.
    public func label(_ id: LabelID) -> TaskLabel? {
        byID[id]
    }

    /// The visible labels among `ids`, in list order, each once.
    public func labels(for ids: some Sequence<LabelID>) -> [TaskLabel] {
        var seen = Set<LabelID>()
        return ids.compactMap { id in seen.insert(id).inserted ? byID[id] : nil }.sortedForList()
    }

    /// The visible labels of `task`, in list order, each once.
    public func labels(for task: TaskItem) -> [TaskLabel] {
        labels(for: task.labelIDs)
    }
}
