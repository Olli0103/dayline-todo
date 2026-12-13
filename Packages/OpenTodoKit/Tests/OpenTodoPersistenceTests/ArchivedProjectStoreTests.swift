import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence

/// Issue #418: a project's `archived` in every store, and migration v18 with its back-fill
/// from the registers.
@Suite("LocalStore: archived projects")
struct ArchivedProjectStoreTests {
    let now = Date(timeIntervalSince1970: 1_765_000_000)

    @Test("A project's archived state is stored and read back", arguments: StoreKind.allCases)
    func roundTrip(kind: StoreKind) async throws {
        let store = try kind.make()
        let active = Project(id: "a", name: "Website", position: 1)
        let archived = Project(id: "b", name: "Trip 2026", position: 2, isArchived: true)
        try await store.write { tx in
            try tx.upsertProject(active)
            try tx.upsertProject(archived)
        }
        // An archived project is not deleted: it stays in the list of projects, marked.
        #expect(try await store.projectsSnapshot() == [active, archived])
        #expect(try await store.projectsSnapshot().active == [active])
        #expect(try await store.projectsSnapshot().archived == [archived])

        var restored = archived
        restored.isArchived = false
        let back = restored
        try await store.write { tx in try tx.upsertProject(back) }
        #expect(try await store.projectsSnapshot().archived.isEmpty)
    }

    @Test("An archived project keeps its tasks: they stay where the store listed them", arguments: StoreKind.allCases)
    func tasksAreKept(kind: StoreKind) async throws {
        // "It and its tasks are kept as they are" (upstream docs/archived-projects.md v1.15.0).
        let store = try kind.make()
        let project = Project(id: "p", name: "Trip 2026", position: 1, isArchived: true)
        let task = TaskItem(id: "t", title: "Book the ferry", projectID: "p", createdAt: now)
        try await store.write { tx in
            try tx.upsertProject(project)
            try tx.upsertTask(task)
        }
        #expect(try await store.task("t")?.projectID == "p")
        #expect(try await store.projectSnapshot("p").map(\.id) == ["t"])
    }

    @Test(
        "Today, Upcoming and their counts leave out the tasks of archived projects; the project keeps its own",
        arguments: StoreKind.allCases)
    func dayLists(kind: StoreKind) async throws {
        // Upstream web/src/lib/dayLists.ts v1.15.0, `withoutArchived`; the counts follow the
        // lists (owner decision 2026-12-12).
        let store = try kind.make()
        let today = Fixtures.referenceDate
        let calendar = Fixtures.referenceCalendar
        let archived = Project(id: "old", name: "Trip 2026", position: 1, isArchived: true)
        let active = Project(id: "home", name: "Home", position: 2)
        let tasks = [
            TaskItem(id: "old-today", title: "A", due: .allDay(year: 2026, month: 3, day: 11), projectID: "old", createdAt: now),
            TaskItem(id: "old-late", title: "B", due: .allDay(year: 2026, month: 3, day: 9), projectID: "old", createdAt: now),
            TaskItem(id: "old-soon", title: "C", due: .allDay(year: 2026, month: 3, day: 13), projectID: "old", createdAt: now),
            TaskItem(id: "home-today", title: "D", due: .allDay(year: 2026, month: 3, day: 11), projectID: "home", createdAt: now),
            TaskItem(id: "home-late", title: "E", due: .allDay(year: 2026, month: 3, day: 9), projectID: "home", createdAt: now),
            TaskItem(id: "home-soon", title: "F", due: .allDay(year: 2026, month: 3, day: 13), projectID: "home", createdAt: now),
            TaskItem(id: "inbox-today", title: "G", due: .allDay(year: 2026, month: 3, day: 11), createdAt: now),
        ]
        try await store.write { tx in
            try tx.upsertProject(archived)
            try tx.upsertProject(active)
            for task in tasks { try tx.upsertTask(task) }
        }

        let buckets = try await store.todaySnapshot(now: today, calendar: calendar)
        #expect(Set(buckets.all.map(\.id)) == ["home-today", "home-late", "inbox-today"])
        let upcoming = try await store.upcomingSnapshot(now: today, calendar: calendar)
        #expect(upcoming.flatMap(\.tasks).map(\.id) == ["home-soon"])
        let counts = try await store.openTaskCountsSnapshot(now: today, calendar: calendar)
        #expect(counts.today == 3)
        #expect(counts.overdue == 1)
        // The archived project's own list and count keep its tasks.
        #expect(counts.projects["old"] == 3)
        #expect(try await store.projectSnapshot("old").count == 3)

        // Restored: everything is back.
        var restored = archived
        restored.isArchived = false
        let back = restored
        try await store.write { tx in try tx.upsertProject(back) }
        #expect(try await store.todaySnapshot(now: today, calendar: calendar).all.count == 5)
        #expect(try await store.upcomingSnapshot(now: today, calendar: calendar).flatMap(\.tasks).count == 2)
        let after = try await store.openTaskCountsSnapshot(now: today, calendar: calendar)
        #expect(after.today == 5)
        #expect(after.overdue == 2)
    }

