import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence

private let home = Fixtures.SampleProject.home.id(.english)
private let work = Fixtures.SampleProject.work.id(.english)

/// The sample's `longTitle` (Home) with `labelBoxes` as its open subtask, plus subtasks of
/// every other kind: completed, parked in Someday, deferred, deleted, a grandchild, one in
/// another project (an orphan) and a task that names itself as its parent.
private func treeData(now: Date) -> FixtureDataset {
    var data = Fixtures.sample(.english)
    func child(_ id: TaskID, position: Double, parent: TaskID = T.longTitle.en, project: ProjectID? = home)
        -> TaskItem
    {
        TaskItem(id: id, title: id.rawValue, projectID: project, parentID: parent, createdAt: now, position: position)
    }
    var done = child("done", position: 3_500)
    done.completedAt = now
    var someday = child("someday", position: 4_000)
    someday.start = .someday
    var deferred = child("deferred", position: 9_000)
    deferred.start = .date(CalendarDay(year: 2026, month: 4, day: 1))
    var deleted = child("deleted", position: 1)
    deleted.deletedAt = now
    data.tasks += [
        done, someday, deferred, deleted,
        child("grandchild", position: 1, parent: T.labelBoxes.en),
        child("orphan-in-work", position: 2, project: work),
        child("self-parent", position: 3, parent: "self-parent"),
    ]
    return data
}

/// The subtask query (issue #125) in every ``LocalStore``.
@Suite("LocalStore: subtasks")
struct SubtasksStoreTests {
    let now = Fixtures.referenceDate

    @Test("Direct subtasks, open and completed, in list order; never deleted, deeper or orphaned ones",
          arguments: StoreKind.allCases)
    func directSubtasks(kind: StoreKind) async throws {
        let store = try kind.make()
        try await seed(store, treeData(now: now))

        var rows = store.observeSubtaskRows().makeAsyncIterator()
        let all = try #require(await rows.next())
        #expect(all.filter { $0.parentID == T.longTitle.en }.map(\.id) == ["done", T.labelBoxes.en, "someday", "deferred"])
        #expect(all.contains { $0.id == "grandchild" })
        #expect(!all.contains { ["orphan-in-work", "self-parent", "deleted"].contains($0.id.rawValue) })

        // Same position as `someday`: the ID breaks the tie.
        #expect(
            try await store.subtasksSnapshot(of: T.longTitle.en).map(\.id)
                == ["done", T.labelBoxes.en, "someday", "deferred"])
        #expect(try await store.subtasksSnapshot(of: T.longTitle.en).first?.isCompleted == true)
        #expect(try await store.subtasksSnapshot(of: T.labelBoxes.en).map(\.id) == ["grandchild"])
        #expect(try await store.subtasksSnapshot(of: T.buyMilk.en) == [])
        #expect(try await store.subtasksSnapshot(of: "unknown") == [])
        #expect(try await store.subtasksSnapshot(of: "self-parent") == [], "A task is not its own subtask")
    }

    @Test("Sync states are derived, a deleted parent has none, a deleted project hides them",
          arguments: StoreKind.allCases)
    func statesAndVisibility(kind: StoreKind) async throws {
        let store = try kind.make()
        try await seed(store, treeData(now: now))
        var boxes = try #require(try await store.task(T.labelBoxes.en))
        boxes.title = "Edited"
        let edited = boxes
        try await store.applyLocalChange(
            LocalChange(
                commandID: "edit", tasks: [edited],
                ops: [LocalOp(entity: .task(edited.id), field: "title", value: json("\"Edited\""))], now: now))
        let subtasks = try await store.subtasksSnapshot(of: T.longTitle.en)
        #expect(subtasks.first { $0.id == T.labelBoxes.en }?.syncState == .notSynced)
        #expect(subtasks.first { $0.id == "done" }?.syncState == .synced)

        try await store.write { tx in
            var parent = try #require(try tx.task(T.labelBoxes.en))
            parent.deletedAt = now
            try tx.upsertTask(parent)
        }
        #expect(try await store.subtasksSnapshot(of: T.labelBoxes.en) == [], "A deleted parent's children are orphans")

        try await store.write { try $0.setProjectDeletedAt(home, now) }
        #expect(try await store.subtasksSnapshot(of: T.longTitle.en) == [])
    }

    @Test("The observation follows completion, a move to another project and a new subtask",
          arguments: StoreKind.allCases)
    func observation(kind: StoreKind) async throws {
        let store = try kind.make()
        try await seed(store, Fixtures.sample(.english))
        let stream = store.observeSubtasks(of: T.longTitle.en)
        #expect(await value(from: stream) { $0.map(\.id) == [T.labelBoxes.en] } != nil)

        try await store.write { tx in
            var boxes = try #require(try tx.task(T.labelBoxes.en))
            boxes.completedAt = now
            try tx.upsertTask(boxes)
        }
        #expect(await value(from: stream) { $0.first?.isCompleted == true } != nil, "Completed stays")

        try await store.write { tx in
            var boxes = try #require(try tx.task(T.labelBoxes.en))
            boxes.projectID = work
            try tx.upsertTask(boxes)
        }
        #expect(await value(from: stream) { $0.isEmpty } != nil, "In another project it is an orphan")

        try await store.write { tx in
            try tx.upsertTask(
                TaskItem(
                    id: "new", title: "New", projectID: home, parentID: T.longTitle.en, createdAt: now,
                    position: 1))
        }
        #expect(await value(from: stream) { $0.map(\.id) == ["new"] } != nil)
    }
}
