import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence

private let home = Fixtures.SampleProject.home.id(.english)
private let work = Fixtures.SampleProject.work.id(.english)
private let errands = Fixtures.errandsLabel(.english)

/// The sample plus trees around completed parents (issues #136 and #408):
/// - `kp` (Home, completed) with the open subtasks `k-today` (due today), `k-later` (due
///   in five days), `k-label` (Errands) and `k-grand` (below `k-today`); `k-done`, completed;
///   and `orphan`, due today but in Work, so not its subtask.
/// - `ip` (no project, completed) with `k-inbox`, an open Inbox task.
/// - `dp` (Home, completed and deleted) with `d-child`.
/// - `op` (Home, open) with `o-child`.
/// - `loop`, open, its own parent.
///
/// `kept` names the open subtasks with a live completed ancestor in their project: the
/// ones upstream's web app hides ("kept subtasks") and this client lists.
private func keptData(now: Date, calendar: Calendar) -> (data: FixtureDataset, kept: Set<TaskID>) {
    var data = Fixtures.sample(.english)
    let today = CalendarDay(now, in: calendar)
    func task(
        _ id: TaskID, _ title: String, project: ProjectID? = home, parent: TaskID? = nil, due: CalendarDay? = nil,
        completed: Bool = false, deleted: Bool = false, labels: [LabelID] = []
    ) -> TaskItem {
        var task = TaskItem(
            id: id, title: title, due: due.map(Due.allDay), labelIDs: labels, projectID: project, parentID: parent,
            createdAt: now, position: 1)
        if completed { task.completedAt = now.addingTimeInterval(-3_600) }
        if deleted { task.deletedAt = now.addingTimeInterval(-60) }
        return task
    }
    data.tasks += [
        task("kp", "Kept parent", completed: true),
        task("k-today", "Kept today", parent: "kp", due: today),
        task("k-later", "Kept later", parent: "kp", due: today.adding(days: 5)),
        task("k-label", "Kept errand", parent: "kp", labels: [errands]),
        task("k-grand", "Kept grandchild", parent: "k-today"),
        task("k-done", "Kept done", parent: "kp", completed: true),
        task("orphan", "Kept orphan", project: work, parent: "kp", due: today),
        task("ip", "Inbox parent", project: nil, completed: true),
        task("k-inbox", "Kept inbox", project: nil, parent: "ip"),
        task("dp", "Deleted parent", completed: true, deleted: true),
        task("d-child", "Kept by nobody", parent: "dp", due: today),
        task("op", "Open parent"),
        task("o-child", "Kept open child", parent: "op", due: today),
        task("loop", "Kept loop", parent: "loop", due: today),
    ]
    return (data, ["k-today", "k-later", "k-label", "k-grand", "k-inbox"])
}

/// The open subtasks of a completed parent in every ``LocalStore`` (issue #408, which
/// replaced the hiding rule of issue #136): they stay in every list, count and search like
/// any open task, and in their parent's subtasks; ``LocalStore/visibleTaskSnapshot(_:)``
/// finds every task that is not deleted.
@Suite("LocalStore: open subtasks of a completed parent and the single-task read")
struct CompletedParentSubtasksStoreTests {
    let now = Fixtures.referenceDate
    let calendar = Fixtures.referenceCalendar

