import Foundation
import Testing
@testable import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository

private let now = Date(timeIntervalSince1970: 1_800_000_000)

@MainActor
private func makeLists(_ repository: FixtureRepository) -> TaskLists {
    TaskLists(repository: repository, toastDuration: .seconds(60), now: { now })
}

/// The first value of `stream` that satisfies `condition`.
@MainActor
private func first<T: Sendable>(_ stream: AsyncStream<T>, where condition: (T) -> Bool) async -> T? {
    for await value in stream where condition(value) { return value }
    return nil
}

/// Deleting a project from its own screen and restoring from the Trash (issue #393): the
/// window knows which projects it deleted, and a restore withdraws the Undo of that
/// deletion.
@Suite("Project deletion and Trash restore")
@MainActor
struct ProjectDeletionTests {
    private let home = Project(id: "home", name: "Home", position: 1_000)
    private let work = Project(id: "work", name: "Work", position: 2_000)

    private func repository(tasks: [TaskItem] = []) -> FixtureRepository {
        FixtureRepository(projects: [home, work], tasks: tasks, now: { now })
    }

    @Test("A project deleted here is remembered as deleted here; a refused deletion is not")
    func deletedHere() async {
        let repository = repository()
        await repository.setProjectRights(["work": ProjectRights(role: "viewer", isShared: true)])
        let lists = makeLists(repository)
        #expect(lists.structure.projectsDeletedHere.isEmpty)

        #expect(await lists.structure.deleteProject(work) == .notAllowed)
        #expect(lists.structure.projectsDeletedHere.isEmpty)

        #expect(await lists.structure.deleteProject(home) == nil)
        #expect(lists.structure.projectsDeletedHere == ["home"])
    }

    @Test("Restoring the project from the Trash withdraws the Undo of its deletion")
    func restoreWithdrawsUndo() async throws {
        let repository = repository()
        let lists = makeLists(repository)
        #expect(await lists.structure.deleteProject(home) == nil)
        #expect(lists.undo.latestUndo?.action == .structure(StructureUndo(.project, .deleted, name: "Home")))

        let trash = await first(repository.trash()) { $0.contains { $0.id == .project("home") } }
        let item = try #require(trash?.first { $0.id == .project("home") })
        try await lists.restoreFromTrash(item)

        #expect(lists.undo.latestUndo == nil, "Nothing is left to undo")
        #expect(lists.undo.toast == nil)
        let projects = await first(repository.projects()) { $0.contains { $0.id == "home" } }
        #expect(projects != nil, "The project is back")
    }

    @Test("Restoring a deleted task withdraws the Undo of its deletion")
    func restoreTaskWithdrawsUndo() async throws {
        let milk = TaskItem(id: "milk", title: "Buy milk", createdAt: now, position: 1)
        let repository = repository(tasks: [milk])
        let lists = makeLists(repository)
        #expect(await lists.delete(milk))
        #expect(lists.undo.latestUndo?.action == .deleted(title: "Buy milk"))

        let trash = await first(repository.trash()) { $0.contains { $0.id == .task("milk") } }
        let item = try #require(trash?.first { $0.id == .task("milk") })
        try await lists.restoreFromTrash(item)
        #expect(lists.undo.latestUndo == nil)
    }

    @Test("An Undo for something else stays on offer after a restore")
    func otherUndoStays() async throws {
        let milk = TaskItem(id: "milk", title: "Buy milk", createdAt: now, position: 1)
        let repository = repository(tasks: [milk])
        let lists = makeLists(repository)
        #expect(await lists.structure.deleteProject(home) == nil)
        #expect(await lists.delete(milk))

        let trash = await first(repository.trash()) { $0.contains { $0.id == .project("home") } }
        let item = try #require(trash?.first { $0.id == .project("home") })
        try await lists.restoreFromTrash(item)
        #expect(lists.undo.latestUndo?.action == .deleted(title: "Buy milk"), "The task's deletion can still be undone")
    }

