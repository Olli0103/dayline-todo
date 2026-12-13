import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence

/// WP-27b (issue #85): the planning fields on every store, the Today, Upcoming, Inbox and
/// count queries with them (each store must agree with the model functions), and
/// migration v6 with its back-fill from the registers.
@Suite("LocalStore: planning fields")
struct PlanningStoreTests {
    let now = Fixtures.referenceDate
    let calendar = Fixtures.referenceCalendar

    private var today: CalendarDay { CalendarDay(now, in: calendar) }

    private func task(
        _ id: String, due: Due? = nil, deadline: CalendarDay? = nil, start: StartValue? = nil, evening: Bool = false,
        project: ProjectID? = nil, completed: Bool = false, position: Double = 0
    ) -> TaskItem {
        TaskItem(
            id: TaskID(id), title: id, due: due, deadline: deadline, start: start, evening: evening,
            completedAt: completed ? now : nil, projectID: project, createdAt: now, position: position)
    }

    /// One task per rule of server-contract.md §6 that involves the planning fields.
    private var cases: [TaskItem] {
        let d = { (offset: Int) in today.adding(days: offset) }
        return [
            task("plain"),
            task("deadline-today", deadline: d(0), position: 1),
            task("deadline-today-due-later", due: .allDay(d(3)), deadline: d(0), position: 2),
            task("deadline-passed", deadline: d(-2), position: 3),
            task("deadline-passed-due-today", due: .floating(d(0), hour: 9), deadline: d(-1), position: 4),
            task("deadline-passed-due-later", due: .allDay(d(2)), deadline: d(-1), project: "p", position: 5),
            task("deadline-later", deadline: d(4), position: 6),
            task("deadline-later-project", deadline: d(4), project: "p", position: 7),
            task("started", start: .date(d(-1)), project: "p", position: 8),
            task("started-today", start: .date(d(0)), position: 9),
            task("started-due-later", due: .allDay(d(5)), start: .date(d(-1)), position: 10),
            task("deferred", start: .date(d(3)), position: 11),
            task("deferred-project", start: .date(d(3)), project: "p", position: 12),
            task("deferred-due-later", due: .allDay(d(6)), start: .date(d(3)), position: 13),
            task("deferred-due-today", due: .allDay(d(0)), start: .date(d(3)), position: 14),
            task("deferred-deadline-passed", deadline: d(-3), start: .date(d(3)), position: 15),
            task("someday", start: .someday, position: 16),
            task("someday-due-later", due: .allDay(d(2)), start: .someday, position: 17),
            task("someday-deadline-today", deadline: d(0), start: .someday, project: "p", position: 18),
            task("someday-due-passed", due: .allDay(d(-4)), start: .someday, position: 19),
            task("evening-due-today", due: .floating(d(0), hour: 7), evening: true, position: 20),
            task("evening-deadline-today", deadline: d(0), evening: true, position: 21),
            task("evening-started", start: .date(d(-1)), evening: true, position: 22),
            task("evening-overdue", due: .allDay(d(-1)), evening: true, position: 23),
            task("evening-undated", evening: true, position: 24),
            task("done-deadline", deadline: d(0), completed: true, position: 25),
        ]
    }

    private func seeded(_ kind: StoreKind) async throws -> any LocalStore {
        let store = try kind.make()
        let tasks = cases
        try await store.write { tx in
            try tx.upsertProject(Project(id: "p", name: "Home", position: 1))
            for task in tasks { try tx.upsertTask(task) }
        }
        return store
    }

    @Test("Deadline, start and evening are stored and read back", arguments: StoreKind.allCases)
    func roundTrip(kind: StoreKind) async throws {
        let store = try kind.make()
        let planned = task("a", deadline: today, start: .someday, evening: true)
        try await store.write { tx in try tx.upsertTask(planned) }
        #expect(try await store.task("a") == planned)
        var dated = planned
        dated.start = .date(today.adding(days: 2))
        dated.deadline = nil
        dated.evening = false
        let edited = dated
        try await store.write { tx in try tx.upsertTask(edited) }
        #expect(try await store.task("a") == edited)
    }

