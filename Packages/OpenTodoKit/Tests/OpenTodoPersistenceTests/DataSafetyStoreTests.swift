import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence

/// The store additions of issue #77: the server facts of a task on every store, the
/// registers of one field across entities, and migration v5 with its back-fill.
@Suite("LocalStore: data safety support")
struct DataSafetyStoreTests {
    let now = Fixtures.referenceDate

    private var facts: TaskServerFacts {
        TaskServerFacts(
            recurrence: "every day", seriesID: "series-1", occurrenceDate: CalendarDay(year: 2026, month: 3, day: 9),
            isSkipped: true, hasNoteDocument: true)
    }

    @Test("Server facts are stored and read back with the task", arguments: StoreKind.allCases)
    func factsRoundTrip(kind: StoreKind) async throws {
        let store = try kind.make()
        let task = TaskItem(id: "a", title: "Run", createdAt: now, serverFacts: facts)
        try await store.write { tx in try tx.upsertTask(task) }
        #expect(try await store.task("a")?.serverFacts == facts)
        var cleared = task
        cleared.serverFacts = .none
        let plain = cleared
        try await store.write { tx in try tx.upsertTask(plain) }
        #expect(try await store.task("a")?.serverFacts == TaskServerFacts.none)
    }

    @Test("Registers of one field across entities of a kind, sorted by entity", arguments: StoreKind.allCases)
    func registersOfField(kind: StoreKind) async throws {
        let store = try kind.make()
        let reminder = EntityKind(rawValue: "reminder")
        try await store.write { tx in
            for (entity, field) in [
                (EntityRef(kind: reminder, id: "r2"), "task_id"), (EntityRef(kind: reminder, id: "r1"), "task_id"),
                (EntityRef(kind: reminder, id: "r1"), "fire_at"), (EntityRef.task("r3"), "task_id"),
            ] {
                try tx.writeFieldRegister(FieldRegister(entity: entity, field: field, value: json("1"), ts: 1, device: "d"))
            }
        }
        let found = try await store.write { tx in try tx.fieldRegisters(kind: reminder, field: "task_id") }
        #expect(found.map(\.entity.id) == ["r1", "r2"])
        #expect(found.allSatisfy { $0.field == "task_id" && $0.entity.kind == reminder })
    }

