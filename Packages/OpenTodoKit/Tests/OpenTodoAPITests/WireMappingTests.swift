import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoAPI

private func ms(_ value: Double) -> Date { Date(timeIntervalSince1970: value / 1_000) }

private let fullTask = TaskItem(
    id: "00000000-0000-4000-8000-00000000000a",
    title: "Call the plumber",
    notes: "Ask about **Tuesday**",
    due: .zoned(
        CalendarDay(year: 2026, month: 12, day: 9), hour: 8, minute: 15,
        timeZone: TimeZone(identifier: "Europe/Berlin")!),
    priority: 1,
    labelIDs: ["label-a", "label-b"],
    completedAt: ms(1_765_200_000_123),
    deletedAt: ms(1_765_300_000_000),
    projectID: "project-1",
    sectionID: "section-1",
    parentID: "task-parent",
    createdAt: ms(1_765_000_000_001),
    position: 1_500.25
)

private let minimalTask = TaskItem(id: "t-min", title: "Minimal", createdAt: ms(1_765_000_000_000))

private func encode<T: Encodable>(_ value: T) throws -> [String: Any] {
    let data = try JSONEncoder().encode(value)
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

@Suite("Wire mapping")
struct WireMappingTests {
    @Test("Model -> wire -> JSON -> wire -> model round trip", arguments: [fullTask, minimalTask])
    func roundTrip(task: TaskItem) throws {
        let data = try JSONEncoder().encode(WireTask(task))
        let decoded = try JSONDecoder().decode(WireTask.self, from: data).model()
        #expect(decoded == task)
    }

    @Test("Wire names: snake_case, description, labels, ms timestamps, explicit nulls")
    func wireNames() throws {
        let json = try encode(WireTask(fullTask))
        #expect(json["description"] as? String == "Ask about **Tuesday**")
        #expect(json["notes"] == nil)
        #expect(json["labels"] as? [String] == ["label-a", "label-b"])
        #expect(json["completed_at"] as? Double == 1_765_200_000_123)
        #expect(json["deleted_at"] as? Double == 1_765_300_000_000)
        #expect(json["created_at"] as? Double == 1_765_000_000_001)
        #expect(json["project_id"] as? String == "project-1")
        #expect(json["section_id"] as? String == "section-1")
        #expect(json["parent_id"] as? String == "task-parent")
        #expect(json["sync_state"] == nil && json["syncState"] == nil)
        let due = try #require(json["due"] as? [String: Any])
        #expect(due["date"] as? String == "2026-12-09")
        #expect(due["time"] as? String == "08:15")
        #expect(due["tz"] as? String == "Europe/Berlin")

        let minimal = try encode(WireTask(minimalTask))
        #expect(minimal["due"] is NSNull)
        #expect(minimal["project_id"] is NSNull)
        #expect(minimal["completed_at"] is NSNull)
    }

    @Test("Decoding ignores unknown fields and tolerates missing ones")
    func lenientDecoding() throws {
        let json = #"""
            {"id":"x","future_field":{"a":[1,2,3]},"billable":true,"energy":"high","flow_mode":"new-mode",
             "priority":"urgent","labels":null,"position":null}
            """#
        let task = try JSONDecoder().decode(WireTask.self, from: Data(json.utf8)).model(syncState: .notSynced)
        #expect(task.id == "x")
        #expect(task.title == "")
        #expect(task.priority == TaskItem.defaultPriority)
        #expect(task.labelIDs == [])
        #expect(task.createdAt == Date(timeIntervalSince1970: 0))
        #expect(task.syncState == .notSynced)
        #expect(task.notes == nil)
    }

    @Test("Unknown priority values read as the default", arguments: [0, 5, 99, -1])
    func unknownPriority(value: Int) throws {
        let task = try JSONDecoder().decode(WireTask.self, from: Data(#"{"id":"x","priority":\#(value)}"#.utf8)).model()
        #expect(task.priority == TaskItem.defaultPriority)
    }

    @Test("Due variants decode: all-day, floating, zoned")
    func dueVariants() throws {
        func due(_ json: String) throws -> Due? {
            try JSONDecoder().decode(WireTask.self, from: Data(#"{"id":"x","due":\#(json)}"#.utf8)).due
        }
        #expect(try due(#"{"date":"2026-12-08"}"#) == .allDay(year: 2026, month: 12, day: 8))
        #expect(
            try due(#"{"date":"2026-12-08","time":"07:00"}"#)
                == .floating(CalendarDay(year: 2026, month: 12, day: 8), hour: 7))
        #expect(try due(#"{"date":"2026-12-08","time":"07:00","tz":"Asia/Tokyo"}"#)?.timeZoneIdentifier == "Asia/Tokyo")
        #expect(try due("null") == nil)
    }

    @Test("Wire timestamps are exact milliseconds")
    func milliseconds() {
        #expect(UnixMilliseconds.from(ms(1_765_000_000_999)) == 1_765_000_000_999)
        #expect(UnixMilliseconds.from(Date(timeIntervalSince1970: 1.0006)) == 1_001)
        #expect(UnixMilliseconds.date(1_500) == Date(timeIntervalSince1970: 1.5))
    }

    @Test("Create body: no id, description for notes, labels for label IDs")
    func newTask() throws {
        let json = try encode(NewTask(fullTask))
        #expect(json["id"] == nil)
        #expect(json["title"] as? String == "Call the plumber")
        #expect(json["description"] as? String == "Ask about **Tuesday**")
        #expect(json["labels"] as? [String] == ["label-a", "label-b"])
        #expect(json["priority"] as? Int == 1)
        #expect(json["project_id"] as? String == "project-1")
        #expect(json["position"] as? Double == 1_500.25)

        let draft = try encode(NewTask(TaskDraft(title: "  Buy milk  ")))
        #expect(Set(draft.keys) == ["title", "priority"])
        #expect(draft["title"] as? String == "Buy milk")
    }

    @Test("Patch: only changed fields; null clears; empty description removes the note")
    func patch() throws {
        #expect(TaskPatch().isEmpty)
        #expect(try encode(TaskPatch()).isEmpty)
        let changes = TaskChanges(
            title: FieldChange(old: "a", new: "b"), notes: FieldChange(old: "n", new: nil),
            due: FieldChange(old: .allDay(year: 2026, month: 1, day: 1), new: nil),
            priority: FieldChange(old: 4, new: 2),
            labelIDs: FieldChange(old: [], new: ["l"]), position: FieldChange(old: 1, new: 2))
        let json = try encode(TaskPatch(changes))
        #expect(json["title"] as? String == "b")
        #expect(json["description"] as? String == "")
        #expect(json["due"] is NSNull)
        #expect(json["priority"] as? Int == 2)
        #expect(json["labels"] as? [String] == ["l"])
        #expect(json["position"] as? Double == 2)
        #expect(json["completed_at"] == nil)

        let move = try encode(TaskPatch(projectID: .set("p2"), sectionID: .clear, parentID: PatchField(nil)))
        #expect(move["project_id"] as? String == "p2")
        #expect(move["section_id"] is NSNull)
        #expect(move["parent_id"] is NSNull)
        #expect(move.count == 3)

        let reopen = try encode(TaskPatch(completedAt: .clear))
        #expect(reopen["completed_at"] is NSNull)
    }

    @Test("Projects: snake_case, unknown fields ignored, round trip")
    func projects() throws {
        let json =
            #"{"id":"p","name":"Errands","position":3.5,"parent_id":"root","status":"maintenance","aisles":true}"#
        let wire = try JSONDecoder().decode(WireProject.self, from: Data(json.utf8))
        let project = Project(id: "p", name: "Errands", position: 3.5, parentID: "root")
        #expect(wire.model == project)
        let again = try JSONDecoder().decode(WireProject.self, from: try JSONEncoder().encode(WireProject(project)))
        #expect(again.model == project)
    }

    @Test("Projects: the colour is passed through as sent; a missing or non-string colour is nil")
    func projectColour() throws {
        func decode(_ json: String) throws -> Project {
            try JSONDecoder().decode(WireProject.self, from: Data(json.utf8)).model
        }
        #expect(try decode(##"{"id":"p","name":"A","color":"#1c7ed6"}"##).color == "#1c7ed6")
        #expect(try decode(#"{"id":"p","name":"A","color":"charcoal"}"#).color == "charcoal")
        #expect(try decode(#"{"id":"p","name":"A","color":""}"#).color == "")
        #expect(try decode(#"{"id":"p","name":"A"}"#).color == nil)
        #expect(try decode(#"{"id":"p","name":"A","color":null}"#).color == nil)
        #expect(try decode(#"{"id":"p","name":"A","color":42}"#) == Project(id: "p", name: "A"))

        let project = Project(id: "p", name: "A", position: 1, color: "#E8590C")
        let encoded = try JSONEncoder().encode(WireProject(project))
        let object = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(object["color"] as? String == "#E8590C")
        #expect(try JSONDecoder().decode(WireProject.self, from: encoded).model == project)
        let plain = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(WireProject(Project(id: "p", name: "A"))))
                as? [String: Any])
        #expect(plain["color"] == nil)
    }

    @Test("Sync envelope: op values stay any JSON; unknown fields ignored")
    func syncEnvelope() throws {
        let json = #"""
            {"applied":0,"duplicates":1,"cursor":158,"hasMore":true,"serverTime":1765000001000,"generation":"4f1c",
             "ops":[{"id":"o1","entity":"task","entityId":"t","field":"due","value":{"date":"2026-12-08","time":null},
                     "ts":1765000000123,"device":"dev-1","actor":"u","seq":158},
                    {"id":"o2","entity":"future_entity","entityId":"e","field":"x","value":[1,true,"s",null],"ts":1,"device":"d"}],
             "rejected":[{"id":"o3","reason":"brand_new_reason"}],"purged":[{"entity":"task","entityId":"gone"}],
             "memberships":[],"workspaces":[],"backfillSeq":0,"trashRetentionDays":30,"something_new":1}
            """#
        let response = try JSONDecoder().decode(SyncResponse.self, from: Data(json.utf8))
        #expect(response.cursor == 158)
        #expect(response.hasMore)
        #expect(response.ops.count == 2)
        #expect(response.ops[0].value == .object(["date": .string("2026-12-08"), "time": .null]))
        #expect(response.ops[1].value == .array([.number(1), .bool(true), .string("s"), .null]))
        #expect(response.rejected.first?.reason == "brand_new_reason")
        #expect(response.purged == [SyncResponse.Purge(entity: "task", entityId: "gone")])

        let request = SyncRequest(
            device: "dev-1", cursor: 140, ops: [response.ops[0]], features: ["clock_skew", "invalid_ops"], tzOffset: 60)
        let encoded = try encode(request)
        #expect(encoded["cursor"] as? Int == 140)
        #expect(encoded["tzOffset"] as? Int == 60)
        #expect((encoded["ops"] as? [[String: Any]])?.first?["entityId"] as? String == "t")
    }
}
