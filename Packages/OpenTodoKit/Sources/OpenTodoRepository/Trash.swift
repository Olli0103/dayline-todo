import Foundation
import OpenTodoModel

public struct TrashItem: Identifiable, Hashable, Sendable {
    public enum ID: Hashable, Sendable {
        case task(TaskID)
        case project(ProjectID)

        public var accessibilitySuffix: String {
            switch self {
            case let .task(id): "task-\(id.rawValue)"
            case let .project(id): "project-\(id.rawValue)"
            }
        }
    }

    public let id: ID
    public let title: String
    public let projectName: String?
    public let deletedAt: Date
    public let canRestore: Bool
    public let restoresCopy: Bool
    public let hasEncryptedTitle: Bool

    public init(
        id: ID, title: String, projectName: String? = nil, deletedAt: Date, canRestore: Bool,
        restoresCopy: Bool = false, hasEncryptedTitle: Bool = false
    ) {
        self.id = id
        self.title = hasEncryptedTitle ? "" : title
        self.projectName = projectName
        self.deletedAt = deletedAt
        self.canRestore = canRestore
        self.restoresCopy = restoresCopy
        self.hasEncryptedTitle = hasEncryptedTitle
    }
}

public enum TrashRestoreError: Error, Equatable, Sendable {
    case unavailable
    case forbidden
}

/// Shared selection and placement rules for the synced and fixture repositories.
struct TrashContents {
    typealias ProjectRow = (project: Project, deletedAt: Date?)

    let projects: [ProjectID: ProjectRow]
    let rights: [ProjectID: ProjectRights]
    private let liveSectionProjects: [SectionID: ProjectID]

    /// The rights come from the account's memberships (`team`), the one source of
    /// membership data (issue #334).
    init(projects: [ProjectRow], team: Team, sections: [ProjectSection]) {
        self.projects = Dictionary(uniqueKeysWithValues: projects.map { ($0.project.id, $0) })
        rights = ProjectRights.of(team)
        liveSectionProjects = Dictionary(
            uniqueKeysWithValues: sections.lazy.filter { $0.deletedAt == nil }.map {
                ($0.id, $0.projectID)
            })
    }

    func items(tasks: [TaskItem]) -> [TrashItem] {
        let projects = projects.values.compactMap { row -> TrashItem? in
            guard let date = row.deletedAt else { return nil }
            return TrashItem(
                id: .project(row.project.id), title: row.project.name, deletedAt: date,
                canRestore: canRestoreProject(row.project.id),
                hasEncryptedTitle: EncryptedValue.isEncrypted(row.project.name))
        }
        let tasks = tasks.compactMap { task -> TrashItem? in
            guard let date = task.deletedAt, !Self.isUndoneOccurrence(task) else { return nil }
            return TrashItem(
                id: .task(task.id), title: task.title,
                projectName: task.projectID.flatMap { self.projects[$0]?.project.name }.flatMap {
                    EncryptedValue.isEncrypted($0) ? nil : $0
                }, deletedAt: date, canRestore: canRestoreTask(task), restoresCopy: restoresCopy(task),
                hasEncryptedTitle: task.isTitleEncrypted)
        }
        return (projects + tasks).sorted {
            if $0.deletedAt != $1.deletedAt { return $0.deletedAt > $1.deletedAt }
            return $0.id.accessibilitySuffix < $1.id.accessibilitySuffix
        }
    }

    /// Restoring a task is a task edit: not for a viewer (``ProjectRights/canEditTasks``).
    func canRestoreTask(_ task: TaskItem) -> Bool {
        task.projectID.flatMap { rights[$0] }?.canEditTasks ?? true
    }

    /// Like deleting it, restoring a shared project is its owner's
    /// (``ProjectRights/canDeleteProject``).
    func canRestoreProject(_ id: ProjectID) -> Bool {
        rights[id]?.canDeleteProject ?? true
    }

    func isShared(_ id: ProjectID) -> Bool { rights[id]?.isShared == true }

    func goesToInbox(_ task: TaskItem) -> Bool {
        guard let id = task.projectID else { return false }
        guard let project = projects[id], project.deletedAt == nil else { return true }
        return task.sectionID.map { !hasOriginalSection($0, of: task) } ?? false
    }

    func hasOriginalSection(_ section: SectionID, of task: TaskItem) -> Bool {
        guard let projectID = task.projectID else { return false }
        return liveSectionProjects[section] == projectID
    }

    func restoresCopy(_ task: TaskItem) -> Bool {
        goesToInbox(task) && (task.projectID.map(isShared) ?? false)
    }

    static func isUndoneOccurrence(_ task: TaskItem) -> Bool {
        task.isOccurrence && task.serverFacts.isSkipped && !task.isCompleted
    }

    static func subtree(of root: TaskItem, among tasks: [TaskItem]) -> [TaskItem] {
        let children = Dictionary(grouping: tasks.filter { $0.projectID == root.projectID }, by: \.parentID)
        var visited: Set<TaskID> = []
        var pending = [root]
        var result: [TaskItem] = []
        while let task = pending.popLast() {
            guard visited.insert(task.id).inserted else { continue }
            if task.deletedAt == root.deletedAt, !isUndoneOccurrence(task) {
                result.append(task)
            }
            pending.append(contentsOf: children[task.id, default: []].sorted { $0.id > $1.id })
        }
        return result
    }
}
