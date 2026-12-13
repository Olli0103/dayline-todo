import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// WP-45 (issue #92): task locations, saved locations and reminders of every kind are
/// derived from their registers by the sync engine.
@Suite("SyncEngine: locations, saved locations and reminders")
struct LocationSyncTests {
    @Test("A pulled location becomes the task's location; encrypted and unknown values are kept as they came")
    func taskLocations() async throws {
        let server = FakeSyncServer()
        for id in ["typed", "linked", "encrypted", "odd", "none"] {
            server.write("task", id, "title", .string(id), ts: 1)
        }
        server.write("task", "typed", "location", .object(["name": .string("Garage")]), ts: 2)
        server.write(
            "task", "linked", "location",
            .object([
                "name": .string("Gym"), "lat": .number(0.0303), "lon": .number(0.0404), "place_id": .string("gym"),
            ]), ts: 2)
        server.write("task", "encrypted", "location", .string("enc:v1:bG9j"), ts: 2)
        server.write("task", "odd", "location", .object(["name": .string("Gym"), "floor": .number(2)]), ts: 2)
        server.write("task", "none", "location", .null, ts: 2)
        let device = Device("opentodo-apple:device-a")

        let report = await device.engine(server).sync()

        #expect(report.outcome == .completed)
        #expect(report.diagnostics.isEmpty)
        #expect(try await device.store.task("typed")?.location == TaskLocation(name: "Garage"))
        #expect(
            try await device.store.task("linked")?.location
                == TaskLocation(
                    name: "Gym", coordinate: Coordinate(latitude: 0.0303, longitude: 0.0404), placeID: "gym"))
        #expect(try await device.store.task("encrypted")?.location == .encrypted("enc:v1:bG9j"))
        #expect(
            try await device.store.task("odd")?.location
                == .unreadable(.object(["name": .string("Gym"), "floor": .number(2)])))
        #expect(try await device.store.task("none")?.location == nil)

        // A later clear removes it.
        server.write("task", "typed", "location", .null, ts: 3)
        _ = await device.engine(server).sync()
        #expect(try await device.store.task("typed")?.location == nil)
    }

    @Test("Saved locations become rows; deletes tombstone them, a purge removes them")
    func places() async throws {
        let server = FakeSyncServer()
        server.write("place", "gym", "name", .string("Gym"), ts: 1)
        server.write("place", "gym", "address", .string("5 Sample Road, Sampletown"), ts: 1)
        server.write("place", "gym", "geo", .object(["lat": .number(0.0303), "lon": .number(0.0404)]), ts: 1)
        server.write("place", "gym", "position", .number(2), ts: 1)
        server.write("place", "office", "name", .string("Office"), ts: 2)
        server.write("place", "office", "address", .string(""), ts: 2)
        server.write("place", "office", "geo", .null, ts: 2)
        server.write("place", "office", "position", .number(1), ts: 2)
        server.write("place", "secret", "name", .string("enc:v1:bmFtZQ"), ts: 3)
        server.write("place", "secret", "geo", .string("enc:v1:Z2Vv"), ts: 3)
        server.write("place", "secret", "position", .number(3), ts: 3)
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server)

        _ = await engine.sync()
        let places = try await device.store.placesSnapshot()
        #expect(places.map(\.id) == ["office", "gym", "secret"])
        #expect(places[0] == Place(id: "office", name: "Office", position: 1), "an empty address is none")
        #expect(places[1].coordinate == Coordinate(latitude: 0.0303, longitude: 0.0404))
        #expect(places[1].address == "5 Sample Road, Sampletown")
        #expect(places[2].isEncrypted && places[2].geo == .encrypted("enc:v1:Z2Vv"))

        // "Rename the location or move its pin, and every linked task shows the change."
        server.write("place", "gym", "name", .string("Gym (new hall)"), ts: 4)
        server.write("place", "office", "deleted_at", .number(1_000), ts: 4)
        _ = await engine.sync()
        #expect(try await device.store.placesSnapshot().map(\.name) == ["Gym (new hall)", "enc:v1:bmFtZQ"])
        #expect(try await device.store.write { try $0.place("office") }?.deletedAt == Date(timeIntervalSince1970: 1))

        server.purge("place", "secret")
        _ = await engine.sync()
        #expect(try await device.store.write { try $0.place("secret") } == nil)
    }

    @Test("Reminders of all five kinds and unknown kinds become rows; one without task_id does not")
    func reminders() async throws {
        let server = FakeSyncServer()
        server.write("task", "t", "title", .string("Task"), ts: 1)
        func reminder(_ id: String, _ fields: [String: JSONValue], ts: Int64 = 2) {
            for (field, value) in fields.sorted(by: { $0.key < $1.key }) {
                server.write("reminder", id, field, value, ts: ts)
            }
        }
        reminder(
            "relative",
            [
                "task_id": .string("t"), "kind": .string("relative"), "offset_minutes": .number(-15),
                "fire_at": .number(1_773_300_000_000), "created_at": .number(1_000),
            ])
        reminder(
            "absolute",
            [
                "task_id": .string("t"), "kind": .string("absolute"), "fire_at": .number(1_773_400_000_000),
                "created_at": .number(2_000),
            ])
        reminder(
            "deadline",
            [
                "task_id": .string("t"), "kind": .string("deadline"), "offset_minutes": .number(0),
                "created_at": .number(3_000),
            ])
        reminder(
            "arrive",
            [
                "task_id": .string("t"), "kind": .string("arrive"), "radius_m": .number(150),
                "dismissed_at": .number(5_000), "created_at": .number(4_000),
            ])
        reminder(
            "leave",
            [
                "task_id": .string("t"), "kind": .string("leave"), "radius_m": .number(5_000),
                "created_at": .number(5_000),
            ])
        reminder("future", ["task_id": .string("t"), "kind": .string("geofence-v2"), "created_at": .number(6_000)])
        reminder("orphan", ["kind": .string("leave"), "radius_m": .number(300)])
        let device = Device("opentodo-apple:device-a")

        let report = await device.engine(server).sync()
        #expect(report.diagnostics.isEmpty)
        let rows = try await device.store.remindersSnapshot(of: "t")
        #expect(rows.map(\.id) == ["relative", "absolute", "deadline", "arrive", "leave", "future"])
        #expect(rows.map(\.kind) == [.relative, .absolute, .deadline, .arrive, .leave, .other("geofence-v2")])
        #expect(rows[0].offsetMinutes == -15 && rows[0].fireAt == Date(timeIntervalSince1970: 1_773_300_000))
        #expect(rows[3].radiusMeters == 150 && rows[3].isDismissed && rows[3].isValidLocationReminder)
        #expect(rows[4].radiusMeters == 5_000 && rows[4].isValidLocationReminder)
        #expect(try await device.store.write { try $0.reminder("orphan") } == nil)

        // Arm again on another device clears dismissed_at; a delete hides it.
        server.write("reminder", "arrive", "dismissed_at", .null, ts: 3)
        server.write("reminder", "leave", "deleted_at", .number(9_000), ts: 3)
        server.write("reminder", "orphan", "task_id", .string("t"), ts: 3)
        _ = await device.engine(server).sync()
        let after = try await device.store.remindersSnapshot(of: "t")
        #expect(after.first { $0.id == "arrive" }?.isDismissed == false)
        #expect(!after.contains { $0.id == "leave" })
        #expect(after.contains { $0.id == "orphan" })
    }

    @Test("A reminder value that does not decode is reported and the row keeps its previous value")
    func undecodable() async throws {
        let server = FakeSyncServer()
        server.write("reminder", "r", "task_id", .string("t"), ts: 1)
        server.write("reminder", "r", "kind", .string("arrive"), ts: 1)
        server.write("reminder", "r", "radius_m", .number(150), ts: 1)
        let device = Device("opentodo-apple:device-a")
        _ = await device.engine(server).sync()
        server.write("reminder", "r", "radius_m", .string("wide"), ts: 2)
        let report = await device.engine(server).sync()
        #expect(report.diagnostics == [.skippedValue(entity: .reminder("r"), field: "radius_m")])
        #expect(try await device.store.write { try $0.reminder("r") }?.radiusMeters == 150)
    }
}
