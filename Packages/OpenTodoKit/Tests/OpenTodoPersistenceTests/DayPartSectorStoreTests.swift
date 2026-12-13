import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence

/// WP-27c (issue #100): `day_part` and `sector` on every store, the Inbox, Today,
/// Upcoming and count queries with them (each store must agree with the model functions),
/// and migration v9 with its back-fill from the registers.
@Suite("LocalStore: day part and time sector")
struct DayPartSectorStoreTests {
    let now = Fixtures.referenceDate
    let calendar = Fixtures.referenceCalendar

    private var today: CalendarDay { CalendarDay(now, in: calendar) }

    private func task(
        _ id: String, due: Due? = nil, deadline: CalendarDay? = nil, start: StartValue? = nil, evening: Bool = false,
        dayPart: DayPart? = nil, sector: String? = nil, project: ProjectID? = nil, position: Double = 0
    ) -> TaskItem {
        TaskItem(
            id: TaskID(id), title: id, due: due, deadline: deadline, start: start, evening: evening, dayPart: dayPart,
            sector: sector.flatMap(TimeSector.init(wireValue:)), projectID: project, createdAt: now,
            position: position)
    }

    /// One task per rule that reads a day part or a sector.
    private var cases: [TaskItem] {
        let d = { (offset: Int) in today.adding(days: offset) }
        return [
            task("plain"),
            task("morning", dayPart: .morning, position: 1),
            task("morning-today", due: .allDay(d(0)), dayPart: .morning, position: 2),
            task("afternoon-at-20", due: .floating(d(0), hour: 20), dayPart: .afternoon, position: 3),
            task("evening-and-morning", due: .allDay(d(0)), evening: true, dayPart: .morning, position: 4),
            task("this-week", sector: "2026-W11", position: 5),
            task("this-month", sector: "2026-03", position: 6),
            task("carried", sector: "2025-Q4", position: 7),
            task("unreadable", sector: "2027-H1", position: 8),
            task("carried-deadline-today", deadline: d(0), sector: "2025-Q4", position: 9),
            task("carried-deadline-passed", deadline: d(-1), sector: "2025-Q4", position: 10),
            task("sector-deadline-later", deadline: d(4), sector: "2026-W11", position: 11),
            task("sector-due-later", due: .allDay(d(2)), sector: "2026-W11", position: 12),
            task("sector-due-today", due: .floating(d(0), hour: 9), sector: "2026-03", position: 13),
            task("project-sector", sector: "2026-W11", project: "p", position: 14),
            task("project-morning", dayPart: .morning, project: "p", position: 15),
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

    @Test("Day part and sector are stored and read back, an unreadable sector as it came", arguments: StoreKind.allCases)
    func roundTrip(kind: StoreKind) async throws {
        let store = try kind.make()
        let planned = task("a", dayPart: .afternoon, sector: "2026-W45")
        try await store.write { tx in try tx.upsertTask(planned) }
        #expect(try await store.task("a") == planned)
        var edited = planned
        edited.dayPart = nil
        edited.sector = TimeSector(wireValue: "2027-H1")
        let unreadable = edited
        try await store.write { tx in try tx.upsertTask(unreadable) }
        #expect(try await store.task("a") == unreadable)
        #expect(try await store.task("a")?.sector?.wireValue == "2027-H1")
        edited.sector = nil
        edited.dayPart = .morning
        let cleared = edited
        try await store.write { tx in try tx.upsertTask(cleared) }
        #expect(try await store.task("a") == cleared)
    }

    @Test("The Inbox: a sector takes a task out, a day part does not", arguments: StoreKind.allCases)
    func inboxParity(kind: StoreKind) async throws {
        let store = try await seeded(kind)
        let inbox = try await store.inboxSnapshot()
        #expect(inbox.map(\.id.rawValue) == ["plain", "morning"])
        #expect(Set(inbox.map(\.id)) == Set(cases.filter(\.isInInbox).map(\.id)))
    }

    @Test("Today follows the model: a sector is never overdue, in Today only by a deadline", arguments: StoreKind.allCases)
    func todayParity(kind: StoreKind) async throws {
        let store = try await seeded(kind)
        let expected = TodayBucketing.buckets(for: cases, now: now, calendar: calendar)
        let buckets = try await store.todaySnapshot(now: now, calendar: calendar)
        #expect(buckets == expected)
        #expect(buckets.overdue.map(\.id.rawValue) == ["carried-deadline-passed"])
        #expect(
            buckets.today.map(\.id.rawValue) == [
                "morning-today", "sector-due-today", "afternoon-at-20", "carried-deadline-today",
            ])
        #expect(buckets.evening.map(\.id.rawValue) == ["evening-and-morning"])
        // Grouped by part of the day, from what the store returned; within a part the
        // timed task first ("Within a part, tasks with a due time SHALL come by time, then
        // those without", openspec day-parts, "Part of the day in the due order").
        let grouped = buckets.groupedByDayPart(calendar: calendar)
        #expect(grouped.anyTime.map(\.id.rawValue) == ["carried-deadline-today"])
        #expect(grouped.morning.map(\.id.rawValue) == ["sector-due-today", "morning-today"])
        #expect(grouped.afternoon.map(\.id.rawValue) == ["afternoon-at-20"])
        #expect(grouped.evening.map(\.id.rawValue) == ["evening-and-morning"])
    }

    @Test("Upcoming and the counts follow the model", arguments: StoreKind.allCases)
    func upcomingAndCounts(kind: StoreKind) async throws {
        let store = try await seeded(kind)
        let upcoming = try await store.upcomingSnapshot(now: now, calendar: calendar)
        #expect(upcoming == UpcomingGrouping.days(for: cases, now: now, calendar: calendar))
        #expect(
            upcoming.map { "\($0.day): \($0.tasks.map(\.id.rawValue).joined(separator: " "))" } == [
                "\(today.adding(days: 2)): sector-due-later", "\(today.adding(days: 4)): sector-deadline-later",
            ])
        let counts = try await store.openTaskCountsSnapshot(now: now, calendar: calendar)
        #expect(counts == OpenTaskCounts.counting(cases, now: now, calendar: calendar))
        #expect(counts.inbox == 2)
        #expect(counts.count(for: "p") == 2, "A sector does not change a project's count")
    }