    @Test("Open subtasks of a completed parent stay in every list, count and search, at any depth",
          arguments: StoreKind.allCases)
    func listedEverywhere(kind: StoreKind) async throws {
        let (data, kept) = keptData(now: now, calendar: calendar)
        let store = try kind.make()
        try await seed(store, data)

        let today = try await store.todaySnapshot(now: now, calendar: calendar).all.map(\.id)
        #expect(Set(["k-today", "orphan", "d-child", "o-child", "loop"]).isSubset(of: today))

        let upcoming = try await store.upcomingSnapshot(now: now, calendar: calendar).flatMap(\.tasks).map(\.id)
        #expect(upcoming.contains("k-later"))
        #expect(try await store.inboxSnapshot().map(\.id).contains("k-inbox"))
        let homeList = try await store.projectSnapshot(home).map(\.id)
        #expect(Set(["k-today", "k-later", "k-label", "k-grand"]).isSubset(of: homeList))
        #expect(Set(["op", "o-child", "d-child", "loop"]).isSubset(of: homeList))
        #expect(!homeList.contains("kp") && !homeList.contains("k-done"), "Completed tasks are not open")
        #expect(try await store.projectSnapshot(work).map(\.id).contains("orphan"))
        let grouped = try await store.groupedProjectSnapshot(home).flatMap(\.tasks).map(\.id)
        #expect(Set(["k-today", "k-later", "k-label", "k-grand"]).isSubset(of: grouped))
        let labelled = try await store.labelTasksSnapshot(errands).map(\.id)
        #expect(labelled.contains(T.buyMilk.en) && labelled.contains("k-label"))
        #expect(
            try await Set(store.searchSnapshot("Kept").map(\.id))
                == kept.union(["kp", "k-done", "orphan", "d-child", "o-child", "loop"]))

        // The counts are those of the same tasks without a parent: the parent's
        // completion changes nothing for them.
        let reference = try kind.make()
        var withoutParents = data
        for index in withoutParents.tasks.indices where kept.contains(withoutParents.tasks[index].id) {
            withoutParents.tasks[index].parentID = nil
        }
        try await seed(reference, withoutParents)
        #expect(
            try await store.openTaskCountsSnapshot(now: now, calendar: calendar)
                == reference.openTaskCountsSnapshot(now: now, calendar: calendar))
    }

    @Test("Their reminders are still scheduled; a completed or deleted task's are not", arguments: StoreKind.allCases)
    func reminders(kind: StoreKind) async throws {
        let store = try kind.make()
        try await seed(store, keptData(now: now, calendar: calendar).data)
        let fire = now.addingTimeInterval(3_600)
        try await store.write { tx in
            for id in ["k-today", "k-grand", "kp", "dp", "o-child"] as [TaskID] {
                try tx.upsertReminder(
                    Reminder(id: ReminderID("r-\(id.rawValue)"), taskID: id, kind: .absolute, fireAt: fire))
            }
        }
        // The sample's own reminders aside.
        let scheduled = Set(try await store.reminderSnapshot().tasks.map(\.id))
        #expect(scheduled.intersection(["k-today", "k-grand", "kp", "dp", "o-child"]) == ["k-today", "k-grand", "o-child"])
    }

    @Test("They stay in their parent's subtasks", arguments: StoreKind.allCases)
    func shownUnderTheirParent(kind: StoreKind) async throws {
        let store = try kind.make()
        try await seed(store, keptData(now: now, calendar: calendar).data)
        #expect(
            Set(try await store.subtasksSnapshot(of: "kp").map(\.id)) == ["k-today", "k-later", "k-label", "k-done"])
        #expect(try await store.subtasksSnapshot(of: "k-today").map(\.id) == ["k-grand"])
        #expect(try await store.subtasksSnapshot(of: "ip").map(\.id) == ["k-inbox"])
    }

    @Test("Reopening or completing the parent leaves them listed; completing one takes only that one out",
          arguments: StoreKind.allCases)
    func reopenAndComplete(kind: StoreKind) async throws {
        let store = try kind.make()
        try await seed(store, keptData(now: now, calendar: calendar).data)
        let calendar = calendar
        let now = now
        let stream = store.observeToday(calendar: calendar, now: { now })
        #expect(await value(from: stream) { $0.all.map(\.id).contains("k-today") } != nil)

        try await store.write { tx in
            var parent = try #require(try tx.task("kp"))
            parent.completedAt = nil
            try tx.upsertTask(parent)
        }
        #expect(try await store.todaySnapshot(now: now, calendar: calendar).all.map(\.id).contains("k-today"))
        #expect(try await store.projectSnapshot(home).map(\.id).contains("kp"), "The parent is open again")
        #expect(try await store.projectSnapshot(home).map(\.id).contains("k-grand"))

        // Completing only the child in between leaves the grandchild listed.
        try await store.write { tx in
            var child = try #require(try tx.task("k-today"))
            child.completedAt = now
            try tx.upsertTask(child)
        }
        #expect(await value(from: stream) { !$0.all.map(\.id).contains("k-today") } != nil)
        #expect(try await store.projectSnapshot(home).map(\.id).contains("k-grand"))
    }

    @Test("The single-task read finds open and completed tasks, never deleted ones",
          arguments: StoreKind.allCases)
    func visibleTask(kind: StoreKind) async throws {
        let store = try kind.make()
        var data = keptData(now: now, calendar: calendar).data
        var parked = TaskItem(id: "parked", title: "Parked", parentID: "ip", createdAt: now, position: 2)
        parked.start = .someday
        data.tasks.append(parked)
        try await seed(store, data)

        #expect(try await store.visibleTaskSnapshot("k-grand")?.title == "Kept grandchild")
        #expect(try await store.visibleTaskSnapshot("kp")?.isCompleted == true)
        #expect(try await store.visibleTaskSnapshot("parked")?.start == .someday, "Someday without a project")
        #expect(try await store.visibleTaskSnapshot("dp") == nil, "Deleted")
        #expect(try await store.visibleTaskSnapshot("unknown") == nil)

        // The sync state is derived, as in the lists.
        var edited = try #require(try await store.task("parked"))
        edited.title = "Parked, edited"
        try await store.applyLocalChange(
            LocalChange(
                commandID: "edit", tasks: [edited],
                ops: [LocalOp(entity: .task("parked"), field: "title", value: json("\"Parked, edited\""))], now: now))
        #expect(try await store.visibleTaskSnapshot("parked")?.syncState == .notSynced)

        try await store.write { try $0.setProjectDeletedAt(home, now) }
        #expect(try await store.visibleTaskSnapshot("kp") == nil, "In a deleted project")
    }

    @Test("The single-task observation follows edits and a deletion", arguments: StoreKind.allCases)
    func observeVisibleTask(kind: StoreKind) async throws {
        let store = try kind.make()
        try await seed(store, keptData(now: now, calendar: calendar).data)
        let stream = store.observeVisibleTask("k-label")
        #expect(await value(from: stream) { $0?.title == "Kept errand" } != nil)

        try await store.write { tx in
            var task = try #require(try tx.task("k-label"))
            task.title = "Renamed"
            try tx.upsertTask(task)
        }
        #expect(await value(from: stream) { $0?.title == "Renamed" } != nil)

        let now = now
        try await store.write { tx in
            var task = try #require(try tx.task("k-label"))
            task.deletedAt = now
            try tx.upsertTask(task)
        }
        #expect(await value(from: stream) { $0 == nil } != nil)
    }
}

