import Foundation
import OpenTodoModel
import Testing

/// Deleting a shared project and moving a task across sharing scopes (issue #334): the
/// planner writes exactly the ops of the web app at v1.15.0 (web/src/lib/ops.ts,
/// `deleteProject`, `copyTasks`, `copyNoteChange`, `planProjectChange`), in its order.
@Suite("Copies across sharing scopes")
struct ScopeCopyTests {
    private static let now = Date(timeIntervalSince1970: 1_773_223_200)
    private static let nowMillis = "1773223200000"

    private static let team = Team(
        me: "u-me",
        memberships: [
            ProjectMembership(
                projectID: "shared", role: .owner, ownerID: "u-me",
                members: [ProjectMember(id: "u-me", name: "Robin"), ProjectMember(id: "u-alex", name: "Alex")]),
            ProjectMembership(
                projectID: "team", role: .editor, ownerID: "u-alex",
                members: [ProjectMember(id: "u-me", name: "Robin"), ProjectMember(id: "u-alex", name: "Alex")]),
            ProjectMembership(projectID: "viewed", role: .viewer, ownerID: "u-alex"),
        ])

    private static let projects = [
        Project(id: "shared", name: "Shared", position: 1, workspaceID: "ws-1"),
        Project(id: "sub", name: "Sub", position: 2, parentID: "shared"),
        Project(id: "team", name: "Team", position: 3),
        Project(id: "viewed", name: "Viewed", position: 4),
        Project(id: "home", name: "Home", position: 5),
    ]

    /// A stored record from wire JSON per field.
    private static func record(_ id: String, _ fields: [String: String]) -> EntityRecord {
        EntityRecord(id: id, fields: fields.mapValues { Data($0.utf8) })
    }

    /// Each write as `entity id field = json`.
    private static func lines(_ writes: [FieldWrite]) -> [String] {
        writes.map { "\($0.entity) \($0.id) \($0.field) = \(json($0.value))" }
    }

    private static func json(_ value: FieldValue) -> String {
        switch value {
        case .null: "null"
        case let .bool(bool): bool ? "true" : "false"
        case let .milliseconds(milliseconds): "\(milliseconds)"
        case let .number(number): number == number.rounded() ? "\(Int64(number))" : "\(number)"
        case let .string(string): "\"\(string)\""
        case let .strings(strings): "[" + strings.map { "\"\($0)\"" }.joined(separator: ",") + "]"
        case let .json(data): String(decoding: data, as: UTF8.self)
        }
    }

    /// IDs `new1`, `new2`, … in the order the planner asks for them.
    private final class IDs: @unchecked Sendable {
        var count = 0
        func next() -> String {
            count += 1
            return "new\(count)"
        }
    }

    /// The tasks of the shared project: `a` open with a subtask `c`, `b` completed, `d`
    /// in the trash, and `x` in another project.
    private static let sharedTasks = [
        record(
            "a",
            [
                "title": "\"Paint\"", "priority": "2", "due": "\"2026-03-12\"", "labels": "[\"red\"]",
                "notes_doc": "\"\"", "energy": "\"\"", "origin": "{\"kind\":\"mail\"}", "assignee_id": "\"u-me\"",
                "position": "1000", "created_at": "1700000000000", "project_id": "\"shared\"",
                "section_id": "\"doing\"", "fields.budget": "\"40\"", "blocked_by": "[\"c\"]",
            ]),
        record(
            "b",
            [
                "title": "\"Done\"", "completed_at": "1700000005000", "completed_by": "\"u-alex\"",
                "project_id": "\"shared\"", "created_at": "1700000001000",
            ]),
        record(
            "c",
            [
                "title": "\"Buy brushes\"", "assignee_id": "\"u-alex\"", "parent_id": "\"a\"",
                "day_part": "\"morning\"",
                "sector": "\"deep\"", "project_id": "\"shared\"", "created_at": "1700000002000",
            ]),
        record("d", ["title": "\"Old\"", "project_id": "\"shared\"", "deleted_at": "1700000003000"]),
        record("x", ["title": "\"Elsewhere\"", "project_id": "\"home\""]),
    ]

    private static let sharedNotes = [
        record(
            "n1",
            [
                "title": "\"Colours\"", "notes_doc": "\"doc\"", "description": "\"Blue\"", "labels": "[]",
                "position": "5", "created_at": "0", "project_id": "\"shared\"", "workspace_id": "null",
            ]),
        record("n2", ["title": "\"Gone\"", "project_id": "\"shared\"", "deleted_at": "1"]),
        record("n3", ["title": "\"Other\"", "project_id": "\"home\""]),
    ]

