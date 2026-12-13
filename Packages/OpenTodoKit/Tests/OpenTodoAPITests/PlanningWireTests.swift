import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoAPI

// WP-27b: the wire form of `deadline`, `start` and `evening` (upstream docs/sync.md
// v1.15.0, "Schema (v1)", and docs/api.md "Task fields").

private let march20 = CalendarDay(year: 2026, month: 3, day: 20)

private func encode<T: Encodable>(_ value: T) throws -> [String: Any] {
    let data = try JSONEncoder().encode(value)
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private func decode(_ fields: String) throws -> TaskItem {
    try JSONDecoder().decode(WireTask.self, from: Data(#"{"id":"x",\#(fields)}"#.utf8)).model()
}

@Suite("Wire mapping: planning fields")
struct PlanningWireTests {
    @Test(
        "Planning fields round-trip through the wire form",
        arguments: [
            (CalendarDay?.none, StartValue?.none, false),
            (march20, StartValue.someday, true),
            (nil, StartValue.date(march20), false),
            (march20, nil, true),
        ])
    func roundTrip(deadline: CalendarDay?, start: StartValue?, evening: Bool) throws {
        let task = TaskItem(
            id: "t", title: "Plan", deadline: deadline, start: start, evening: evening,
            createdAt: Date(timeIntervalSince1970: 1_765_000_000))
        let data = try JSONEncoder().encode(WireTask(task))
        #expect(try JSONDecoder().decode(WireTask.self, from: data).model() == task)
    }

    @Test("Wire names and values: deadline and start as strings or explicit null, evening as a boolean")
    func wireNames() throws {
        let task = TaskItem(
            id: "t", title: "Plan", deadline: march20, start: .someday, evening: true, createdAt: Date())
        let json = try encode(WireTask(task))
        #expect(json["deadline"] as? String == "2026-03-20")
        #expect(json["start"] as? String == "someday")
        #expect(json["evening"] as? Bool == true)
        let dated = try encode(WireTask(TaskItem(id: "t", title: "Plan", start: .date(march20), createdAt: Date())))
        #expect(dated["start"] as? String == "2026-03-20")
        #expect(dated["deadline"] is NSNull)
        #expect(dated["evening"] as? Bool == false)
    }

    @Test("Decoding: missing fields read as unset; evening defaults to false")
    func missing() throws {
        // `evening`: "boolean, default false".
        let task = try decode(#""title":"Old server""#)
        #expect(task.deadline == nil && task.start == nil && !task.evening)
        let explicit = try decode(#""deadline":null,"start":null,"evening":null"#)
        #expect(explicit.deadline == nil && explicit.start == nil && !explicit.evening)
        let set = try decode(#""deadline":"2026-03-20","start":"2026-03-20","evening":true"#)
        #expect(set.deadline == march20 && set.start == .date(march20) && set.evening)
        #expect(try decode(#""start":"someday""#).start == .someday)
    }

    @Test(
        "A planning value this client cannot read is unset; the rest of the task still decodes",
        arguments: [
            #""deadline":"2026-02-30""#, #""deadline":"20.03.2026""#, #""deadline":20260320"#,
            #""start":"later""#, #""start":"2026-13-01""#, #""start":true"#, #""evening":"yes""#,
        ])
    func unreadable(field: String) throws {
        let task = try decode(#""title":"Kept",\#(field)"#)
        #expect(task.title == "Kept")
        #expect(task.deadline == nil && task.start == nil && !task.evening)
    }

    @Test("Create body: planning fields only when set, evening only when true")
    func newTask() throws {
        let plain = try encode(NewTask(TaskItem(id: "t", title: "Plain", createdAt: Date())))
        #expect(plain["deadline"] == nil && plain["start"] == nil && plain["evening"] == nil)
        let planned = try encode(
            NewTask(
                TaskItem(id: "t", title: "Plan", deadline: march20, start: .someday, evening: true, createdAt: Date())))
        #expect(planned["deadline"] as? String == "2026-03-20")
        #expect(planned["start"] as? String == "someday")
        #expect(planned["evening"] as? Bool == true)
    }

    @Test("Patch: only the changed planning fields; null clears; evening false is sent")
    func patch() throws {
        let set = TaskChanges(
            deadline: FieldChange(old: nil, new: march20), start: FieldChange(old: nil, new: .date(march20)),
            evening: FieldChange(old: false, new: true))
        let json = try encode(TaskPatch(set))
        #expect(json["deadline"] as? String == "2026-03-20")
        #expect(json["start"] as? String == "2026-03-20")
        #expect(json["evening"] as? Bool == true)
        #expect(json.count == 3)

        let cleared = try encode(
            TaskPatch(
                TaskChanges(
                    deadline: FieldChange(old: march20, new: nil), start: FieldChange(old: .someday, new: nil),
                    evening: FieldChange(old: true, new: false))))
        #expect(cleared["deadline"] is NSNull)
        #expect(cleared["start"] is NSNull)
        #expect(cleared["evening"] as? Bool == false)

        // "The API writes exactly what you send: unlike the app, it does not clear `due`
        // when parking": parking sends `start` alone.
        let parked = try encode(TaskPatch(TaskChanges(start: FieldChange(old: nil, new: .someday))))
        #expect(parked.count == 1 && parked["start"] as? String == "someday")
        #expect(!TaskPatch(evening: false).isEmpty)
        #expect(!TaskPatch(deadline: .clear).isEmpty)
    }
}
