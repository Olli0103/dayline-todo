import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

private let home = Fixtures.SampleProject.home.id(.english)
private let work = Fixtures.SampleProject.work.id(.english)
private let parent = T.longTitle.id(.english)
private let boxes = T.labelBoxes.id(.english)

/// The sample's `longTitle` (Home) with a deeper tree: `labelBoxes` (open) with a grandchild
/// and a great-grandchild, a completed subtask, one parked in Someday, a deleted one, one
/// in another project (an orphan), and two other tasks that are each other's parent.
private func treeTasks(now: Date) -> [TaskItem] {
    func child(_ id: TaskID, of parent: TaskID, position: Double, project: ProjectID? = home) -> TaskItem {
        TaskItem(id: id, title: id.rawValue, projectID: project, parentID: parent, createdAt: now, position: position)
    }
    var done = child("done", of: parent, position: 3_500)
    done.completedAt = now
    var someday = child("someday", of: parent, position: 5_000)
    someday.start = .someday
    var deleted = child("deleted", of: parent, position: 1)
    deleted.deletedAt = now
    return Fixtures.sample(.english).tasks + [
        done, someday, deleted,
        child("grandchild", of: boxes, position: 1),
        child("great-grandchild", of: "grandchild", position: 1),
        child("orphan", of: parent, position: 2, project: work),
        // A cycle sync can leave behind (it never rejects for tree reasons): each is the
        // other's parent.
        child("loop-a", of: "loop-b", position: 1),
        child("loop-b", of: "loop-a", position: 1),
    ]
}

private let expectedDirect: [TaskID] = ["done", boxes, "someday"]
private let expectedSubtree: [TaskID] = ["done", boxes, "grandchild", "great-grandchild", "someday"]

/// The subtask query and the subtree walk (issue #125) in both repositories.
@Suite("Repository: subtasks")
struct SubtasksRepositoryTests {
    let now = Fixtures.referenceDate

    private func fixtureRepository() -> FixtureRepository {
        let data = Fixtures.sample(.english)
        return FixtureRepository(
            projects: data.projects, tasks: treeTasks(now: now), calendar: Fixtures.referenceCalendar,
            now: { Fixtures.referenceDate })
    }

    @Test("FixtureRepository: direct subtasks, open and completed, and the subtree depth first")
    func fixture() async throws {
        let repository = fixtureRepository()
        #expect(await firstValue(from: repository.subtasks(of: parent))?.map(\.id) == expectedDirect)
        #expect(await firstValue(from: repository.subtasks(of: "unknown")) == [])
        #expect(try await repository.subtree(of: parent).map(\.id) == expectedSubtree)
        #expect(try await repository.subtree(of: T.buyMilk.id(.english)) == [])
        #expect(try await repository.subtree(of: "loop-a").map(\.id) == ["loop-b"], "A cycle ends")

        // The stream follows changes: completed stays, moved to another project leaves.
        let stream = repository.subtasks(of: parent)
        let task = try #require(await repository.task(boxes))
        try await repository.perform(.complete(task, at: now))
        #expect(await firstValue(from: stream) { $0.first { $0.id == boxes }?.isCompleted == true } != nil)
        let completed = try #require(await repository.task(boxes))
        try await repository.perform(try #require(Command.move(completed, toProject: work)))
        #expect(await firstValue(from: stream) { $0.map(\.id) == ["done", "someday"] } != nil)
    }

    @Test("A deleted subtask is hidden; undoing the delete brings it back")
    func deletedSubtask() async throws {
        let repository = fixtureRepository()
        let task = try #require(await repository.task(boxes))
        let deleteID = try await repository.perform(.delete(task))
        #expect(await repository.subtasksSnapshot(of: parent).map(\.id) == ["done", "someday"])
        try await repository.undo(deleteID)
        #expect(await repository.subtasksSnapshot(of: parent).map(\.id) == expectedDirect)
    }

    @Test("LiveRepository: the same subtasks and subtree as the fixture repository", arguments: StoreKind.allCases)
    func live(kind: StoreKind) async throws {
        let data = Fixtures.sample(.english)
        let h = try await Harness(kind, tasks: treeTasks(now: now), projects: data.projects)
        #expect(await firstValue(from: h.repository.subtasks(of: parent))?.map(\.id) == expectedDirect)
        #expect(try await h.repository.subtree(of: parent).map(\.id) == expectedSubtree)
        #expect(try await h.repository.subtree(of: "loop-a").map(\.id) == ["loop-b"])

        // A local move is seen at once, before any sync.
        let stream = h.repository.subtasks(of: parent)
        let task = try #require(try await h.task(boxes))
        try await h.repository.perform(try #require(Command.move(task, toProject: work)))
        #expect(await firstValue(from: stream) { $0.map(\.id) == ["done", "someday"] } != nil)
    }
}