    @Test("The owner's delete copies the open tasks to the Inbox, tombstones every task, copies each note, as upstream")
    func deleteSharedProject() throws {
        let snapshot = StructureSnapshot(
            projects: Self.projects, team: Self.team, taskRecords: Self.sharedTasks, noteRecords: Self.sharedNotes)
        let ids = IDs()
        let writes = try StructurePlanner.plan(.deleteProject("shared"), in: snapshot, now: Self.now, newID: ids.next)
        let now = Self.nowMillis
        #expect(
            Self.lines(writes) == [
                // copyTasks(open live tasks, null, assignable {me}): COPY_FIELDS order,
                // empty notes_doc, energy and sector, a null day_part and an unset
                // completed_by left out; custom field values last.
                "task new1 title = \"Paint\"", "task new1 description = \"\"", "task new1 priority = 2",
                "task new1 due = \"2026-03-12\"", "task new1 labels = [\"red\"]", "task new1 estimate_minutes = null",
                "task new1 deadline = null", "task new1 start = null", "task new1 evening = false",
                "task new1 span = false", "task new1 recurrence = null", "task new1 series_id = null",
                "task new1 assignee_id = \"u-me\"", "task new1 completed_at = null", "task new1 position = 1000",
                "task new1 created_at = 1700000000000", "task new1 origin = {\"kind\":\"mail\"}",
                "task new1 project_id = null", "task new1 parent_id = null", "task new1 deleted_at = null",
                "task new1 fields.budget = \"40\"",
                "task new2 title = \"Buy brushes\"", "task new2 description = \"\"", "task new2 priority = 4",
                "task new2 due = null", "task new2 labels = []", "task new2 estimate_minutes = null",
                "task new2 deadline = null", "task new2 start = null", "task new2 evening = false",
                "task new2 span = false", "task new2 day_part = \"morning\"", "task new2 sector = \"deep\"",
                "task new2 recurrence = null", "task new2 series_id = null",
                // Alex may not be assigned in the owner's Inbox.
                "task new2 assignee_id = null", "task new2 completed_at = null", "task new2 position = 0",
                "task new2 created_at = 1700000002000", "task new2 project_id = null",
                "task new2 parent_id = \"new1\"", "task new2 deleted_at = null",
                // Every live task's tombstone, completed ones included.
                "task a deleted_at = \(now)", "task b deleted_at = \(now)", "task c deleted_at = \(now)",
                // copyNoteChange(note, null, project.workspace_id), then the tombstone.
                "note new3 title = \"Colours\"", "note new3 notes_doc = \"doc\"", "note new3 description = \"Blue\"",
                "note new3 labels = []", "note new3 project_id = null", "note new3 workspace_id = \"ws-1\"",
                "note new3 position = 5", "note new3 created_at = \(now)", "note new3 deleted_at = null",
                "note n1 deleted_at = \(now)",
                // Then as for a personal project.
                "project sub parent_id = null", "project shared deleted_at = \(now)",
            ])
        // Undo: copies to the trash, originals back, last first.
        let inverse = StructurePlanner.inverse(of: writes, now: Self.now)
        #expect(Self.lines(inverse).first == "project shared deleted_at = null")
        #expect(Self.lines(inverse).contains("task a deleted_at = null"))
        #expect(Self.lines(inverse).contains("task new1 deleted_at = \(now)"))
        #expect(Self.lines(inverse).contains("note new3 deleted_at = \(now)"))
        #expect(Self.lines(inverse).contains("note n1 deleted_at = null"))
        // A completed task has no copy: no task is paired with a copy.
        #expect(StructurePlanner.taskCopies(in: writes).isEmpty)
        #expect(StructurePlanner.taskCopies(in: inverse).isEmpty)
    }

    @Test("Only the owner deletes a shared project; a personal one writes no task")
    func deleteRights() throws {
        let snapshot = StructureSnapshot(
            projects: Self.projects, team: Self.team, taskRecords: Self.sharedTasks, noteRecords: Self.sharedNotes)
        #expect(throws: StructureError.notAllowed) {
            try StructurePlanner.plan(.deleteProject("team"), in: snapshot, now: Self.now)
        }
        #expect(throws: StructureError.notAllowed) {
            try StructurePlanner.plan(.deleteProject("viewed"), in: snapshot, now: Self.now)
        }
        let personal = try StructurePlanner.plan(.deleteProject("home"), in: snapshot, now: Self.now)
        #expect(Self.lines(personal) == ["project home deleted_at = \(Self.nowMillis)"])
    }

    /// A personal task `p` with a subtask `q` and its subtask `r`, and `s` elsewhere.
    private static let personalTasks = [
        record(
            "p",
            [
                "title": "\"Plan\"", "assignee_id": "\"u-me\"", "project_id": "\"home\"", "section_id": "\"s1\"",
                "position": "7", "created_at": "1700000000000",
            ]),
        record("q", ["title": "\"Step\"", "parent_id": "\"p\"", "project_id": "\"home\"", "assignee_id": "\"u-sam\""]),
        record("r", ["title": "\"Detail\"", "parent_id": "\"q\"", "project_id": "\"home\""]),
    ]

    @Test("A move across scopes copies the subtree into the destination and tombstones the originals")
    func moveAcrossScopes() throws {
        let snapshot = StructureSnapshot(
            projects: Self.projects, team: Self.team, taskRecords: Self.personalTasks,
            taskParents: ["q": "p", "r": "q", "s": "x"])
        let ids = IDs()
        let writes = try StructurePlanner.plan(
            .moveTaskAcrossScopes("p", to: TaskPlacement(projectID: "team", sectionID: "t1")), in: snapshot,
            now: Self.now, newID: ids.next)
        let lines = Self.lines(writes)
        let now = Self.nowMillis
        // The moved task: the placement's section after COPY_FIELDS, position now.
        #expect(lines.filter { $0.hasPrefix("task new1 ") } == [
            "task new1 title = \"Plan\"", "task new1 description = \"\"", "task new1 priority = 4",
            "task new1 due = null", "task new1 labels = []", "task new1 estimate_minutes = null",
            "task new1 deadline = null", "task new1 start = null", "task new1 evening = false",
            "task new1 span = false", "task new1 recurrence = null", "task new1 series_id = null",
            "task new1 assignee_id = \"u-me\"", "task new1 completed_at = null", "task new1 position = \(now)",
            "task new1 created_at = 1700000000000", "task new1 section_id = \"t1\"",
            "task new1 project_id = \"team\"", "task new1 parent_id = null", "task new1 deleted_at = null",
        ])
        // Sam is not a member of the destination; the subtree keeps its links.
        #expect(lines.contains("task new2 assignee_id = null"))
        #expect(lines.contains("task new2 parent_id = \"new1\""))
        #expect(lines.contains("task new3 parent_id = \"new2\""))
        #expect(lines.contains("task new2 position = 0"))
        #expect(!lines.contains { $0.hasPrefix("task new3 assignee_id") }, "no assignee, no op")
        #expect(Array(lines.suffix(3)) == [
            "task p deleted_at = \(now)", "task q deleted_at = \(now)", "task r deleted_at = \(now)",
        ])
        #expect(ids.count == 3)
        // The task detail follows the copy (``Repository/replacement(of:)``).
        #expect(StructurePlanner.taskCopies(in: writes) == ["p": "new1", "q": "new2", "r": "new3"])
    }

    @Test("Out of a shared project into the Inbox: only the user stays assigned; the workspace is kept")
    func moveToInbox() throws {
        let task = Self.record(
            "t", ["title": "\"Shared\"", "project_id": "\"team\"", "assignee_id": "\"u-alex\"", "position": "3"])
        let snapshot = StructureSnapshot(projects: Self.projects, team: Self.team, taskRecords: [task])
        let ids = IDs()
        var placement = TaskPlacement(projectID: nil)
        placement.workspace = WorkspaceAssignment("ws-2")
        let writes = try StructurePlanner.plan(
            .moveTaskAcrossScopes("t", to: placement), in: snapshot, now: Self.now, newID: ids.next)
        let lines = Self.lines(writes)
        #expect(lines.contains("task new1 assignee_id = null"))
        #expect(lines.contains("task new1 workspace_id = \"ws-2\""))
        #expect(lines.contains("task new1 project_id = null"))
        #expect(lines.last == "task t deleted_at = \(Self.nowMillis)")
    }

    @Test("No copy within one scope, from or into a viewer's project, or of a task that is gone")
    func moveRefusals() {
        let tasks = Self.personalTasks + [
            Self.record("v", ["title": "\"Viewed\"", "project_id": "\"viewed\""]),
            Self.record("e", ["title": "\"enc:v1:AAAA\"", "project_id": "\"home\""]),
            Self.record("f", ["title": "\"Plain\"", "parent_id": "\"e2\"", "project_id": "\"home\""]),
            Self.record("e2", ["title": "\"Parent\"", "notes_doc": "\"enc:v1:BBBB\"", "project_id": "\"home\""]),
        ]
        let snapshot = StructureSnapshot(projects: Self.projects, team: Self.team, taskRecords: tasks)
        func plan(_ id: TaskID, _ project: ProjectID?) throws(StructureError) -> [FieldWrite] {
            try StructurePlanner.plan(
                .moveTaskAcrossScopes(id, to: TaskPlacement(projectID: project)), in: snapshot, now: Self.now)
        }
        #expect(throws: StructureError.cannotMoveTask) { try plan("p", nil) }
        #expect(throws: StructureError.notAllowed) { try plan("p", "viewed") }
        #expect(throws: StructureError.notAllowed) { try plan("v", nil) }
        #expect(throws: StructureError.notFound) { try plan("gone", "team") }
        #expect(throws: StructureError.notFound) { try plan("p", "unknown") }
        // Shared projects are never encrypted: no ciphertext goes into one.
        #expect(throws: StructureError.cannotMoveTask) { try plan("e", "team") }
        #expect(throws: StructureError.cannotMoveTask) { try plan("e2", "team") }
        #expect((try? plan("f", "team")) != nil, "a plain subtask moves on its own")
    }

    @Test("descendants walks children by ID, depth first from the end, each once")
    func descendants() {
        let parents = ["b": "a", "c": "a", "d": "b", "e": "c", "a": "e"]
        #expect(StructurePlanner.descendants(of: "a", parents: parents) == ["b", "c", "e", "d"])
        #expect(StructurePlanner.descendants(of: "z", parents: parents).isEmpty)
    }
}
