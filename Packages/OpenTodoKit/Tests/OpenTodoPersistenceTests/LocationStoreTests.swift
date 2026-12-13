import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence

private typealias P = Fixtures.SamplePlace
private typealias R = Fixtures.SampleReminder

/// WP-45 (issue #92): task locations, saved locations and reminders in every
/// ``LocalStore``, and migration v7 with its back-fill from the registers.
@Suite("LocalStore: locations, saved locations and reminders")
struct LocationStoreTests {
    let now = Fixtures.referenceDate

    @Test("Every kind of location value is stored and read back unchanged", arguments: StoreKind.allCases)
    func locationRoundTrip(kind: StoreKind) async throws {
        let store = try kind.make()
        let values: [TaskLocation?] = [
            nil,
            TaskLocation(name: "Garage"),
            TaskLocation(
                name: "Post office", address: "1 Example Street",
                coordinate: Coordinate(latitude: 0.0101, longitude: -0.0202), placeID: "p1"),
            .encrypted("enc:v1:c2VjcmV0"),
            .unreadable(.object(["name": .string("A"), "floor": .number(2)])),
            .unreadable(.number(7)),
        ]
        for (index, location) in values.enumerated() {
            let task = TaskItem(id: TaskID("t\(index)"), title: "Task", location: location, createdAt: now)
            try await store.write { try $0.upsertTask(task) }
            #expect(try await store.task(task.id) == task, "\(String(describing: location))")
        }
    }

    @Test("Saved locations: list order, deleted ones hidden, encrypted ones listed", arguments: StoreKind.allCases)
    func places(kind: StoreKind) async throws {
        let store = try kind.make()
        let data = Fixtures.sample(.english)
        try await seed(store, data)
        let encrypted = Place(id: "enc", name: "enc:v1:bmFtZQ", geo: .encrypted("enc:v1:Z2Vv"), position: 500)
        try await store.write { try $0.upsertPlace(encrypted) }

        let listed = try await store.placesSnapshot()
        #expect(listed.map(\.id) == ["enc", P.postOffice.id(.english), P.gym.id(.english), P.office.id(.english)])
        #expect(listed.first?.isEncrypted == true)
        for place in data.places {
            #expect(try await store.write { try $0.place(place.id) } == place)
        }
        #expect(try await store.write { try $0.allPlaces() }.count == data.places.count + 1)
    }

