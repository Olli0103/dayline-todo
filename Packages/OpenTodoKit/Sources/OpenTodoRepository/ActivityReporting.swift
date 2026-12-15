import Foundation
import OpenTodoModel

/// Why the server's activity cannot be shown.
public enum ActivityReportError: Error, Hashable, Sendable {
    /// The repository has no server (demo and fixture data).
    case noServer
    /// The server does not answer for this workspace: the account is not in it, or no
    /// workspace has been synced yet.
    case unavailable
    case connection(AppError)
}

/// The activity log of a ``Repository`` that has one.
///
/// Kept apart from ``Repository``, because it is read on demand by one screen: ask for it
/// with `repository as? any ActivityReporting`.
public protocol ActivityReporting: Sendable {
    /// One page of the server's attributed changes, newest first.
    ///
    /// - Parameters:
    ///   - workspace: The workspace to read; `nil` for the one the repository shows.
    ///   - cursor: ``ActivityPage/next`` of the previous page. Its workspace wins.
    /// - Throws: ``ActivityReportError``, or `CancellationError`.
    func activity(
        _ query: ActivityQuery, in workspace: WorkspaceID?, after cursor: ActivityCursor?
    ) async throws -> ActivityPage

    /// The changes this device's own copy proves, newest first, without asking the server:
    /// tasks and projects created or deleted, tasks completed, comments written or deleted,
    /// each with the time stored for it. Earlier values, reassignments, moves, edits and
    /// tracked time are not kept on the device, so they are missing, and a change whose
    /// author is not stored is ``ActivityActor/unknown``.
    func deviceActivity(_ query: ActivityQuery, in workspace: WorkspaceID?) async throws -> [ActivityEvent]
}

/// Builds events from a task, project or comment the device holds. Shared by the live and
/// the fixture repository, so both follow the same rules.
enum DeviceActivity {
    static func task(
        _ kind: ActivityKind, _ task: TaskItem, at date: Date, by actor: ActivityActor, in project: Project?
    ) -> ActivityEvent {
        ActivityEvent(
            id: id(kind, "task", task.id.rawValue), kind: kind, actor: actor, entity: "task",
            entityID: task.id.rawValue, taskID: task.id, taskTitle: task.title, projectID: project?.id,
            projectName: project?.name, date: date, deletesEntity: kind == .deleted)
    }

    static func project(
        _ kind: ActivityKind, _ project: Project, at date: Date, by actor: ActivityActor
    ) -> ActivityEvent {
        ActivityEvent(
            id: id(kind, "project", project.id.rawValue), kind: kind, actor: actor, entity: "project",
            entityID: project.id.rawValue, projectID: project.id, projectName: project.name, date: date,
            deletesEntity: kind == .deleted)
    }

    static func comment(
        _ kind: ActivityKind, _ comment: TaskComment, at date: Date, by actor: ActivityActor, on task: TaskItem,
        in project: Project?
    ) -> ActivityEvent {
        ActivityEvent(
            id: id(kind, "comment", comment.id.rawValue), kind: kind, actor: actor, entity: "comment",
            entityID: comment.id.rawValue, taskID: task.id, taskTitle: task.title, projectID: project?.id,
            projectName: project?.name, date: date, deletesEntity: kind == .commentDeleted)
    }

    /// Who wrote a comment. A guest's reply carries the account of the page's publisher,
    /// who did not write it.
    static func author(of comment: TaskComment) -> ActivityActor {
        if let guest = comment.guestName { return .guest(guest) }
        return ActivityActor(accountID: comment.authorID, device: nil)
    }

    /// Creating an occurrence record is part of completing or skipping an occurrence.
    static func reportsCreation(of task: TaskItem) -> Bool { !task.isOccurrence }

    /// A skipped occurrence is not a completion (``CompletedList/isCompletion(_:)``).
    static func reportsCompletion(of task: TaskItem) -> Bool { !task.serverFacts.isSkipped }

    /// The record an undone occurrence leaves behind was not deleted by anyone.
    static func reportsDeletion(of task: TaskItem) -> Bool { !TrashContents.isUndoneOccurrence(task) }

    /// Never a server ID: the server names an event after its first operation.
    private static func id(_ kind: ActivityKind, _ entity: String, _ id: String) -> String {
        "device:\(entity):\(id):\(kind.rawValue)"
    }
}

// MARK: - Fixtures

extension FixtureRepository: ActivityReporting {
    /// There is no server to ask.
    public func activity(
        _ query: ActivityQuery, in workspace: WorkspaceID?, after cursor: ActivityCursor?
    ) async throws -> ActivityPage {
        throw ActivityReportError.noServer
    }

    /// From the repository's own rows. They do not say who created or completed a task, so
    /// only comments have an author.
    public nonisolated func deviceActivity(
        _ query: ActivityQuery, in workspace: WorkspaceID?
    ) async throws -> [ActivityEvent] {
        let projects = await Self.current(of: projects()) ?? []
        let directory = await Self.current(of: workspaces()) ?? []
        var tasks = await Self.current(of: completed(.all, limit: .max))?.tasks ?? []
        tasks += await Self.current(of: inbox()) ?? []
        for project in projects { tasks += await Self.current(of: self.project(project.id)) ?? [] }
        let byID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let byProject = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let partition = WorkspacePartition(workspaces: directory, projects: projects)
        let scope = directory.count > 1 ? workspace ?? partition.defaultID : nil

        var events: [ActivityEvent] = []
        for task in byID.values {
            try Task.checkCancellation()
            if let scope, partition.workspace(ofTask: task, parent: { byID[$0] }) != scope { continue }
            let project = task.projectID.flatMap { byProject[$0] }
            if DeviceActivity.reportsCreation(of: task) {
                events.append(DeviceActivity.task(.created, task, at: task.createdAt, by: .unknown, in: project))
            }
            if let completedAt = task.completedAt, DeviceActivity.reportsCompletion(of: task) {
                events.append(DeviceActivity.task(.completed, task, at: completedAt, by: .unknown, in: project))
            }
            for comment in await Self.current(of: comments(of: task.id)) ?? [] {
                let author = DeviceActivity.author(of: comment)
                if let date = comment.createdAt {
                    events.append(
                        DeviceActivity.comment(.commented, comment, at: date, by: author, on: task, in: project))
                }
                if let date = comment.deletedAt {
                    events.append(
                        DeviceActivity.comment(.commentDeleted, comment, at: date, by: .unknown, on: task, in: project))
                }
            }
        }
        return events.filter(query.matches).sorted(by: ActivityEvent.newestFirst)
    }

    private static func current<Element: Sendable>(of stream: AsyncStream<Element>) async -> Element? {
        for await value in stream { return value }
        return nil
    }
}
