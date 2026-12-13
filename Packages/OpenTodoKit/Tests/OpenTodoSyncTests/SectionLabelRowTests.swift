import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// WP-27: section and label rows are derived from their registers like project rows.
@Suite("SyncEngine: section and label rows")
struct SectionLabelRowTests {
    @Test("Pulled section and label ops become rows; unmodelled fields stay registers")
    func materialized() async throws {
        let server = FakeSyncServer()
        server.write("project", "p", "name", .string("P"), ts: 1)
        server.write("section", "s1", "name", .string("Now"), ts: 2)
        server.write("section", "s1", "project_id", .string("p"), ts: 2)
        server.write("section", "s1", "position", .number(1), ts: 2)
        server.write("section", "s1", "color", .string("#2f9e44"), ts: 2)
        server.write("section", "s1", "icon", .null, ts: 2)
        // No position: sorted by its creation time.
        server.write("section", "s2", "name", .string("Later"), ts: 3)
        server.write("section", "s2", "project_id", .string("p"), ts: 3)
        server.write("section", "s2", "created_at", .number(5_000), ts: 3)
        server.write("label", "l1", "name", .string("Errands"), ts: 4)
        server.write("label", "l1", "color", .string("#f59e0b"), ts: 4)
        server.write("label", "l1", "position", .number(1), ts: 4)
        server.write("label", "l1", "manual_order", .array([]), ts: 4)
        // Neither position nor created_at: the oldest clock among its fields.
        server.write("label", "l2", "name", .string("Phone"), ts: 7)
        // A colour that is not a string reads as no colour, as for projects.
        server.write("label", "l2", "color", .number(3), ts: 8)
        let device = Device("opentodo-apple:device-a")

        let report = await device.engine(server).sync()

        #expect(report.outcome == .completed)
        #expect(report.diagnostics.isEmpty)
        #expect(
            try await device.store.sectionsSnapshot("p") == [
                ProjectSection(id: "s1", name: "Now", projectID: "p", position: 1, color: "#2f9e44"),
                ProjectSection(id: "s2", name: "Later", projectID: "p", position: 5_000),
            ])
        #expect(
            try await device.store.labelsSnapshot() == [
                TaskLabel(id: "l1", name: "Errands", color: "#f59e0b", position: 1),
                TaskLabel(id: "l2", name: "Phone", position: 7),
            ])
        let registers = try await device.store.fieldRegisters()
        #expect(registers.contains { $0.entity == .section("s1") && $0.field == "icon" })
        #expect(registers.contains { $0.entity == .label("l1") && $0.field == "manual_order" })
    }

    @Test("A section without project_id gives no row; a value that does not decode is reported")
    func incomplete() async throws {
        let server = FakeSyncServer()
        server.write("section", "no-project", "name", .string("Waiting for its project"), ts: 2)
        server.write("label", "bad", "name", .number(3), ts: 2)
        server.write("label", "bad", "position", .number(1), ts: 2)
        let device = Device("opentodo-apple:device-a")

        let report = await device.engine(server).sync()

        #expect(report.diagnostics == [.skippedValue(entity: .label("bad"), field: "name")])
        #expect(try await device.store.write { try $0.section("no-project") } == nil)
        #expect(try await device.store.write { try $0.label("bad") }?.position == 1)

        // The project ID arrives later: now there is a row.
        server.write("section", "no-project", "project_id", .string("p"), ts: 3)
        _ = await device.engine(server).sync()
        #expect(try await device.store.write { try $0.section("no-project") }?.name == "Waiting for its project")
    }

    @Test("deleted_at tombstones a section or label, null restores it, a purge removes the row")
    func deletes() async throws {
        let server = FakeSyncServer()
        server.write("section", "s", "name", .string("S"), ts: 1)
        server.write("section", "s", "project_id", .string("p"), ts: 1)
        server.write("label", "l", "name", .string("L"), ts: 1)
        server.write("section", "s", "deleted_at", .number(1_000), ts: 2)
        server.write("label", "l", "deleted_at", .number(1_000), ts: 2)
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server)

        _ = await engine.sync()
        #expect(try await device.store.sectionsSnapshot("p").isEmpty)
        #expect(try await device.store.labelsSnapshot().isEmpty)
        #expect(try await device.store.write { try $0.section("s") }?.deletedAt == Date(timeIntervalSince1970: 1))
        #expect(try await device.store.write { try $0.label("l") }?.deletedAt == Date(timeIntervalSince1970: 1))

        server.write("section", "s", "deleted_at", .null, ts: 3)
        server.write("label", "l", "deleted_at", .null, ts: 3)
        _ = await engine.sync()
        #expect(try await device.store.sectionsSnapshot("p").map(\.id) == ["s"])
        #expect(try await device.store.labelsSnapshot().map(\.id) == ["l"])

        server.purge("section", "s")
        server.purge("label", "l")
        _ = await engine.sync()
        #expect(try await device.store.write { try $0.section("s") } == nil)
        #expect(try await device.store.write { try $0.label("l") } == nil)
    }

    @Test("Registers stored before rows were derived get their rows once")
    func catchUp() async throws {
        let device = Device("opentodo-apple:device-a")
        // As left by a build that kept section and label registers without rows.
        _ = try await device.store.write { tx in
            for (entity, field, value) in [
                (EntityRef.section("s"), "name", "\"Earlier\""), (.section("s"), "project_id", "\"p\""),
                (.label("l"), "name", "\"Kept\""),
            ] {
                _ = try tx.recordFieldRegister(
                    FieldRegister(entity: entity, field: field, value: Data(value.utf8), ts: 5, device: "web-device"))
            }
        }
        #expect(try await device.store.sectionsSnapshot("p").isEmpty)
        let server = FakeSyncServer()

        _ = await device.engine(server).sync()

        #expect(try await device.store.sectionsSnapshot("p").map(\.name) == ["Earlier"])
        #expect(try await device.store.labelsSnapshot().map(\.name) == ["Kept"])
        let done = try await device.store.write { try $0.syncMetadata("materialized_kinds") }
        #expect(done.map { String(decoding: $0, as: UTF8.self) } == #"["label","section"]"#)

        // Once only: a row removed afterwards is not derived again by the next run.
        try await device.store.write { try $0.removeLabel("l") }
        _ = await device.engine(server).sync()
        #expect(try await device.store.labelsSnapshot().isEmpty)
    }
}
