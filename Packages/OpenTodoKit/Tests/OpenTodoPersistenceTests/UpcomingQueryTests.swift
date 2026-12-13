import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence

/// `"YYYY-MM-DD: id id …"` per day.
private func outline(_ days: [UpcomingDay]) -> [String] {
    days.map { "\($0.day): " + $0.tasks.map(\.id.rawValue).joined(separator: " ") }
}

private func zonedCalendar(_ zone: String) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: zone)!
    return calendar
}

/// Upcoming, open-task counts and project colours (WP-26), for every store.
@Suite("LocalStore: Upcoming, counts and project colours")
struct UpcomingQueryTests {
    let now = Fixtures.referenceDate
    let calendar = Fixtures.referenceCalendar

    @Test("Upcoming and the counts follow the model's rules on the fixtures", arguments: StoreKind.allCases)
    func fixtures(kind: StoreKind) async throws {
        let store = try kind.make()
        let data = Fixtures.sample(.english)
        try await seed(store, data)

        let upcoming = try await store.upcomingSnapshot(now: now, calendar: calendar)
        #expect(upcoming == UpcomingGrouping.days(for: data.tasks, now: now, calendar: calendar))
        #expect(
            outline(upcoming) == [
                "2026-03-12: \(T.prepareSlides.en)",
                "2026-03-13: \(T.bookTable.en) \(T.cancelMembership.en)",
                "2026-03-14: \(T.teamOffsite.en) \(T.dentist.en)",
                "2026-03-15: \(T.printPhotos.en)",
                "2026-03-17: \(T.newYorkReview.en) \(T.sortReceipts.en)",
                "2026-03-18: \(T.morningRun.en) \(T.libraryBooks.en)",
                "2026-03-21: \(T.quarterPlan.en) \(T.collectParcel.en)",
                "2026-03-25: \(T.carInsurance.en) \(T.taxReturn.en)",
            ])
        #expect(upcoming.allSatisfy { $0.tasks.allSatisfy { $0.syncState == .synced } })