    @Test(
        "Planned, Assigned to me, label lists, Completed and Spotlight leave out an archived project's tasks",
        arguments: StoreKind.allCases)
    func otherLists(kind: StoreKind) async throws {
        // Owner decision 2026-12-12: only the archived project's own lists and Search show them.
        let store = try kind.make()
        let today = Fixtures.referenceDate
        let calendar = Fixtures.referenceCalendar
        let archived = Project(id: "old", name: "Trip 2026", position: 1, isArchived: true)
        let active = Project(id: "home", name: "Home", position: 2)
        let label = TaskLabel(id: "l", name: "errand", position: 1)
        var tasks: [TaskItem] = []
        for project in ["old", "home"] {
            var planned = TaskItem(id: TaskID("\(project)-planned"), title: "Planned", projectID: ProjectID(project), createdAt: now)
            planned.sector = TimeSector(wireValue: "2026-W12")
            let assigned = TaskItem(
                id: TaskID("\(project)-assigned"), title: "Assigned", projectID: ProjectID(project), assigneeID: "me",
                createdAt: now)
            let labelled = TaskItem(
                id: TaskID("\(project)-labelled"), title: "Labelled", labelIDs: ["l"], projectID: ProjectID(project),
                createdAt: now)
            let done = TaskItem(
                id: TaskID("\(project)-done"), title: "Done", completedAt: today.addingTimeInterval(-60),
                projectID: ProjectID(project), createdAt: now)
            tasks += [planned, assigned, labelled, done]
        }
        let all = tasks
        try await store.write { tx in
            try tx.upsertProject(archived)
            try tx.upsertProject(active)
            try tx.upsertLabel(label)
            for task in all { try tx.upsertTask(task) }
        }

        func spotlight() async -> Set<TaskID> {
            var iterator = store.observeSpotlightTasks(calendar: calendar, now: { today }).makeAsyncIterator()
            return Set((await iterator.next() ?? []).map(\.id))
        }
        #expect(try await store.plannedSnapshot().map(\.id) == ["home-planned"])
        #expect(try await store.assignedSnapshot(to: "me").map(\.id) == ["home-assigned"])
        #expect(try await store.labelTasksSnapshot("l").map(\.id) == ["home-labelled"])
        #expect(try await store.completedSnapshot(.all, limit: 10).tasks.map(\.id) == ["home-done"])
        #expect(try await store.completedSnapshot(.all, limit: 10).totalCount == 1)
        #expect(
            try await store.completedTodaySnapshot(now: today, calendar: calendar, dayStartMinutes: 0).map(\.id)
                == ["home-done"])
        #expect(await spotlight() == ["home-planned", "home-assigned", "home-labelled"])
        // The archived project's own lists, and Search, keep them.
        #expect(try await store.projectSnapshot("old").count == 3)
        #expect(try await store.completedSnapshot(.project("old"), limit: 10).tasks.map(\.id) == ["old-done"])
        #expect(try await store.searchSnapshot("Planned").count == 2)

