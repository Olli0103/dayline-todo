import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

// WP-27b: the planning fields travel as plain last-writer-wins task fields (upstream
// docs/sync.md v1.15.0, "Schema (v1)": `deadline`, `start`, `evening`).
@Suite("SyncEngine: planning fields")
struct PlanningSyncTests {
    @Test("Pulled deadline, start and evening are read into the row, and cleared when cleared elsewhere")
    func pulled() async throws {
        let server = FakeSyncServer()
        server.write("task", "t", "title", .string("Return the contract"), ts: 1)
        server.write("task", "t", "deadline", .string("2026-03-20"), ts: 1)
        server.write("task", "t", "start", .string("someday"), ts: 1)
        server.write("task", "t", "evening", .bool(true), ts: 1)
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server)
        await engine.sync()

        var task = try #require(try await device.store.task("t"))
        #expect(task.deadline == CalendarDay(year: 2026, month: 3, day: 20))
        #expect(task.start == .someday)
        #expect(task.evening)

        server.write("task", "t", "start", .string("2026-03-15"), ts: 2)
        server.write("task", "t", "deadline", .null, ts: 2)
        server.write("task", "t", "evening", .bool(false), ts: 2)
        await engine.sync()
        task = try #require(try await device.store.task("t"))
        #expect(task.start == .date(CalendarDay(year: 2026, month: 3, day: 15)))
        #expect(task.deadline == nil)
        #expect(!task.evening)
        #expect(server.requests.allSatisfy { $0.ops.isEmpty })
    }

    @Test(
        "A planning value that does not decode is reported and the row keeps its other fields",
        arguments: [
            ("deadline", JSONValue.string("2026-02-30")), ("start", .string("later")), ("start", .number(3)),
            ("evening", .string("yes")),
        ])
    func malformed(field: String, value: JSONValue) async throws {
        let server = FakeSyncServer()
        server.write("task", "t", "title", .string("Fine title"), ts: 3)
        server.write("task", "t", field, value, ts: 3)
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server)

        let report = await engine.sync()

        #expect(report.outcome == .completed)
        #expect(report.diagnostics == [.skippedValue(entity: .task("t"), field: field)])
        let task = try #require(try await device.store.task("t"))
        #expect(task.title == "Fine title")
        #expect(task.deadline == nil && task.start == nil && !task.evening)
    }

    @Test("Local planning edits are sent as their wire values")
    func pushed() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        try await device.createTask("t", title: "Paint the shed")
        try await device.edit("t", .deadline, JSONCoding.encode("2026-03-20"))
        try await device.edit("t", .start, JSONCoding.encode("someday"))
        try await device.edit("t", .evening, JSONCoding.encode(true))
        await device.engine(server).sync()

        let values = server.values("task", "t")
        #expect(values["deadline"] == .string("2026-03-20"))
        #expect(values["start"] == .string("someday"))
        #expect(values["evening"] == .bool(true))
        let task = try #require(try await device.store.task("t"))
        #expect(task.start == .someday && task.evening)
    }

    @Test("A plain create sends no planning fields; the server's defaults apply")
    func createWithoutPlan() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        try await device.createTask("t", title: "Plain")
        await device.engine(server).sync()
        let sent = Set(server.requests.flatMap(\.ops).map(\.field))
        #expect(sent.isDisjoint(with: ["deadline", "start", "evening"]))
        #expect(sent.contains("title"))
    }
}