        let counts = try await store.openTaskCountsSnapshot(now: now, calendar: calendar)
        #expect(counts == OpenTaskCounts.counting(data.tasks, now: now, calendar: calendar))
        // WP-27b: print photos (deadline only) is in the Inbox; Today gains a passed
        // deadline, a deadline today, a started task and two This Evening tasks.
        #expect(counts.inbox == 3)
        #expect(counts.today == 12)
        #expect(counts.overdue == 4)
        // Home lists 6 open tasks and counts all 6, the deferred shed included (issue
        // #152). Work's started summer party counts.
        #expect(counts.count(for: Fixtures.SampleProject.home.id(.english)) == 6)
        #expect(counts.count(for: Fixtures.SampleProject.work.id(.english)) == 10)
        #expect(counts.count(for: Fixtures.SampleProject.garden.id(.english)) == 0)
        // The counts match the lists.
        let inbox = try await store.inboxSnapshot()
        let today = try await store.todaySnapshot(now: now, calendar: calendar)
        let home = try await store.projectSnapshot(Fixtures.SampleProject.home.id(.english))
        #expect(counts.inbox == inbox.count)
        #expect(counts.today == today.count)
        #expect(home.count == 6)
        #expect(counts.count(for: Fixtures.SampleProject.home.id(.english)) == home.count)
        // Every project's count is the number of tasks its list holds (issue #152).
        for project in data.projects {
            let listed = try await store.projectSnapshot(project.id)
            #expect(counts.count(for: project.id) == listed.count, "\(project.id)")
        }
    }

    @Test("Completed, deleted and undated tasks are neither listed nor counted", arguments: StoreKind.allCases)
    func completedAndDeleted(kind: StoreKind) async throws {
        let store = try kind.make()
        let tomorrow = CalendarDay(now, in: calendar).adding(days: 1)
        let tasks = [
            TaskItem(id: "open", title: "Open", due: .allDay(tomorrow), projectID: "p", createdAt: now),
            TaskItem(
                id: "done", title: "Done", due: .allDay(tomorrow), completedAt: now, projectID: "p", createdAt: now),
            TaskItem(id: "gone", title: "Gone", due: .allDay(tomorrow), deletedAt: now, projectID: "p", createdAt: now),
            TaskItem(id: "undated", title: "Undated", projectID: "p", createdAt: now),
            TaskItem(id: "inbox-done", title: "Inbox done", completedAt: now, createdAt: now),
            TaskItem(id: "inbox-gone", title: "Inbox gone", deletedAt: now, createdAt: now),
            TaskItem(
                id: "today-done", title: "Today done", due: .allDay(tomorrow.adding(days: -1)), completedAt: now,
                createdAt: now),
        ]
        try await store.write { tx in for task in tasks { try tx.upsertTask(task) } }

        #expect(outline(try await store.upcomingSnapshot(now: now, calendar: calendar)) == ["2026-03-12: open"])
        let counts = try await store.openTaskCountsSnapshot(now: now, calendar: calendar)
        #expect(counts == OpenTaskCounts(projects: ["p": 2], completedProjects: ["p": 1]))
        #expect(counts.progress(for: "p") == 1.0 / 3)
        #expect(counts.progress(for: "empty") == 0)
    }

    @Test("A zoned due stored for yesterday can be Upcoming in a zone far east", arguments: StoreKind.allCases)
    func candidateWindow(kind: StoreKind) async throws {
        let store = try kind.make()
        // 12:00 UTC on 11 March is 02:00 on 12 March in Kiritimati (UTC+14).
        let kiritimati = zonedCalendar("Pacific/Kiritimati")
        let now = Date(timeIntervalSince1970: 1_773_230_400)
        #expect(CalendarDay(now, in: kiritimati) == CalendarDay(year: 2026, month: 3, day: 12))
        let pagoPago = TimeZone(identifier: "Pacific/Pago_Pago")!
        let tasks = [
            // 11 March 23:00 in Pago Pago (UTC−11) = 12 March 10:00 UTC = 13 March 00:00 in Kiritimati.
            TaskItem(
                id: "west", title: "West",
                due: .zoned(
                    CalendarDay(year: 2026, month: 3, day: 11), hour: 23,
                    timeZone: pagoPago), createdAt: now),
            // 10 March 23:00 in Pago Pago = 12 March 00:00 in Kiritimati: today, not Upcoming.
            TaskItem(
                id: "west-today", title: "West today",
                due: .zoned(CalendarDay(year: 2026, month: 3, day: 10), hour: 23, timeZone: pagoPago),
                createdAt: now),
        ]
        try await store.write { tx in for task in tasks { try tx.upsertTask(task) } }
        let upcoming = try await store.upcomingSnapshot(now: now, calendar: kiritimati)
        #expect(outline(upcoming) == ["2026-03-13: west"])
        #expect(upcoming == UpcomingGrouping.days(for: tasks, now: now, calendar: kiritimati))
        let counts = try await store.openTaskCountsSnapshot(now: now, calendar: kiritimati)
        #expect(counts.today == 1)
        #expect(counts.overdue == 0)
    }

    @Test("A deleted project hides its tasks from Upcoming and the counts", arguments: StoreKind.allCases)
    func deletedProject(kind: StoreKind) async throws {
        let store = try kind.make()
        try await seed(store, Fixtures.sample(.english))
        let work = Fixtures.SampleProject.work.id(.english)
        try await store.applyServerChanges(
            ServerChanges(
                projectTombstones: [ProjectTombstone(projectID: work, deletedAt: now)], cursor: 1))

        let upcoming = try await store.upcomingSnapshot(now: now, calendar: calendar)
        #expect(!upcoming.contains { $0.tasks.contains { $0.projectID == work } })
        #expect(outline(upcoming).first == "2026-03-13: \(T.bookTable.en) \(T.cancelMembership.en)")
        let counts = try await store.openTaskCountsSnapshot(now: now, calendar: calendar)
        #expect(counts.count(for: work) == 0)
        #expect(counts.projects[work] == nil)
        // Expense report (overdue), stand-up notes, the Tokyo call, the contract (deadline
        // today) and the summer party (started) are in Work.
        #expect(counts.today == 7)
        #expect(counts.overdue == 3)
    }

    @Test("Observed Upcoming and counts yield the current value and every change", arguments: StoreKind.allCases)
    func observation(kind: StoreKind) async throws {
        let store = try kind.make()
        try await seed(store, Fixtures.sample(.english))
        let fixedNow = now
        let upcoming = store.observeUpcoming(calendar: calendar, now: { fixedNow })
        let counts = store.observeOpenTaskCounts(calendar: calendar, now: { fixedNow })
        let work = Fixtures.SampleProject.work.id(.english)

        #expect(await value(from: upcoming)?.count == 8)
        #expect(await value(from: counts)?.count(for: work) == 10)

        var offsite = try #require(await store.task(T.teamOffsite.en))
        offsite.completedAt = now
        let op = LocalOp(entity: .task(offsite.id), field: "completed_at", value: json("1"))
        try await store.applyLocalChange(LocalChange(commandID: "c1", tasks: [offsite], ops: [op], now: now))

        let changed = await value(from: upcoming) { days in
            !days.contains { $0.tasks.contains { $0.id == T.teamOffsite.en } }
        }
        #expect(changed.map(outline)?.contains("2026-03-14: \(T.dentist.en)") == true)
        let recounted = await value(from: counts) { $0.count(for: work) == 9 }
        #expect(recounted?.today == 12)

        // A new task due tomorrow shows up with its sync state.
        let tomorrow = CalendarDay(now, in: calendar).adding(days: 1)
        let newTask = TaskItem(id: "new", title: "New", due: .allDay(tomorrow), createdAt: now)
        let create = LocalOp(entity: .task("new"), field: "title", value: json("\"New\""))
        try await store.applyLocalChange(LocalChange(commandID: "c2", tasks: [newTask], ops: [create], now: now))
        let grown = await value(from: upcoming) { $0.first?.tasks.contains { $0.id == "new" } == true }
        #expect(grown?.first?.tasks.first { $0.id == "new" }?.syncState == .notSynced)
    }

    @Test("Project colours are stored as sent, changed and cleared", arguments: StoreKind.allCases)
    func projectColour(kind: StoreKind) async throws {
        let store = try kind.make()
        try await seed(store, Fixtures.sample(.english))
        let projects = try await store.projectsSnapshot()
        #expect(projects.first { $0.id == Fixtures.SampleProject.work.id(.english) }?.color == "#1c7ed6")
        #expect(projects.first { $0.id == Fixtures.SampleProject.longName.id(.english) }?.color == nil)

        // Any string is kept unchanged, also one the UI cannot parse.
        for color in ["red", "", "#ABCDEF", nil] as [String?] {
            let project = Project(id: "p", name: "P", position: 9, color: color)
            try await store.write { try $0.upsertProject(project) }
            #expect(try await store.projectsSnapshot().first { $0.id == "p" } == project)
            #expect(try await store.write { try $0.project("p") } == project)
        }
    }
}