    @Test("A version 8 database is migrated to v9; rows are kept and the fields come from the registers")
    func migrationV9() async throws {
        let url = try TemporaryDatabase.makeURL()
        let queue = try DatabaseQueue(path: url.path)
        try SQLiteSchema.migrator(deviceID: { "opentodo-apple:v8-device" }).migrate(queue, upTo: "v8")
        try await queue.write { db in
            for id in ["planned", "unknown", "cleared", "broken", "plain"] {
                try db.execute(
                    sql: """
                        INSERT INTO tasks (id, title, priority, project_id, created_at, position, deadline, evening)
                        VALUES (?, 'Kept title', 2, NULL, 0, 3, '2026-03-20', 1)
                        """,
                    arguments: [id])
            }
            let registers: [(String, String, String)] = [
                ("planned", "day_part", #""morning""#), ("planned", "sector", #""2026-W11""#),
                ("unknown", "day_part", #""night""#), ("unknown", "sector", #""2027-H1""#),
                ("cleared", "day_part", "null"), ("cleared", "sector", #""""#),
                ("broken", "day_part", "3"), ("broken", "sector", "true"),
                ("no-row", "sector", #""2026-03""#),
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
        #expect(planned.dayPart == .morning && planned.sector?.wireValue == "2026-W11")
        // Decoded as the sync engine decodes them: an unknown part is none, an unknown
        // sector string is kept.
        let unknown = try #require(try await store.task("unknown"))
        #expect(unknown.dayPart == nil && unknown.sector?.wireValue == "2027-H1")
        let cleared = try #require(try await store.task("cleared"))
        #expect(cleared.dayPart == nil && cleared.sector == nil)
        // Values that do not decode are left out.
        let broken = try #require(try await store.task("broken"))
        #expect(broken.dayPart == nil && broken.sector == nil)
        let plain = try #require(try await store.task("plain"))
        #expect(plain.dayPart == nil && plain.sector == nil)
        // Every other column is kept.
        for row in [planned, unknown, cleared, broken, plain] {
            #expect(row.title == "Kept title" && row.priority == 2 && row.position == 3)
            #expect(row.deadline == CalendarDay(year: 2026, month: 3, day: 20) && row.evening)
        }
        // A register without a row creates none; the registers themselves are untouched.
        #expect(try await store.task("no-row") == nil)
        #expect(try await store.write { try $0.fieldRegisters(kind: .task, field: "sector") }.count == 5)
        #expect(try await store.syncCheckpoint().deviceID == "opentodo-apple:v8-device")
        // The Inbox sees the back-filled sectors at once.
        #expect(try await store.inboxSnapshot().map(\.id.rawValue).sorted() == ["broken", "cleared", "plain"])
    }

    @Test("The fixture sample: the sectored tasks are in no list, the day-part tasks where their dates put them",
          arguments: StoreKind.allCases)
    func fixtures(kind: StoreKind) async throws {
        typealias T = Fixtures.SampleTask
        for language in FixtureLanguage.allCases {
            let store = try kind.make()
            let data = Fixtures.sample(language)
            try await seed(store, data)
            let inbox = try await store.inboxSnapshot().map(\.id)
            let today = try await store.todaySnapshot(now: now, calendar: calendar)
            let upcoming = try await store.upcomingSnapshot(now: now, calendar: calendar)
            let listed = Set(inbox + today.all.map(\.id) + upcoming.flatMap(\.tasks).map(\.id))
            for key in [T.clearGarage, .chooseWallpaper] {
                #expect(!listed.contains(key.id(language)), "\(key) is planned without a date")
            }
            #expect(!inbox.contains(T.taxReturn.id(language)))
            let upcomingIDs = upcoming.flatMap(\.tasks).map(\.id)
            for key in [T.morningRun, .collectParcel, .taxReturn] {
                #expect(upcomingIDs.contains(key.id(language)), "\(key)")
            }
            #expect(try await store.task(T.morningRun.id(language))?.dayPart == .morning)
            #expect(try await store.task(T.clearGarage.id(language))?.sector?.wireValue == "2026-W11")
        }
    }
}