    @Test("Facts read unexpected values on the safe side")
    func factsFromValues() {
        #expect(TaskServerFacts(values: [:]) == .none)
        #expect(
            TaskServerFacts(values: [
                .recurrence: json("null"), .seriesID: json("null"), .notesDoc: json(#""""#), .skipped: json("false"),
            ]) == .none)
        let odd = TaskServerFacts(values: [
            .recurrence: json("42"), .seriesID: json("{}"), .notesDoc: json("[]"), .skipped: json(#""yes""#),
            .occurrenceDate: json(#""not a date""#),
        ])
        #expect(odd.recurrence != nil)
        #expect(odd.seriesID != nil)
        #expect(odd.hasNoteDocument)
        #expect(odd.isSkipped)
        #expect(odd.occurrenceDate == nil)
    }

    @Test("A version 4 database is migrated to v5; sections and labels are kept, tasks get their facts")
    func migrationV5() async throws {
        let url = try TemporaryDatabase.makeURL()
        let queue = try DatabaseQueue(path: url.path)
        try SQLiteSchema.migrator(deviceID: { "opentodo-apple:v4-device" }).migrate(queue, upTo: "v4")
        try await queue.write { db in
            for id in ["series", "record", "plain"] {
                try db.execute(
                    sql: """
                        INSERT INTO tasks (id, title, priority, label_ids, project_id, section_id, created_at, position)
                        VALUES (?, 'T', 4, '["l"]', 'p', 's', 0, 0)
                        """,
                    arguments: [id])
            }
            try db.execute(sql: "INSERT INTO projects (id, name, position) VALUES ('p', 'Home', 1)")
            try db.execute(
                sql: "INSERT INTO sections (id, name, project_id, position) VALUES ('s', 'Kitchen', 'p', 1)")
            try db.execute(
                sql: "INSERT INTO labels (id, name, color, position) VALUES ('l', 'Errands', '#f59e0b', 1)")
            let registers: [(String, String, String, String)] = [
                ("task", "series", "recurrence", #""every monday""#),
                ("task", "series", "notes_doc", #""ydoc:v1:AQID""#),
                ("task", "record", "series_id", #""series""#),
                ("task", "record", "occurrence_date", #""2026-03-09""#),
                ("task", "record", "skipped", "true"), ("task", "plain", "notes_doc", #""""#),
                ("task", "plain", "title", #""T""#), ("section", "s", "name", #""Kitchen""#),
                ("label", "l", "name", #""Errands""#),
            ]
            for (kind, id, field, value) in registers {
                try db.execute(
                    sql: """
                        INSERT INTO field_registers (entity, entity_id, field, value, ts, device)
                        VALUES (?, ?, ?, ?, 1, 'd')
                        """,
                    arguments: [kind, id, field, Data(value.utf8)])
            }
        }
        try queue.close()

        let store = try SQLiteLocalStore(fileURL: url)

        #expect(try await store.appliedMigrations() == SQLiteLocalStore.knownMigrations)
        #expect(try await store.sectionsSnapshot("p") == [ProjectSection(id: "s", name: "Kitchen", projectID: "p", position: 1)])
        #expect(try await store.labelsSnapshot() == [TaskLabel(id: "l", name: "Errands", color: "#f59e0b", position: 1)])
        let plain = try #require(try await store.task("plain"))
        #expect(plain.sectionID == "s" && plain.labelIDs == ["l"] && plain.projectID == "p")
        // Only task rows are touched: section and label registers stay as they were.
        #expect(try await store.write { try $0.fieldRegisters(kind: .section, field: "name") }.map(\.entity.id) == ["s"])
        #expect(
            try await store.task("series")?.serverFacts
                == TaskServerFacts(recurrence: "every monday", hasNoteDocument: true))
        #expect(
            try await store.task("record")?.serverFacts
                == TaskServerFacts(
                    seriesID: "series", occurrenceDate: CalendarDay(year: 2026, month: 3, day: 9), isSkipped: true))
        #expect(try await store.task("plain")?.serverFacts == TaskServerFacts.none)
        #expect(try await store.syncCheckpoint().deviceID == "opentodo-apple:v4-device")
    }

    @Test("v3 to v5 in one launch: the back-fill fills tasks only and leaves the WP-27 catch-up to the sync engine")
    func migrationV3ThroughV5() async throws {
        let url = try TemporaryDatabase.makeURL()
        let queue = try DatabaseQueue(path: url.path)
        try SQLiteSchema.migrator(deviceID: { "opentodo-apple:v3-device" }).migrate(queue, upTo: "v3")
        try await queue.write { db in
            try db.execute(
                sql: "INSERT INTO tasks (id, title, priority, created_at, position) VALUES ('series', 'T', 4, 0, 0)")
            for (kind, id, field, value) in [
                ("task", "series", "recurrence", #""every day""#), ("section", "s", "name", #""Kitchen""#),
                ("section", "s", "project_id", #""p""#), ("label", "l", "name", #""Errands""#),
            ] {
                try db.execute(
                    sql: """
                        INSERT INTO field_registers (entity, entity_id, field, value, ts, device)
                        VALUES (?, ?, ?, ?, 1, 'd')
                        """,
                    arguments: [kind, id, field, Data(value.utf8)])
            }
        }
        try queue.close()

        let store = try SQLiteLocalStore(fileURL: url)

        #expect(try await store.appliedMigrations() == SQLiteLocalStore.knownMigrations)
        #expect(try await store.task("series")?.serverFacts == TaskServerFacts(recurrence: "every day"))
        // Sections and labels stay register-only until the engine's one-time catch-up runs.
        #expect(try await store.sectionsSnapshot("p") == [])
        #expect(try await store.labelsSnapshot() == [])
        #expect(try await store.write { try $0.syncMetadata("materialized_kinds") } == nil)
        #expect(try await store.write { try $0.fieldRegisters(kind: .section, field: "name") }.count == 1)
    }
}