/// The SQLite side of WP-26: migration v2 and the Upcoming query's index.
@Suite("SQLiteLocalStore: migration v2")
struct SQLiteMigrationV2Tests {
    @Test("A database created by v1 migrates to v2 and keeps its data; colours start empty")
    func migrationFromV1() async throws {
        let url = try TemporaryDatabase.makeURL()
        do {
            let queue = try DatabaseQueue(path: url.path)
            try SQLiteSchema.migrator(deviceID: { "opentodo-apple:v1-device" }).migrate(queue, upTo: "v1")
            try await queue.write { db in
                try db.execute(sql: "INSERT INTO projects (id, name, position) VALUES ('p', 'Home', 1)")
            }
            #expect(
                try await queue.read { db in try db.columns(in: "projects").map(\.name) }.contains("color") == false)
            try queue.close()
        }

        let store = try SQLiteLocalStore(fileURL: url)
        #expect(try await store.appliedMigrations() == SQLiteLocalStore.knownMigrations)
        #expect(try await store.projectsSnapshot() == [Project(id: "p", name: "Home", position: 1)])
        #expect(try await store.syncCheckpoint().deviceID == "opentodo-apple:v1-device")

        let coloured = Project(id: "p", name: "Home", position: 1, color: "#e8590c")
        try await store.write { try $0.upsertProject(coloured) }
        let reopened = try SQLiteLocalStore(fileURL: url)
        #expect(try await reopened.projectsSnapshot() == [coloured])
        #expect(try await reopened.appliedMigrations() == SQLiteLocalStore.knownMigrations)
    }

    @Test("The Upcoming query uses the due-date index")
    func upcomingQueryPlan() async throws {
        let url = try TemporaryDatabase.makeURL()
        _ = try SQLiteLocalStore(fileURL: url)
        let queue = try DatabaseQueue(path: url.path)
        let plan = try await queue.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    EXPLAIN QUERY PLAN SELECT * FROM tasks t WHERE t.completed_at IS NULL AND t.deleted_at IS NULL
                        AND t.due_date IS NOT NULL AND t.due_date >= '2026-03-09'
                    """
            ).map { $0["detail"] as String }.joined(separator: " | ")
        }
        #expect(plan.contains("tasks_open_by_due"), "\(plan)")
    }
}