/// Migration v8 (issue #136): the `parent_id` index.
@Suite("SQLiteLocalStore: migration v8")
struct ParentIndexMigrationTests {
    @Test("A version 7 database gets the parent_id index; rows are kept")
    func migrationV8() async throws {
        let url = try TemporaryDatabase.makeURL()
        let queue = try DatabaseQueue(path: url.path)
        try SQLiteSchema.migrator(deviceID: { "opentodo-apple:v7-device" }).migrate(queue, upTo: "v7")
        try await queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO tasks (id, title, priority, created_at, position) VALUES ('parent', 'Parent', 4, 0, 1);
                    INSERT INTO tasks (id, title, priority, parent_id, created_at, position)
                        VALUES ('child', 'Child', 4, 'parent', 0, 2);
                    """)
        }
        try queue.close()

        let store = try SQLiteLocalStore(fileURL: url)
        #expect(try await store.appliedMigrations() == SQLiteLocalStore.knownMigrations)
        #expect(try await store.subtasksSnapshot(of: "parent").map(\.id) == ["child"])
        #expect(try await store.syncCheckpoint().deviceID == "opentodo-apple:v7-device")

        let reopened = try DatabaseQueue(path: url.path)
        let plan = try await reopened.read { db in
            try Row.fetchAll(
                db, sql: "EXPLAIN QUERY PLAN SELECT id FROM tasks WHERE parent_id = ?", arguments: ["parent"]
            ).map { $0["detail"] as String }
        }
        #expect(plan.contains { $0.contains("tasks_by_parent") }, "The subtask read uses the index: \(plan)")
    }
}