        // Restored: they are back in every list and in the index.
        var restored = archived
        restored.isArchived = false
        let back = restored
        try await store.write { tx in try tx.upsertProject(back) }
        #expect(try await store.plannedSnapshot().count == 2)
        #expect(try await store.assignedSnapshot(to: "me").count == 2)
        #expect(try await store.labelTasksSnapshot("l").count == 2)
        #expect(try await store.completedSnapshot(.all, limit: 10).totalCount == 2)
        #expect(
            try await store.completedTodaySnapshot(now: today, calendar: calendar, dayStartMinutes: 0).count == 2)
        #expect(await spotlight().count == 6)
    }

    @Test("Archiving or restoring a project replans the reminders", arguments: StoreKind.allCases)
    func reminderRevision(kind: StoreKind) async throws {
        // The scheduler follows ``LocalStore/reminderChanges()``: a project restored by
        // sync must plan the reminders of its tasks again.
        let store = try kind.make()
        let project = Project(id: "p", name: "Trip 2026", position: 1, isArchived: true)
        let task = TaskItem(id: "t", title: "Book the ferry", projectID: "p", createdAt: now)
        let reminder = Reminder(id: "r", taskID: "t", kind: .absolute, fireAt: now.addingTimeInterval(3_600))
        try await store.write { tx in
            try tx.upsertProject(project)
            try tx.upsertTask(task)
            try tx.upsertReminder(reminder)
        }
        let before = store.reminderRevision
        #expect(try await store.reminderSnapshot().projects.map(\.isArchived) == [true])

        var restored = project
        restored.isArchived = false
        let back = restored
        try await store.write { tx in try tx.upsertProject(back) }
        #expect(store.reminderRevision > before)
        #expect(try await store.reminderSnapshot().projects.map(\.isArchived) == [false])
    }

    @Test("A version 17 database is migrated to v18; archived projects come from the registers")
    func migrationV18() async throws {
        let url = try TemporaryDatabase.makeURL()
        let queue = try DatabaseQueue(path: url.path)
        try SQLiteSchema.migrator(deviceID: { "opentodo-apple:v17-device" }).migrate(queue, upTo: "v17")
        try await queue.write { db in
            for id in ["archived", "active", "restored", "broken", "no-register"] {
                try db.execute(
                    sql: "INSERT INTO projects (id, name, position) VALUES (?, 'Kept', 1)", arguments: [id])
            }
            let registers: [(String, String)] = [
                ("archived", "true"),
                ("active", "false"),
                ("restored", "null"),
                ("broken", #""yes""#),
                ("no-row", "true"),
            ]
            for (id, value) in registers {
                try db.execute(
                    sql: """
                        INSERT INTO field_registers (entity, entity_id, field, value, ts, device)
                        VALUES ('project', ?, 'archived', ?, 1, 'd')
                        """,
                    arguments: [id, Data(value.utf8)])
            }
            // Another entity's field of the same name is not a project's.
            try db.execute(
                sql: """
                    INSERT INTO field_registers (entity, entity_id, field, value, ts, device)
                    VALUES ('task', 'active', 'archived', ?, 1, 'd')
                    """,
                arguments: [Data("true".utf8)])
        }
        try queue.close()

        let store = try SQLiteLocalStore(fileURL: url)

        #expect(try await store.appliedMigrations().contains("v18"))
        #expect(try await store.appliedMigrations().last == SQLiteLocalStore.knownMigrations.last)
        let projects = try await store.projectsSnapshot()
        #expect(projects.count == 5, "No project is lost, and none is made up")
        #expect(projects.archived.map(\.id) == ["archived"])
        // A value that does not decode is left out; the row is kept.
        #expect(projects.contains { $0.id == "broken" && !$0.isArchived && $0.name == "Kept" })
    }

    @Test("The archived value: a boolean, null for not archived, anything else is refused")
    func value() throws {
        #expect(try SyncedRows.isArchived(Data("true".utf8), field: "project.archived"))
        #expect(try !SyncedRows.isArchived(Data("false".utf8), field: "project.archived"))
        #expect(try !SyncedRows.isArchived(Data("null".utf8), field: "project.archived"))
        #expect(throws: LocalStoreError.self) {
            try SyncedRows.isArchived(Data("1".utf8), field: "project.archived")
        }
    }
}
