import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

// WP-27c: `day_part` and `sector` travel as plain last-writer-wins task fields (upstream
// docs/api.md v1.15.0, "Task fields"; openspec day-parts and time-sectors: "synced as a
// field operation, converging by per-field last-writer-wins").
@Suite("SyncEngine: day part and time sector")
struct DayPartSectorSyncTests {
    @Test("Pulled day_part and sector are read into the row, and cleared when cleared elsewhere")
    func pulled() async throws {
        let server = FakeSyncServer()
        server.write("task", "t", "title", .string("Clear out the garage"), ts: 1)
        server.write("task", "t", "day_part", .string("morning"), ts: 1)
        server.write("task", "t", "sector", .string("2026-W45"), ts: 1)
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server)
        await engine.sync()

        var task = try #require(try await device.store.task("t"))
        #expect(task.dayPart == .morning)
        #expect(task.sector?.wireValue == "2026-W45")
        #expect(!task.isInInbox)

        // The web app clears a sector with "" (a REST null is stored as empty), a part
        // with null.
        server.write("task", "t", "day_part", .null, ts: 2)
        server.write("task", "t", "sector", .string(""), ts: 2)
        await engine.sync()
        task = try #require(try await device.store.task("t"))
        #expect(task.dayPart == nil && task.sector == nil)
        #expect(task.isInInbox)

        server.write("task", "t", "sector", .null, ts: 3)
        server.write("task", "t", "day_part", .string("afternoon"), ts: 3)
        await engine.sync()
        task = try #require(try await device.store.task("t"))
        #expect(task.dayPart == .afternoon && task.sector == nil)
        #expect(server.requests.allSatisfy { $0.ops.isEmpty }, "Reading never writes")
    }

    @Test(
        "Values this client cannot read: an unknown part is none, an unknown sector string is kept; nothing is reported",
        arguments: [("day_part", "evening"), ("day_part", "night"), ("sector", "2027-H1"), ("sector", "this week")])
    func unknownStrings(field: String, value: String) async throws {
        let server = FakeSyncServer()
        server.write("task", "t", "title", .string("Fine title"), ts: 3)
        server.write("task", "t", field, .string(value), ts: 3)
        let device = Device("opentodo-apple:device-a")
        let report = await device.engine(server).sync()

        #expect(report.outcome == .completed)
        #expect(report.diagnostics.isEmpty)
        let task = try #require(try await device.store.task("t"))
        #expect(task.dayPart == nil)
        #expect(task.sector?.wireValue == (field == "sector" ? value : nil))
        // The server keeps its value; this client never rewrites it.
        #expect(server.values("task", "t")[field] == .string(value))
    }

    @Test(
        "A value that is not a string is reported and the row keeps its other fields",
        arguments: [("day_part", JSONValue.number(1)), ("day_part", .bool(true)), ("sector", .number(202645))])
    func malformed(field: String, value: JSONValue) async throws {
        let server = FakeSyncServer()
        server.write("task", "t", "title", .string("Fine title"), ts: 3)
        server.write("task", "t", field, value, ts: 3)
        let device = Device("opentodo-apple:device-a")
        let report = await device.engine(server).sync()

        #expect(report.outcome == .completed)
        #expect(report.diagnostics == [.skippedValue(entity: .task("t"), field: field)])
        let task = try #require(try await device.store.task("t"))
        #expect(task.title == "Fine title")
        #expect(task.dayPart == nil && task.sector == nil)
    }

    @Test("Wire values of the fields")
    func fieldValues() throws {
        var task = TaskItem(id: "t", title: "t", createdAt: Date(timeIntervalSince1970: 0))
        #expect(String(decoding: TaskField.dayPart.value(of: task), as: UTF8.self) == "null")
        // No sector is `""`, never null: "checkSector accepts "" or a valid time sector
        // (time-sectors D1); null is refused" (upstream internal/sync/kinds.go v1.15.0).
        #expect(String(decoding: TaskField.sector.value(of: task), as: UTF8.self) == #""""#)
        #expect(!TaskField.dayPart.isWritten(creating: task) && !TaskField.sector.isWritten(creating: task))
        task.dayPart = .afternoon
        task.sector = TimeSector(wireValue: "2026-Q4")
        #expect(String(decoding: TaskField.dayPart.value(of: task), as: UTF8.self) == #""afternoon""#)
        #expect(String(decoding: TaskField.sector.value(of: task), as: UTF8.self) == #""2026-Q4""#)
        #expect(TaskField.dayPart.isWritten(creating: task) && TaskField.sector.isWritten(creating: task))
        #expect(TaskField.dayPart.rawValue == "day_part" && TaskField.sector.rawValue == "sector")

        var applied = TaskItem(id: "t", title: "t", createdAt: Date(timeIntervalSince1970: 0))
        try TaskField.dayPart.apply(Data(#""morning""#.utf8), to: &applied)
        try TaskField.sector.apply(Data(#""2026-11""#.utf8), to: &applied)
        #expect(applied.dayPart == .morning && applied.sector?.wireValue == "2026-11")
        try TaskField.sector.apply(Data(#""""#.utf8), to: &applied)
        try TaskField.dayPart.apply(Data("null".utf8), to: &applied)
        #expect(applied.dayPart == nil && applied.sector == nil)
    }

    @Test("Local edits of the fields are sent as their wire values")
    func pushed() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        try await device.createTask("t", title: "Run")
        try await device.edit("t", .dayPart, JSONCoding.encode("morning"))
        try await device.edit("t", .sector, JSONCoding.encode("2026-W11"))
        await device.engine(server).sync()

        let values = server.values("task", "t")
        #expect(values["day_part"] == .string("morning"))
        #expect(values["sector"] == .string("2026-W11"))
        let task = try #require(try await device.store.task("t"))
        #expect(task.dayPart == .morning && task.sector?.wireValue == "2026-W11")
    }

    @Test("A plain create sends neither field: \"no operation is written for it\"")
    func createWithoutPlan() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        try await device.createTask("t", title: "Plain")
        await device.engine(server).sync()
        let sent = Set(server.requests.flatMap(\.ops).map(\.field))
        #expect(sent.isDisjoint(with: ["day_part", "sector"]))
        #expect(sent.contains("title"))
    }
}