    @Test("A restore takes the deletion's step off the shell's undo stack, even below a newer step")
    func restoreWithdrawsStep() async throws {
        let milk = TaskItem(id: "milk", title: "Buy milk", createdAt: now, position: 1)
        let repository = repository(tasks: [milk])
        let lists = makeLists(repository)
        var registered: [UndoToast] = []
        var withdrawn: [CommandID] = []
        lists.undo.onPerform = { registered.append($0) }
        lists.undo.onWithdraw = { withdrawn.append($0) }
        #expect(await lists.structure.deleteProject(home) == nil)
        #expect(await lists.delete(milk))
        #expect(registered.count == 2)

        let trash = await first(repository.trash()) { $0.contains { $0.id == .project("home") } }
        let item = try #require(trash?.first { $0.id == .project("home") })
        try await lists.restoreFromTrash(item)
        #expect(withdrawn == [registered[0].id], "Edit › Undo no longer offers the project's deletion")

        try await lists.restoreFromTrash(item)
        #expect(withdrawn.count == 1, "A step is withdrawn once")
    }

    @Test("A deletion that was undone has no step left to withdraw")
    func undoneDeletionIsNotWithdrawn() async throws {
        let milk = TaskItem(id: "milk", title: "Buy milk", createdAt: now, position: 1)
        let repository = repository(tasks: [milk])
        let lists = makeLists(repository)
        var withdrawn: [CommandID] = []
        lists.undo.onWithdraw = { withdrawn.append($0) }
        #expect(await lists.delete(milk))
        await lists.undo.undo()

        #expect(lists.undo.withdrawUndo { $0 == .deleted(title: "Buy milk") } == nil)
        #expect(withdrawn.isEmpty, "The shell's Redo Delete stays")
    }

    @Test("A restore that fails withdraws nothing")
    func failedRestoreWithdrawsNothing() async throws {
        let repository = repository()
        let lists = makeLists(repository)
        var withdrawn: [CommandID] = []
        lists.undo.onWithdraw = { withdrawn.append($0) }
        #expect(await lists.structure.deleteProject(home) == nil)
        let gone = TrashItem(id: .project("unknown"), title: "Home", deletedAt: now, canRestore: true)
        await #expect(throws: TrashRestoreError.unavailable) { try await lists.restoreFromTrash(gone) }
        #expect(withdrawn.isEmpty)
    }

    @Test("A restore that fails leaves the Undo on offer")
    func failedRestoreKeepsUndo() async throws {
        let repository = repository()
        let lists = makeLists(repository)
        #expect(await lists.structure.deleteProject(home) == nil)
        let gone = TrashItem(id: .project("unknown"), title: "Home", deletedAt: now, canRestore: true)
        await #expect(throws: TrashRestoreError.unavailable) { try await lists.restoreFromTrash(gone) }
        #expect(lists.undo.latestUndo != nil)
    }

    @Test("Which deletion an action is")
    func isDeletion() {
        let project = TrashItem(id: .project("home"), title: " Home ", deletedAt: now, canRestore: true)
        let task = TrashItem(id: .task("milk"), title: "Buy milk", deletedAt: now, canRestore: true)
        #expect(UndoAction.structure(StructureUndo(.project, .deleted, name: "Home")).isDeletion(of: project))
        #expect(!UndoAction.structure(StructureUndo(.project, .deleted, name: "Work")).isDeletion(of: project))
        #expect(!UndoAction.structure(StructureUndo(.project, .changed, name: "Home")).isDeletion(of: project))
        #expect(!UndoAction.structure(StructureUndo(.label, .deleted, name: "Home")).isDeletion(of: project))
        #expect(!UndoAction.structure(StructureUndo(.project, .deleted, name: "Buy milk")).isDeletion(of: task))
        #expect(UndoAction.deleted(title: "Buy milk").isDeletion(of: task))
        #expect(!UndoAction.deleted(title: "Buy bread").isDeletion(of: task))
        #expect(!UndoAction.deleted(title: " Home ").isDeletion(of: project))
        #expect(UndoAction.deletedTasks(count: 3).isDeletion(of: task))
        #expect(!UndoAction.completed(title: "Buy milk").isDeletion(of: task))
    }
}
