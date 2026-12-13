import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Synchronization
import Testing
@testable import OpenTodoRepository

private let deletion = Fixtures.referenceDate.addingTimeInterval(-90)

/// A parent with a subtask and a sub-subtask, as a subtree deletion sees them.
private func tree(at date: Date) -> [TaskItem] {
    let project: ProjectID = "project-1"
    return [
        TaskItem(id: "root", title: "Root", projectID: project, createdAt: date, position: 1),
        TaskItem(id: "child", title: "Child", projectID: project, parentID: "root", createdAt: date, position: 1),
        TaskItem(
            id: "grandchild", title: "Grandchild", projectID: project, parentID: "child", createdAt: date, position: 1),
    ]
}

/// A clock that moves on by one second each time it is read.
private final class TickingClock: Sendable {
    private let date = Mutex(Fixtures.referenceDate)

    func now() -> Date {
        date.withLock { date in
            date = date.addingTimeInterval(1)
            return date
        }
    }
}

/// One `deleted_at` per deleted subtree (issue #148): delete commands that carry the same
/// time write it on every task, however much time passes while they are performed, in both
/// repositories and both local stores. Upstream's Trash restores with a parent only the
/// descendants that share its `deleted_at`.
@Suite("Repository: one deleted_at per subtree")
struct SubtreeDeleteTimeTests {
    @Test("FixtureRepository: every task gets the command's time, also after undo and redo")
    func fixture() async throws {
        let clock = TickingClock()
        let project = Project(id: "project-1", name: "One", position: 1)
        let repository = FixtureRepository(
            projects: [project], tasks: tree(at: Fixtures.referenceDate), calendar: Fixtures.referenceCalendar,
            now: { clock.now() })
        var ids: [CommandID] = []
        for id in ["root", "child", "grandchild"] as [TaskID] {
            let task = try #require(await repository.task(id) as TaskItem?)
            ids.append(try await repository.perform(.delete(task, at: deletion)))
        }
        let ids3: [TaskID] = ["root", "child", "grandchild"]
        func deletionTimes() async -> [Date?] {
            var times: [Date?] = []
            for id in ids3 { times.append(await repository.task(id)?.deletedAt) }
            return times
        }
        #expect(await deletionTimes() == [deletion, deletion, deletion])

        var redos: [CommandID] = []
        for id in ids.reversed() { redos.append(try await repository.undo(id)) }
        #expect(await deletionTimes() == [nil, nil, nil])
        for id in redos.reversed() { try await repository.undo(id) }
        #expect(await deletionTimes() == [deletion, deletion, deletion], "Redo: the same time")
    }

    @Test(
        "LiveRepository: every task and every deleted_at op get the command's time, also after undo and redo",
        arguments: StoreKind.allCases)
    func live(kind: StoreKind) async throws {
        let project = Project(id: "project-1", name: "One", position: 1)
        let h = try await Harness(kind, tasks: tree(at: Fixtures.referenceDate), projects: [project])
        var ids: [CommandID] = []
        for id in ["root", "child", "grandchild"] as [TaskID] {
            h.clock.advance(by: 1)
            let task = try #require(try await h.task(id))
            ids.append(try await h.repository.perform(.delete(task, at: deletion)))
        }
        for id in ["root", "child", "grandchild"] as [TaskID] {
            #expect(try await h.task(id)?.deletedAt == deletion, "\(id)")
        }
        let ops = try await h.outbox().filter { $0.field == "deleted_at" && $0.commandID.map(ids.contains) == true }
        #expect(ops.count == 3)
        #expect(ops.allSatisfy { jsonValue($0.value) == .number(1_773_223_110_000) }, "Reference date - 90 s")

        var redos: [CommandID] = []
        for id in ids.reversed() {
            h.clock.advance(by: 1)
            redos.append(try await h.repository.undo(id))
        }
        #expect(try await h.task("child")?.isDeleted == false)
        for id in redos.reversed() {
            h.clock.advance(by: 1)
            try await h.repository.undo(id)
        }
        for id in ["root", "child", "grandchild"] as [TaskID] {
            #expect(try await h.task(id)?.deletedAt == deletion, "Redo of \(id): the same time")
        }
    }
}