    @Test("Reminders: per task, every kind, deleted ones hidden, by creation time", arguments: StoreKind.allCases)
    func reminders(kind: StoreKind) async throws {
        let store = try kind.make()
        let data = Fixtures.sample(.english)
        try await seed(store, data)
        let task = T.cancelMembership.id(.english)
        let extra = [
            Reminder(
                id: "relative", taskID: task, kind: .relative, offsetMinutes: -15, fireAt: now, createdAt: now,
                deletedAt: nil),
            Reminder(id: "unknown", taskID: task, kind: .other("geofence-v2"), createdAt: now.addingTimeInterval(1)),
            Reminder(id: "no-kind", taskID: task, kind: nil, fireAt: now, deliveredAt: now, createdAt: nil),
            Reminder(id: "deleted", taskID: task, kind: .leave, radiusMeters: 200, createdAt: now, deletedAt: now),
        ]
        try await store.write { tx in for reminder in extra { try tx.upsertReminder(reminder) } }

        let listed = try await store.remindersSnapshot(of: task)
        #expect(listed.map(\.id) == ["no-kind", R.gymArrive.id(.english), "relative", "unknown"])
        #expect(
            try await store.remindersSnapshot(of: T.libraryBooks.id(.english)).map(\.id) == [
                R.libraryLeave.id(.english)
            ])
        #expect(try await store.remindersSnapshot(of: "unknown-task") == [])
        #expect(try await store.write { try $0.reminders(ofTask: task) }.count == 5)
        for reminder in data.reminders + extra {
            #expect(try await store.write { try $0.reminder(reminder.id) } == reminder)
        }
    }

    @Test("Observers see saved locations and reminders change", arguments: StoreKind.allCases)
    func observe(kind: StoreKind) async throws {
        let store = try kind.make()
        let places = store.observePlaces()
        let reminders = store.observeReminders(of: "t")
        #expect(await value(from: places) { $0.isEmpty } != nil)
        #expect(await value(from: reminders) { $0.isEmpty } != nil)
        try await store.write { tx in
            try tx.upsertPlace(Place(id: "p", name: "Gym", position: 1))
            try tx.upsertReminder(Reminder(id: "r", taskID: "t", kind: .arrive, radiusMeters: 150, createdAt: now))
        }
        #expect(await value(from: places) { $0.map(\.id) == ["p"] } != nil)
        #expect(await value(from: reminders) { $0.map(\.id) == ["r"] } != nil)
        try await store.write { tx in
            try tx.upsertReminder(
                Reminder(id: "r", taskID: "t", kind: .arrive, radiusMeters: 150, createdAt: now, deletedAt: now))
        }
        #expect(await value(from: reminders) { $0.isEmpty } != nil)
    }

    @Test("Purging a saved location or a reminder removes its row, registers and ops", arguments: StoreKind.allCases)
    func purge(kind: StoreKind) async throws {
        let store = try kind.make()
        try await store.write { tx in
            try tx.upsertPlace(Place(id: "p", name: "Gym", position: 1))
            try tx.upsertReminder(Reminder(id: "r", taskID: "t", kind: .arrive, radiusMeters: 150))
            try tx.writeFieldRegister(
                FieldRegister(entity: .place("p"), field: "name", value: json(#""Gym""#), ts: 1, device: "d"))
            try tx.writeFieldRegister(
                FieldRegister(entity: .reminder("r"), field: "kind", value: json(#""arrive""#), ts: 1, device: "d"))
            try tx.enqueue(
                [LocalOp(entity: .reminder("r"), field: "radius_m", value: json("300"))], commandID: nil, now: now)
        }
        try await store.applyServerChanges(ServerChanges(purged: [.place("p"), .reminder("r")], cursor: 1))
        #expect(try await store.write { try $0.place("p") } == nil)
        #expect(try await store.write { try $0.reminder("r") } == nil)
        #expect(try await store.fieldRegisters().isEmpty)
        #expect(try await store.pendingOps(.all, limit: nil).isEmpty)
    }

    @Test("Server changes and local changes write saved locations and reminders", arguments: StoreKind.allCases)
    func changeSets(kind: StoreKind) async throws {
        let store = try kind.make()
        let place = Place(
            id: "p", name: "Gym", geo: .coordinate(Coordinate(latitude: 0.03, longitude: 0.04)), position: 1)
        let pulled = Reminder(id: "r1", taskID: "t", kind: .relative, offsetMinutes: 10, createdAt: now)
        try await store.applyServerChanges(ServerChanges(places: [place], reminders: [pulled], cursor: 1))
        let local = Reminder(id: "r2", taskID: "t", kind: .leave, radiusMeters: 300, createdAt: now)
        try await store.applyLocalChange(LocalChange(reminders: [local], now: now))
        #expect(try await store.placesSnapshot() == [place])
        #expect(try await store.remindersSnapshot(of: "t") == [pulled, local])
    }

    // MARK: - Migration v7

    @Test(
        "A version 6 database is migrated to v7; rows are kept and locations, places and reminders come from the registers"
    )
    func migrationV7() async throws {
        let url = try TemporaryDatabase.makeURL()
        let queue = try DatabaseQueue(path: url.path)
        try SQLiteSchema.migrator(deviceID: { "opentodo-apple:v6-device" }).migrate(queue, upTo: "v6")
        try await queue.write { db in
            for id in ["located", "encrypted", "odd", "cleared", "plain"] {
                try db.execute(
                    sql: """
                        INSERT INTO tasks (id, title, priority, due_date, project_id, created_at, position, recurrence,
                            deadline, start, evening)
                        VALUES (?, 'Kept title', 2, '2026-03-12', 'p', 0, 3, 'every day', '2026-03-20', 'someday', 1)
                        """,
                    arguments: [id])
            }
            try db.execute(sql: "INSERT INTO projects (id, name, position) VALUES ('p', 'Home', 1)")
            try db.execute(
                sql: "INSERT INTO sections (id, name, project_id, position) VALUES ('s', 'Meetings', 'p', 1)")
            try db.execute(sql: "INSERT INTO labels (id, name, position) VALUES ('l', 'Errands', 1)")
            // Earlier versions wrote reminder ops with a due change (#77): an unsent one, a
            // refused one, and a task op.
            let ops: [(String, String, String, String, String, String, String?)] = [
                ("op-fire", "reminder", "relative", "fire_at", "1773300000000", "pending", nil),
                ("op-dismiss", "reminder", "relative", "dismissed_at", "null", "pending", nil),
                ("op-refused", "reminder", "arrive", "radius_m", "50", "rejected", "invalid_reminder"),
                ("op-task", "task", "plain", "title", #""New title""#, "pending", nil),
            ]
            for (id, entity, entityID, field, value, status, detail) in ops {
                try db.execute(
                    sql: """
                        INSERT INTO pending_ops (id, command_id, entity, entity_id, field, value, ts, device, status,
                            status_detail, attempts, created_at)
                        VALUES (?, 'cmd', ?, ?, ?, ?, 9, 'opentodo-apple:v6-device', ?, ?, 0, 0)
                        """,
                    arguments: [id, entity, entityID, field, Data(value.utf8), status, detail])
            }
            let registers: [(String, String, String, String)] = [
                ("task", "located", "location", #"{"name":"Gym","lat":0.0303,"lon":0.0404,"place_id":"gym"}"#),
                ("task", "encrypted", "location", #""enc:v1:bG9j""#),
                ("task", "odd", "location", #"{"name":"Gym","floor":2}"#),
                ("task", "cleared", "location", "null"),
                ("task", "no-row", "location", #"{"name":"Nowhere"}"#),
                ("task", "plain", "title", #""Kept title""#),
                ("place", "gym", "name", #""Gym""#),
                ("place", "gym", "address", #""5 Sample Road, Sampletown""#),
                ("place", "gym", "geo", #"{"lat":0.0303,"lon":0.0404}"#),
                ("place", "gym", "position", "2000"),
                ("place", "gym", "created_at", "1773000000000"),
                ("place", "secret", "name", #""enc:v1:bmFtZQ""#),
                ("place", "secret", "geo", #""enc:v1:Z2Vv""#),
                ("place", "secret", "created_at", "1772000000000"),
                ("place", "gone", "name", #""Old flat""#),
                ("place", "gone", "deleted_at", "1773100000000"),
                ("reminder", "arrive", "task_id", #""located""#),
                ("reminder", "arrive", "kind", #""arrive""#),
                ("reminder", "arrive", "radius_m", "150"),
                ("reminder", "arrive", "fire_at", "null"),
                ("reminder", "arrive", "dismissed_at", "1773200000000"),
                ("reminder", "arrive", "created_at", "1773000000000"),
                ("reminder", "relative", "task_id", #""plain""#),
                ("reminder", "relative", "kind", #""relative""#),
                ("reminder", "relative", "offset_minutes", "-15"),
                ("reminder", "relative", "fire_at", "1773000000000"),
                ("reminder", "relative", "delivered_at", "1773000000000"),
                ("reminder", "relative", "dismissed_at", "1773000000000"),
                ("reminder", "deadline", "task_id", #""plain""#),
                ("reminder", "deadline", "kind", #""deadline""#),
                ("reminder", "deadline", "offset_minutes", "0"),
                ("reminder", "deadline", "deleted_at", "1773100000000"),
                ("reminder", "future", "task_id", #""plain""#),
                ("reminder", "future", "kind", #""geofence-v2""#),
                ("reminder", "future", "radius_m", "12.5"),
                ("reminder", "orphan", "kind", #""leave""#),
            ]
            for (entity, id, field, value) in registers {
                try db.execute(
                    sql: """
                        INSERT INTO field_registers (entity, entity_id, field, value, ts, device)
                        VALUES (?, ?, ?, ?, 1, 'd')
                        """,
                    arguments: [entity, id, field, Data(value.utf8)])
            }
        }
        try queue.close()

        let store = try SQLiteLocalStore(fileURL: url)
        #expect(try await store.appliedMigrations() == SQLiteLocalStore.knownMigrations)

        // Task locations from the registers, encrypted and unreadable values as they came.
        let located = try #require(try await store.task("located"))
        #expect(
            located.location
                == TaskLocation(
                    name: "Gym", coordinate: Coordinate(latitude: 0.0303, longitude: 0.0404), placeID: "gym"))
        #expect(try await store.task("encrypted")?.location == .encrypted("enc:v1:bG9j"))
        #expect(
            try await store.task("odd")?.location
                == .unreadable(.object(["name": .string("Gym"), "floor": .number(2)])))
        #expect(try await store.task("cleared")?.location == nil)
        #expect(try await store.task("plain")?.location == nil)
        #expect(try await store.task("no-row") == nil)
        // Every other column is kept.
        for id in ["located", "encrypted", "odd", "cleared", "plain"] {
            let row = try #require(try await store.task(TaskID(id)))
            #expect(row.title == "Kept title" && row.priority == 2 && row.projectID == "p" && row.position == 3)
            #expect(row.due == .allDay(year: 2026, month: 3, day: 12) && row.serverFacts.recurrence == "every day")
            #expect(row.deadline == CalendarDay(year: 2026, month: 3, day: 20) && row.start == .someday && row.evening)
        }
        #expect(try await store.write { try $0.project("p") }?.name == "Home")
        #expect(try await store.write { try $0.section("s") }?.name == "Meetings")
        #expect(try await store.write { try $0.label("l") }?.name == "Errands")

        // Saved locations: encrypted ones listed, deleted ones hidden but stored.
        let places = try await store.placesSnapshot()
        // Without a position, a place sorts by its creation time in milliseconds.
        #expect(places.map(\.id) == ["gym", "secret"])
        #expect(
            places.first
                == Place(
                    id: "gym", name: "Gym", address: "5 Sample Road, Sampletown",
                    geo: .coordinate(Coordinate(latitude: 0.0303, longitude: 0.0404)), position: 2_000,
                    createdAt: Date(timeIntervalSince1970: 1_773_000_000)))
        #expect(places.last?.isEncrypted == true && places.last?.position == 1_772_000_000_000)
        #expect(try await store.write { try $0.place("gone") }?.isDeleted == true)

        // Reminders of every kind; the unconfirmed ops win over the registers, refused ops do not.
        let arrive = try #require(try await store.write { try $0.reminder("arrive") })
        #expect(arrive.kind == .arrive && arrive.radiusMeters == 150 && arrive.taskID == "located")
        #expect(arrive.dismissedAt == Date(timeIntervalSince1970: 1_773_200_000) && arrive.fireAt == nil)
        let relative = try #require(try await store.write { try $0.reminder("relative") })
        #expect(relative.offsetMinutes == -15 && relative.fireAt == Date(timeIntervalSince1970: 1_773_300_000))
        #expect(relative.dismissedAt == nil && relative.deliveredAt == Date(timeIntervalSince1970: 1_773_000_000))
        #expect(try await store.write { try $0.reminder("deadline") }?.isDeleted == true)
        let future = try #require(try await store.write { try $0.reminder("future") })
        #expect(future.kind == .other("geofence-v2") && future.radiusMeters == nil, "a fraction is left out")
        #expect(try await store.write { try $0.reminder("orphan") } == nil, "no task_id, no row")
        #expect(try await store.remindersSnapshot(of: "plain").map(\.id) == ["future", "relative"])

        // Registers, outbox and device are untouched.
        #expect(try await store.fieldRegisters().count == 36)
        #expect(
            try await store.pendingOps(.all, limit: nil).map(\.id) == [
                "op-fire", "op-dismiss", "op-refused", "op-task",
            ])
        #expect(try await store.syncCheckpoint().deviceID == "opentodo-apple:v6-device")
    }
}
