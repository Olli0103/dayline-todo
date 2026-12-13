import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoAPI

// WP-45: the wire form of a task's `location` (upstream docs/api.md v1.15.0, "Task
// fields": "`location` … `{name?, address?, lat?, lon?, place_id?}` … or `null`").

private func encode<T: Encodable>(_ value: T) throws -> [String: Any] {
    let data = try JSONEncoder().encode(value)
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private func decode(_ fields: String) throws -> TaskItem {
    try JSONDecoder().decode(WireTask.self, from: Data(#"{"id":"x",\#(fields)}"#.utf8)).model()
}

@Suite("Wire mapping: task location")
struct LocationWireTests {
    @Test("A location decodes into its members; missing and null are no location")
    func decoding() throws {
        #expect(try decode(#""title":"T""#).location == nil)
        #expect(try decode(#""location":null"#).location == nil)
        #expect(try decode(#""location":{"name":"Garage"}"#).location == TaskLocation(name: "Garage"))
        #expect(
            try decode(#""location":{"name":"Gym","address":"5 Sample Road","lat":0.03,"lon":0.04,"place_id":"g"}"#)
                .location
                == TaskLocation(
                    name: "Gym", address: "5 Sample Road", coordinate: Coordinate(latitude: 0.03, longitude: 0.04),
                    placeID: "g"))
    }

    @Test(
        "An encrypted or unknown location is kept as it came; the rest of the task still decodes",
        arguments: [
            #""enc:v1:bG9j""#, #"{"name":"Gym","floor":2}"#, #"{"lat":91,"lon":0}"#, #"{"lat":1}"#, "42",
            #"["Gym"]"#, #""Garage""#, "{}",
        ])
    func kept(value: String) throws {
        let task = try decode(#""title":"Kept","location":\#(value)"#)
        #expect(task.title == "Kept")
        let location = try #require(task.location)
        #expect(!location.isReadable)
        // Written back unchanged: the same JSON value.
        let json = try JSONDecoder().decode(RawJSON.self, from: Data(value.utf8))
        #expect(location.wire == json)
        #expect(try JSONDecoder().decode(RawJSON.self, from: JSONEncoder().encode(location)) == json)
    }

    @Test("Round trip through WireTask; create body only when set")
    func roundTrip() throws {
        let located = TaskItem(
            id: "t", title: "Gym", location: TaskLocation(name: "Gym", placeID: "g"),
            createdAt: Date(timeIntervalSince1970: 1_765_000_000))
        #expect(
            try JSONDecoder().decode(WireTask.self, from: JSONEncoder().encode(WireTask(located))).model() == located)
        let body = try encode(NewTask(located))
        #expect(body["location"] as? [String: String] == ["name": "Gym", "place_id": "g"])
        #expect(try encode(NewTask(TaskItem(id: "t", title: "Plain", createdAt: Date())))["location"] == nil)
    }

    @Test("Patch: the whole new value, null to remove, nothing when unchanged")
    func patch() throws {
        let set = try encode(
            TaskPatch(TaskChanges(location: FieldChange(old: nil, new: TaskLocation(name: "Home")))))
        #expect(set.count == 1 && set["location"] as? [String: String] == ["name": "Home"])
        let cleared = try encode(
            TaskPatch(TaskChanges(location: FieldChange(old: TaskLocation(name: "Home"), new: nil))))
        #expect(cleared.count == 1 && cleared["location"] is NSNull)
        #expect(try encode(TaskPatch(TaskChanges(title: FieldChange(old: "a", new: "b"))))["location"] == nil)
    }
}
