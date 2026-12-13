import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoAPI

// WP-27c: the wire form of `day_part` and `sector` (upstream docs/api.md v1.15.0, "Task
// fields"; pinned schema `Task`).

private func encode<T: Encodable>(_ value: T) throws -> [String: Any] {
    let data = try JSONEncoder().encode(value)
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private func decode(_ fields: String) throws -> TaskItem {
    try JSONDecoder().decode(WireTask.self, from: Data(#"{"id":"x",\#(fields)}"#.utf8)).model()
}

@Suite("Wire mapping: day part and time sector")
struct DayPartSectorWireTests {
    @Test(
        "Day part and sector round-trip through the wire form",
        arguments: [
            (DayPart?.none, String?.none), (.morning, "2026-W45"), (.afternoon, "2026-11"), (nil, "2026-Q4"),
            // A value this client cannot read is kept as it came.
            (nil, "2027-H1"),
        ])
    func roundTrip(dayPart: DayPart?, sector: String?) throws {
        let task = TaskItem(
            id: "t", title: "Plan", dayPart: dayPart, sector: sector.flatMap(TimeSector.init(wireValue:)),
            createdAt: Date(timeIntervalSince1970: 1_765_000_000))
        let data = try JSONEncoder().encode(WireTask(task))
        #expect(try JSONDecoder().decode(WireTask.self, from: data).model() == task)
    }

    @Test("Wire names and values: day_part and sector as strings or explicit null")
    func wireNames() throws {
        let task = TaskItem(
            id: "t", title: "Plan", dayPart: .morning, sector: TimeSector(wireValue: "2026-W45"), createdAt: Date())
        let json = try encode(WireTask(task))
        #expect(json["day_part"] as? String == "morning")
        #expect(json["sector"] as? String == "2026-W45")
        let plain = try encode(WireTask(TaskItem(id: "t", title: "Plan", createdAt: Date())))
        #expect(plain["day_part"] is NSNull)
        #expect(plain["sector"] is NSNull)
    }

    @Test("Decoding: missing, null and empty read as none; set values are read")
    func decoding() throws {
        let old = try decode(#""title":"Old server""#)
        #expect(old.dayPart == nil && old.sector == nil)
        let explicit = try decode(#""day_part":null,"sector":null"#)
        #expect(explicit.dayPart == nil && explicit.sector == nil)
        // "A REST `null` SHALL be stored as empty": an empty sector is none.
        #expect(try decode(#""sector":"""#).sector == nil)
        let set = try decode(#""day_part":"afternoon","sector":"2026-Q4","evening":false"#)
        #expect(set.dayPart == .afternoon)
        #expect(set.sector?.period == TimeSector.Period(kind: .quarter, year: 2026, number: 4))
    }

    @Test(
        "Lenient decoding: an unknown day part reads as none, a value of another type as none, the task is kept",
        arguments: [
            #""day_part":"evening""#, #""day_part":"night""#, #""day_part":3"#, #""day_part":{"x":1}"#,
            #""sector":5"#, #""sector":true"#, #""sector":["2026-W45"]"#,
        ])
    func lenient(fields: String) throws {
        let task = try decode(#""title":"Kept",\#(fields)"#)
        #expect(task.title == "Kept")
        #expect(task.dayPart == nil && task.sector == nil)
    }

    @Test("A sector string this client cannot read is kept as it came and still counts as a sector")
    func unreadableSector() throws {
        let task = try decode(#""sector":"this week""#)
        #expect(task.sector?.wireValue == "this week")
        #expect(task.sector?.period == nil)
        #expect(!task.isInInbox)
    }

    @Test("A day part and the evening flag are read independently; Evening wins")
    func eveningAndDayPart() throws {
        let task = try decode(#""day_part":"morning","evening":true"#)
        #expect(task.dayPart == .morning && task.evening)
        #expect(task.partOfDay == .evening)
    }

    @Test("A create body sends day_part and sector only when set")
    func newTask() throws {
        let plain = try encode(NewTask(TaskItem(id: "t", title: "Plain", createdAt: Date())))
        #expect(plain["day_part"] == nil && plain["sector"] == nil)
        let planned = try encode(
            NewTask(
                TaskItem(
                    id: "t", title: "Plan", dayPart: .afternoon, sector: TimeSector(wireValue: "2026-11"),
                    createdAt: Date())))
        #expect(planned["day_part"] as? String == "afternoon")
        #expect(planned["sector"] as? String == "2026-11")
    }
}