    @Test(
        "Today follows the model: deadlines, started, deferred, parked and This Evening", arguments: StoreKind.allCases)
    func todayParity(kind: StoreKind) async throws {
        let store = try await seeded(kind)
        let expected = TodayBucketing.buckets(for: cases, now: now, calendar: calendar)
        #expect(try await store.todaySnapshot(now: now, calendar: calendar) == expected)
        #expect(
            expected.overdue.map(\.id.rawValue) == [
                "someday-due-passed", "deferred-deadline-passed", "deadline-passed", "deadline-passed-due-later",
                "evening-overdue",
            ])
        #expect(
            expected.today.map(\.id.rawValue) == [
                // Dated tasks first (by their due date), then the ones without a due date.
                "deferred-due-today", "deadline-passed-due-today", "deadline-today-due-later", "deadline-today",
                "started", "started-today", "someday-deadline-today",
            ])
        #expect(
            expected.evening.map(\.id.rawValue) == [
                "evening-due-today", "evening-deadline-today", "evening-started",
            ])
    }

    @Test("Upcoming follows the model: deadline days, start days, parked left out", arguments: StoreKind.allCases)
    func upcomingParity(kind: StoreKind) async throws {
        let store = try await seeded(kind)
        let expected = UpcomingGrouping.days(for: cases, now: now, calendar: calendar)
        #expect(try await store.upcomingSnapshot(now: now, calendar: calendar) == expected)
        let outline = expected.map {
            "+\(today.days(until: $0.day)): " + $0.tasks.map(\.id.rawValue).joined(separator: " ")
        }
        #expect(
            outline == [
                "+2: deadline-passed-due-later",
                // A deferred task without project or due date is listed on its start day,
                // even while its passed deadline also puts it in Today's Overdue.
                "+3: deadline-today-due-later deferred deferred-deadline-passed",
                "+4: deadline-later deadline-later-project",
                "+5: started-due-later",
            ])
    }

    @Test(
        "The Inbox: a start date or Someday takes a task out, a deadline alone does not", arguments: StoreKind.allCases)
    func inboxParity(kind: StoreKind) async throws {
        let store = try await seeded(kind)
        let inbox = try await store.inboxSnapshot()
        #expect(
            inbox.map(\.id.rawValue) == [
                "plain", "deadline-today", "deadline-passed", "deadline-later", "evening-deadline-today",
                "evening-undated",
            ])
        #expect(inbox.allSatisfy { $0.isInInbox })
        #expect(Set(inbox.map(\.id)) == Set(cases.filter { !$0.isCompleted && $0.isInInbox }.map(\.id)))
    }

    @Test("Counts follow the model", arguments: StoreKind.allCases)
    func countsParity(kind: StoreKind) async throws {
        let store = try await seeded(kind)
        let counts = try await store.openTaskCountsSnapshot(now: now, calendar: calendar)
        #expect(counts == OpenTaskCounts.counting(cases, now: now, calendar: calendar))
        let buckets = TodayBucketing.buckets(for: cases, now: now, calendar: calendar)
        #expect(counts.today == buckets.count)
        #expect(counts.overdue == buckets.overdue.count)
        #expect(counts.inbox == 6)
        // Project p lists five open tasks, deferred and Someday ones among them, and
        // counts all five (issue #152).
        #expect(try await store.projectSnapshot("p").count == 5)
        #expect(counts.count(for: "p") == 5)
    }

    @Test("A version 5 database is migrated to v6; rows are kept and the planning fields come from the registers")
    func migrationV6() async throws {
        let url = try TemporaryDatabase.makeURL()
        let queue = try DatabaseQueue(path: url.path)
        try SQLiteSchema.migrator(deviceID: { "opentodo-apple:v5-device" }).migrate(queue, upTo: "v5")
        try await queue.write { db in
            for id in ["planned", "parked", "dated", "broken", "plain"] {
                try db.execute(
                    sql: """
                        INSERT INTO tasks (id, title, priority, due_date, project_id, created_at, position, recurrence)
                        VALUES (?, 'Kept title', 2, '2026-03-12', 'p', 0, 3, 'every day')
                        """,
                    arguments: [id])
            }
            try db.execute(sql: "INSERT INTO projects (id, name, position) VALUES ('p', 'Home', 1)")
            let registers: [(String, String, String)] = [
                ("planned", "deadline", #""2026-03-20""#), ("planned", "evening", "true"),
                ("planned", "start", "null"),
                ("parked", "start", #""someday""#), ("parked", "evening", "false"),
                ("dated", "start", #""2026-03-15""#), ("dated", "deadline", "null"),
                ("broken", "deadline", #""2026-02-30""#), ("broken", "start", #""later""#),
                ("broken", "evening", #""yes""#),
                ("no-row", "deadline", #""2026-03-20""#),
                ("plain", "title", #""Kept title""#),
            ]
            for (id, field, value) in registers {
                try db.execute(
                    sql: """
                        INSERT INTO field_registers (entity, entity_id, field, value, ts, device)
                        VALUES ('task', ?, ?, ?, 1, 'd')
                        """,
                    arguments: [id, field, Data(value.utf8)])
            }
        }
        try queue.close()

        let store = try SQLiteLocalStore(fileURL: url)

        #expect(try await store.appliedMigrations() == SQLiteLocalStore.knownMigrations)
        let planned = try #require(try await store.task("planned"))
        #expect(planned.deadline == CalendarDay(year: 2026, month: 3, day: 20))
        #expect(planned.start == nil && planned.evening)
        let parked = try #require(try await store.task("parked"))
        #expect(parked.start == .someday && !parked.evening && parked.deadline == nil)
        let dated = try #require(try await store.task("dated"))
        #expect(dated.start == .date(CalendarDay(year: 2026, month: 3, day: 15)) && dated.deadline == nil)
        // Values that do not decode are left out: the defaults stay.
        let broken = try #require(try await store.task("broken"))
        #expect(broken.deadline == nil && broken.start == nil && !broken.evening)
        let plain = try #require(try await store.task("plain"))
        #expect(plain.deadline == nil && plain.start == nil && !plain.evening)
        // Every other column is kept.
        for row in [planned, parked, dated, broken, plain] {
            #expect(row.title == "Kept title" && row.priority == 2 && row.projectID == "p" && row.position == 3)
            #expect(row.due == .allDay(year: 2026, month: 3, day: 12))
            #expect(row.serverFacts.recurrence == "every day")
        }
        // A register without a row creates none; the registers themselves are untouched.
        #expect(try await store.task("no-row") == nil)
        #expect(try await store.write { try $0.fieldRegisters(kind: .task, field: "deadline") }.count == 4)
        #expect(try await store.syncCheckpoint().deviceID == "opentodo-apple:v5-device")
        // The queries see the back-filled values at once.
        #expect(try await store.inboxSnapshot().isEmpty)
        let projectTasks = try await store.projectSnapshot("p")
        #expect(projectTasks.count == 5)
    }
}
