import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// Managing projects, sections and labels on ``LiveRepository`` (issue #320): each change
/// writes exactly the ops the OpenTodo web app writes (upstream web/src/lib v1.15.0), in
/// one batch, offline too, and undo writes the previous values back.
@Suite("LiveRepository: projects, sections and labels")
struct LiveStructureTests {
    private static let projects = [
        Project(id: "home", name: "Home", position: 1_000),
        Project(id: "work", name: "Work", position: 2_000, color: "#3b82f6"),
        Project(id: "report", name: "Report", position: 3_000, parentID: "work"),
    ]
    private static let sections = [
        ProjectSection(id: "doing", name: "Doing", projectID: "work", position: 1_000),
        ProjectSection(id: "done", name: "Done", projectID: "work", position: 2_000),
    ]
    private static let labels = [
        TaskLabel(id: "red", name: "urgent", color: "#ef4444", position: 1),
        TaskLabel(id: "orange", name: "errand", color: "#f97316", position: 2),
    ]

    private static func tasks(_ now: Date) -> [TaskItem] {
        [
            TaskItem(id: "open", title: "Open", labelIDs: ["red", "orange"], projectID: "work", sectionID: "doing", createdAt: now),
            TaskItem(
                id: "closed", title: "Closed", labelIDs: ["red"], completedAt: now, projectID: "work",
                sectionID: "doing", createdAt: now),
            TaskItem(id: "other", title: "Other", projectID: "work", sectionID: "done", createdAt: now),
        ]
    }

    /// A repository whose rows came from the server, as in the app: every field has a
    /// register (written by another device at clock 1).
    private func harness(_ kind: StoreKind, extraProjects: [Project] = []) async throws -> Harness {
        let h = try await Harness(kind)
        let server = h.server
        for project in Self.projects + extraProjects {
            let id = project.id.rawValue
            server.write("project", id, "name", .string(project.name), ts: 1)
            server.write("project", id, "position", .number(project.position), ts: 1)
            server.write("project", id, "parent_id", project.parentID.map { .string($0.rawValue) } ?? .null, ts: 1)
            if let color = project.color { server.write("project", id, "color", .string(color), ts: 1) }
        }
        for section in Self.sections {
            let id = section.id.rawValue
            server.write("section", id, "name", .string(section.name), ts: 1)
            server.write("section", id, "project_id", .string(section.projectID.rawValue), ts: 1)
            server.write("section", id, "position", .number(section.position), ts: 1)
        }
        for label in Self.labels {
            let id = label.id.rawValue
            server.write("label", id, "name", .string(label.name), ts: 1)
            server.write("label", id, "color", .string(label.color ?? ""), ts: 1)
            server.write("label", id, "position", .number(label.position), ts: 1)
        }
        for task in Self.tasks(Fixtures.referenceDate) { server.seed(task) }
        await h.repository.refresh()
        return h
    }

    @Test("A stale create or reopen cannot write into an archived project or removed section", arguments: StoreKind.allCases)
    func staleTarget(kind: StoreKind) async throws {
        let h = try await harness(kind)
        let closed = try #require(try await h.task("closed"))
        let reopen = try #require(Command.uncomplete(closed))
        var newTask = TaskItem(id: "new", title: "Draft", projectID: "work", sectionID: "doing", createdAt: h.clock.now)
        try await h.repository.perform(StructureCommand(.deleteSection("doing")))
        let afterDelete = try await outbox(h)
        await #expect(throws: CommandError.unsupported("new", .readOnlyProject)) {
            try await h.repository.perform(.create(id: .generate(), task: newTask))
        }
        #expect(try await outbox(h) == afterDelete)
        try await h.repository.perform(StructureCommand(.archiveProject("work")))
        newTask.sectionID = nil
        let afterArchive = try await outbox(h)
        await #expect(throws: CommandError.unsupported("new", .readOnlyProject)) {
            try await h.repository.perform(.create(id: .generate(), task: newTask))
        }
        await #expect(throws: CommandError.unsupported("closed", .readOnlyProject)) {
            try await h.repository.perform(reopen)
        }
        #expect(try await outbox(h) == afterArchive)
        #expect(try await h.task("new") == nil)
        #expect(try await h.task("closed")?.isCompleted == true)
    }

    private func milliseconds(_ date: Date) -> Double { (date.timeIntervalSince1970 * 1_000).rounded() }

    /// The outbox as `entity id field = value`, in order.
    private func outbox(_ h: Harness) async throws -> [String] {
        try await h.outbox().map { op in
            "\(op.entity.kind.rawValue) \(op.entity.id) \(op.field) = \(String(decoding: op.value, as: UTF8.self))"
        }
    }

    @Test("A new project writes the web app's fields, last among its siblings, and syncs", arguments: StoreKind.allCases)
    func createsProject(kind: StoreKind) async throws {
        let h = try await harness(kind)
        let now = milliseconds(h.clock.now)
        try await h.repository.perform(
            StructureCommand(.createProject("garden", name: "  Garden ", color: "#22c55e", parentID: nil, workspaceID: nil)))
        let ops = try await h.outbox()
        #expect(ops.map(\.field) == ["name", "color", "position", "archived", "parent_id", "created_at", "deleted_at"])
        #expect(Set(ops.compactMap(\.commandID)).count == 1, "One command")
        #expect(jsonValue(ops[0].value) == .string("Garden"))
        #expect(jsonValue(ops[2].value) == .number(now), "Now is later than every sibling")
        #expect(jsonValue(ops[3].value) == .bool(false))
        #expect(jsonValue(ops[4].value) == .null)
        #expect(jsonValue(ops[6].value) == .null)
        let listed = try #require(await firstValue(from: h.repository.projects()) { $0.contains { $0.id == "garden" } })
        #expect(listed.first { $0.id == "garden" }?.color == "#22c55e")

        await h.repository.flush()
        #expect(h.server.entity("project", "garden")?["name"] == .string("Garden"))
        #expect(try await h.outbox().isEmpty)
    }

    @Test("A sub-project goes after its last sibling when that is later than now", arguments: StoreKind.allCases)
    func createsSubProject(kind: StoreKind) async throws {
        let late = Project(id: "late", name: "Late", position: 9e15, parentID: "work")
        let h = try await harness(kind, extraProjects: [late])
        try await h.repository.perform(
            StructureCommand(.createProject("draft", name: "Draft", color: "#ef4444", parentID: "work", workspaceID: "ws")))
        let ops = try await h.outbox()
        #expect(jsonValue(ops[2].value) == .number(9e15 + 1))
        #expect(jsonValue(ops[4].value) == .string("work"))
        #expect(!ops.contains { $0.field == "workspace_id" }, "A sub-project follows its parent's workspace")
    }

    @Test("Rename and recolour write one op per changed field; undo writes the old values", arguments: StoreKind.allCases)
    func editsProject(kind: StoreKind) async throws {
        let h = try await harness(kind)
        let id = try await h.repository.perform(
            StructureCommand(.editProject("work", name: "Work", color: "#ef4444")))
        #expect(try await outbox(h) == [##"project work color = "#ef4444""##])
        try await h.repository.undo(id)
        #expect(try await outbox(h).last == ##"project work color = "#3b82f6""##)
        let projects = try #require(await firstValue(from: h.repository.projects()))
        #expect(projects.first { $0.id == "work" }?.color == "#3b82f6")
        await #expect(throws: StructureError.emptyName) {
            try await h.repository.perform(StructureCommand(.editProject("work", name: "  ", color: nil)))
        }
    }

    @Test("Delete moves the sub-projects up, then tombstones the project; tasks stay; undo restores", arguments: StoreKind.allCases)
    func deletesProject(kind: StoreKind) async throws {
        let h = try await harness(kind)
        let id = try await h.repository.perform(StructureCommand(.deleteProject("work")))
        let ops = try await outbox(h)
        #expect(ops.count == 2)
        #expect(ops.first == "project report parent_id = null")
        #expect(ops.last?.hasPrefix("project work deleted_at = ") == true)
        #expect(!ops.contains { $0.hasPrefix("task") }, "Tasks keep their project_id and are hidden")
        let projects = try #require(await firstValue(from: h.repository.projects()) { !$0.contains { $0.id == "work" } })
        #expect(projects.first { $0.id == "report" }?.parentID == nil)
        #expect(try await firstValue(from: h.repository.project("work")) == [])

        try await h.repository.undo(id)
        #expect(try await outbox(h).suffix(2) == ["project work deleted_at = null", #"project report parent_id = "work""#])
        let back = try #require(await firstValue(from: h.repository.projects()) { $0.contains { $0.id == "work" } })
        #expect(back.first { $0.id == "report" }?.parentID == "work")
    }

    @Test("A move writes the midpoint or an edge position; at the edge nothing is written", arguments: StoreKind.allCases)
    func movesProject(kind: StoreKind) async throws {
        let h = try await harness(kind)
        try await h.repository.perform(StructureCommand(.moveProject("home", .down)))
        #expect(try await outbox(h) == ["project home position = 3000"])
        await #expect(throws: StructureError.cannotMove) {
            try await h.repository.perform(StructureCommand(.moveProject("report", .up)))
        }
    }

    @Test("Sections: create at the end, rename, delete clears its open tasks only, reorder, undo", arguments: StoreKind.allCases)
    func managesSections(kind: StoreKind) async throws {
        let h = try await harness(kind)
        try await h.repository.perform(StructureCommand(.createSection("later", projectID: "work", name: "Later")))
        let created = try await outbox(h)
        #expect(created.prefix(3) == [#"section later name = "Later""#, #"section later project_id = "work""#,
                                      "section later position = 3000"])
        #expect(created.map { $0.split(separator: " ")[2] } == ["name", "project_id", "position", "created_at", "deleted_at"])

        try await h.repository.perform(StructureCommand(.renameSection("done", name: "Finished")))
        #expect(try await outbox(h).last == #"section done name = "Finished""#)

        let delete = try await h.repository.perform(StructureCommand(.deleteSection("doing")))
        let deleted = try await outbox(h).suffix(2)
        #expect(deleted.first?.hasPrefix("section doing deleted_at = ") == true)
        #expect(deleted.last == "task open section_id = null", "The completed task keeps its section")
        #expect(try await h.task("open")?.sectionID == nil)
        #expect(try await h.task("closed")?.sectionID == "doing")
        let sections = try #require(await firstValue(from: h.repository.sections("work")))
        #expect(sections.map(\.id) == ["done", "later"])

        try await h.repository.undo(delete)
        #expect(try await outbox(h).suffix(2) == [#"task open section_id = "doing""#, "section doing deleted_at = null"])
        #expect(try await h.task("open")?.sectionID == "doing")

        try await h.repository.perform(StructureCommand(.moveSection("later", .top)))
        #expect(try await outbox(h).last == "section later position = 0")
    }

    @Test("Labels: a new one takes the first unused colour; names are unique; delete rewrites carriers first",
          arguments: StoreKind.allCases)
    func managesLabels(kind: StoreKind) async throws {
        let h = try await harness(kind)
        let now = milliseconds(h.clock.now)
        try await h.repository.perform(StructureCommand(.createLabel("calls", name: "calls", color: nil, workspaceID: nil)))
        #expect(try await outbox(h) == [
            #"label calls name = "calls""#, ##"label calls color = "#eab308""##,
            "label calls position = \(Int64(now))", "label calls created_at = \(Int64(now))", "label calls deleted_at = null",
        ])
        await #expect(throws: StructureError.labelExists("red")) {
            try await h.repository.perform(StructureCommand(.createLabel("again", name: "URGENT ", color: nil, workspaceID: nil)))
        }

        let delete = try await h.repository.perform(StructureCommand(.deleteLabel("red")))
        let ops = try await outbox(h).suffix(3)
        #expect(Array(ops.prefix(2)) == [#"task closed labels = []"#, #"task open labels = ["orange"]"#])
        #expect(ops.last?.hasPrefix("label red deleted_at = ") == true)
        #expect(try await h.task("open")?.labelIDs == ["orange"])

        try await h.repository.undo(delete)
        #expect(try await h.task("open")?.labelIDs == ["red", "orange"])
        let labels = try #require(await firstValue(from: h.repository.labels()) { $0.contains { $0.id == "red" } })
        #expect(labels.map(\.id).prefix(2) == ["red", "orange"])
    }

    @Test("Works offline: the change applies at once and goes out once the server is back", arguments: StoreKind.allCases)
    func worksOffline(kind: StoreKind) async throws {
        let h = try await harness(kind)
        h.server.update { $0.network = .offline }
        try await h.repository.perform(StructureCommand(.renameSection("done", name: "Finished")))
        await h.repository.flush()
        #expect(try #require(await firstValue(from: h.repository.sections("work"))).last?.name == "Finished")
        #expect(h.server.entity("section", "done")?["name"] == .string("Done"), "Nothing reached the server")
        h.server.update { $0.network = .up }
        await h.repository.retryFailed()
        await h.repository.flush()
        #expect(h.server.entity("section", "done")?["name"] == .string("Finished"))
    }

    @Test("Archive writes `archived` on the project and its sub-projects only; restore on the one; undo takes back both",
          arguments: StoreKind.allCases)
    func archivesProject(kind: StoreKind) async throws {
        let h = try await harness(kind)
        let before = try await h.task("open")
        let id = try await h.repository.perform(StructureCommand(.archiveProject("work")))
        #expect(try await outbox(h) == ["project work archived = true", "project report archived = true"])
        #expect(Set(try await h.outbox().compactMap(\.commandID)).count == 1, "One command")
        let archived = try #require(await firstValue(from: h.repository.projects()) { $0.contains(where: \.isArchived) })
        #expect(archived.filter(\.isArchived).map(\.id).sorted() == ["report", "work"])
        #expect(archived.first { $0.id == "report" }?.parentID == "work", "The tree stays")
        #expect(try await h.task("open") == before, "Tasks are kept as they are")

        try await h.repository.perform(StructureCommand(.unarchiveProject("work")))
        #expect(try await outbox(h).last == "project work archived = false")
        let restored = try #require(
            await firstValue(from: h.repository.projects()) { $0.first { $0.id == "work" }?.isArchived == false })
        #expect(restored.filter(\.isArchived).map(\.id) == ["report"], "Restoring does not cascade")

        try await h.repository.undo(id)
        #expect(try await outbox(h).suffix(2) == ["project report archived = false", "project work archived = false"])
        let back = try #require(await firstValue(from: h.repository.projects()) { !$0.contains(where: \.isArchived) })
        #expect(back.count == 3)
    }

    @Test("Archiving and restoring work offline and reach the server once it is back", arguments: StoreKind.allCases)
    func archivesOffline(kind: StoreKind) async throws {
        let h = try await harness(kind)
        h.server.update { $0.network = .offline }
        try await h.repository.perform(StructureCommand(.archiveProject("work")))
        try await h.repository.perform(StructureCommand(.unarchiveProject("report")))
        await h.repository.flush()
        let local = try #require(await firstValue(from: h.repository.projects()))
        #expect(local.filter(\.isArchived).map(\.id) == ["work"])
        #expect(h.server.entity("project", "work")?["archived"] == nil, "Nothing reached the server")

        h.server.update { $0.network = .up }
        await h.repository.retryFailed()
        await h.repository.flush()
        #expect(h.server.entity("project", "work")?["archived"] == .bool(true))
        #expect(h.server.entity("project", "report")?["archived"] == .bool(false))
        #expect(h.server.entity("project", "work")?["deleted_at"] == nil, "Never deleted")
        #expect(try await h.outbox().isEmpty)
    }

    @Test("An editor neither archives nor restores a shared project; an admin does both", arguments: StoreKind.allCases)
    func archiveRoles(kind: StoreKind) async throws {
        let h = try await harness(kind)
        h.server.write("project", "home", "archived", .bool(true), ts: 1)
        func setRole(_ role: String) async {
            h.server.update {
                $0.memberships = ["work", "home"].map {
                    .object(["projectId": .string($0), "role": .string(role)])
                }
            }
            await h.repository.refresh()
        }
        await setRole("editor")
        for intent in [StructureIntent.archiveProject("work"), .unarchiveProject("home")] {
            await #expect(throws: StructureError.notAllowed) {
                try await h.repository.perform(StructureCommand(intent))
            }
        }
        #expect(try await h.outbox().isEmpty)

        await setRole("admin")
        try await h.repository.perform(StructureCommand(.archiveProject("work")))
        try await h.repository.perform(StructureCommand(.unarchiveProject("home")))
        let projects = try #require(
            await firstValue(from: h.repository.projects()) { $0.first { $0.id == "home" }?.isArchived == false })
        #expect(projects.first { $0.id == "work" }?.isArchived == true)
    }

    @Test("A viewer cannot manage a shared project; roles come from the stored memberships",
          arguments: StoreKind.allCases)
    func rolesFromMemberships(kind: StoreKind) async throws {
        let h = try await harness(kind)
        h.server.update {
            $0.memberships = [
                .object(["projectId": .string("work"), "role": .string("viewer")]),
                .object(["projectId": .string("home"), "role": .string("editor")]),
            ]
        }
        await h.repository.refresh()
        // One source of membership data (issue #334): the team the exchange stored.
        let team = try #require(await firstValue(from: h.repository.team()) { !$0.memberships.isEmpty })
        #expect(ProjectRights("work", in: team).canEditSections == false)
        #expect(ProjectRights("home", in: team).canEditSections == true)

        await #expect(throws: StructureError.notAllowed) {
            try await h.repository.perform(StructureCommand(.editProject("work", name: "Mine", color: nil)))
        }
        await #expect(throws: StructureError.notAllowed) {
            try await h.repository.perform(StructureCommand(.createSection("x", projectID: "work", name: "X")))
        }
        await #expect(throws: StructureError.notAllowed, "only the owner deletes a shared project") {
            try await h.repository.perform(StructureCommand(.deleteProject("home")))
        }
        #expect(try await h.outbox().isEmpty)
    }

    @Test("The owner deletes a shared project as the web app: copies in the Inbox, tombstones, note copies",
          arguments: StoreKind.allCases)
    func deletesSharedProject(kind: StoreKind) async throws {
        let h = try await Harness(kind, userID: "u-me")
        let server = h.server
        server.write("project", "shared", "name", .string("Shared"), ts: 1)
        server.write("project", "shared", "workspace_id", .string("ws-1"), ts: 1)
        server.update {
            $0.memberships = [
                .object([
                    "projectId": .string("shared"), "role": .string("owner"), "ownerId": .string("u-me"),
                    "members": .array([
                        .object(["userId": .string("u-me"), "name": .string("Robin"), "role": .string("owner")]),
                        .object(["userId": .string("u-alex"), "name": .string("Alex"), "role": .string("editor")]),
                    ]),
                ])
            ]
        }
        let created = Fixtures.referenceDate
        server.seed(TaskItem(id: "a", title: "Paint", priority: 2, projectID: "shared", createdAt: created))
        server.write("a", "assignee_id", .string("u-alex"), ts: 1)
        server.seed(TaskItem(id: "b", title: "Done", completedAt: created, projectID: "shared", createdAt: created))
        server.write("note", "n1", "title", .string("Colours"), ts: 1)
        server.write("note", "n1", "description", .string("Blue"), ts: 1)
        server.write("note", "n1", "project_id", .string("shared"), ts: 1)
        server.write("note", "n1", "created_at", .number(1_700_000_000_000), ts: 1)
        await h.repository.refresh()
        #expect(await firstValue(from: h.repository.team()) { $0.isShared("shared") } != nil)
        // A change not sent yet counts: the copy has the title the user sees.
        let stored = try #require(try await h.task("a"))
        let title = TaskChanges(title: .init(old: stored.title, new: "Paint walls"))
        try await h.repository.perform(.update(id: .generate(), taskID: "a", changes: title))

        let id = try await h.repository.perform(StructureCommand(.deleteProject("shared")))
        let ops = try await h.outbox().filter { $0.commandID == id }
        let copyID = try #require(ops.first?.entity.id)
        #expect(copyID != "a")
        #expect(ops.prefix(while: { $0.entity.id == copyID }).map(\.field) == [
            "title", "description", "priority", "due", "labels", "estimate_minutes", "deadline", "start", "evening",
            "span", "recurrence", "series_id", "assignee_id", "completed_at", "position", "created_at", "project_id",
            "parent_id", "deleted_at",
        ])
        func value(_ entity: String, _ field: String) -> String? {
            ops.first { $0.entity.id == entity && $0.field == field }.map { String(decoding: $0.value, as: UTF8.self) }
        }
        #expect(value(copyID, "title") == "\"Paint walls\"")
        #expect(value(copyID, "assignee_id") == "null", "Alex may not be assigned in the owner's Inbox")
        #expect(value(copyID, "project_id") == "null")
        let rest = ops.drop(while: { $0.entity.id == copyID }).map {
            "\($0.entity.kind.rawValue) \($0.entity.id) \($0.field)"
        }
        #expect(rest.prefix(2) == ["task a deleted_at", "task b deleted_at"])
        let noteCopy = try #require(ops.first { $0.entity.kind.rawValue == "note" }?.entity.id)
        #expect(Array(rest.dropFirst(2)) == [
            "note \(noteCopy) title", "note \(noteCopy) notes_doc", "note \(noteCopy) description",
            "note \(noteCopy) labels", "note \(noteCopy) project_id", "note \(noteCopy) workspace_id",
            "note \(noteCopy) position", "note \(noteCopy) created_at", "note \(noteCopy) deleted_at",
            "note n1 deleted_at", "project shared deleted_at",
        ])
        #expect(value(noteCopy, "workspace_id") == "\"ws-1\"")
        #expect(value(noteCopy, "description") == "\"Blue\"")
        #expect(value(noteCopy, "created_at") == "1700000000000")
        // On this device at once: the copy is in the Inbox, the project and its tasks are gone.
        #expect(try await h.task("a")?.isDeleted == true)
        let inbox = try #require(
            await firstValue(from: h.repository.inbox()) { $0.contains { $0.title == "Paint walls" } })
        #expect(inbox.first { $0.title == "Paint walls" }?.projectID == nil)

        await h.repository.flush()
        #expect(server.entity("project", "shared")?["deleted_at"] != nil)
        #expect(server.entity("note", noteCopy)?["title"] == .string("Colours"))
        #expect(server.entity("task", copyID)?["title"] == .string("Paint walls"))

        // Undo takes it back: the originals return, the copies go to the trash.
        _ = try await h.repository.undo(id)
        #expect(try await h.task("a")?.isDeleted == false)
        #expect(try await h.task("a")?.title == "Paint walls")
        await h.repository.flush()
        #expect(server.entity("task", copyID)?["deleted_at"].map { $0 != .null } == true)
        #expect(server.entity("note", "n1")?["deleted_at"] == .null)
    }

    @Test("A refused structure op leaves the outbox and the row takes the server's value", arguments: StoreKind.allCases)
    func refusalRestoresServerValue(kind: StoreKind) async throws {
        let h = try await harness(kind)
        h.server.write("section", "done", "name", .string("Done"), ts: 5)
        h.server.update { $0.refuse = { $0.entity == "section" ? "forbidden" : nil } }
        let id = try await h.repository.perform(StructureCommand(.renameSection("done", name: "Finished")))
        await h.repository.flush()
        #expect(try await h.outbox().isEmpty)
        #expect(try await h.repository.commandSyncStateSnapshot(id) == .rejected(reason: "forbidden"))
        #expect(try #require(await firstValue(from: h.repository.sections("work"))).last?.name == "Done")
    }

    // MARK: - Refused changes keep what was entered (issue #26)

    private static let structureKinds = ["project", "section", "label"]

    private static func membership(_ project: String, role: String) -> JSONValue {
        .object(["projectId": .string(project), "role": .string(role), "ownerId": .string("u-alex")])
    }

    @Test("A refused project, section and label edit keeps what was entered, shows the server's value and is sent once",
          arguments: StoreKind.allCases)
    func refusedEditsAreListed(kind: StoreKind) async throws {
        let h = try await harness(kind)
        h.server.update { $0.refuse = { Self.structureKinds.contains($0.entity) ? "forbidden" : nil } }
        let project = try await h.repository.perform(
            StructureCommand(.editProject("work", name: "Office", color: "#22c55e")))
        let section = try await h.repository.perform(StructureCommand(.renameSection("done", name: "Finished")))
        let label = try await h.repository.perform(StructureCommand(.editLabel("red", name: "now", color: nil)))
        // Another queued change, which the server accepts.
        let (task, _) = try await h.create("Water the plants")
        await h.repository.flush()

        let changes = await firstValue(from: h.repository.refusedStructureChanges()) { $0.count == 3 }
        #expect(changes == [
            RefusedStructureChange(
                id: project, kind: .project, entityID: "work", currentName: "Work", projectID: "work",
                reason: "forbidden", name: "Office", color: "#22c55e"),
            RefusedStructureChange(
                id: section, kind: .section, entityID: "done", currentName: "Done", projectID: "work",
                reason: "forbidden", name: "Finished"),
            RefusedStructureChange(
                id: label, kind: .label, entityID: "red", currentName: "urgent", reason: "forbidden", name: "now"),
        ])
        // The confirmed state is back, nothing waits to be sent, the other change is stored.
        #expect(try await h.outbox().isEmpty)
        #expect(try await h.repository.unsentChangeCount() == 0)
        #expect(try #require(await firstValue(from: h.repository.sections("work"))).last?.name == "Done")
        #expect(h.server.entity("project", "work")?["name"] == .string("Work"))
        #expect(h.server.task(task)?["title"] == .string("Water the plants"))

        // Later runs send none of the refused ops again.
        await h.repository.refresh()
        await h.repository.flush()
        let sent = h.server.syncCalls.flatMap(\.ops).filter { Self.structureKinds.contains($0.entity) }
        #expect(sent.map(\.field).sorted() == ["color", "name", "name", "name"])
        #expect(Set(sent.map(\.id)).count == 4)
    }

    @Test("A change refused after reconnecting is still listed by a repository opened later on the same store",
          arguments: StoreKind.allCases)
    func refusalAfterReconnect(kind: StoreKind) async throws {
        let h = try await harness(kind)
        h.server.update {
            $0.network = .offline
            $0.refuse = { $0.entity == "section" ? "forbidden" : nil }
        }
        let id = try await h.repository.perform(StructureCommand(.renameSection("done", name: "Finished")))
        let (task, _) = try await h.create("Queued offline")
        await h.repository.flush()
        #expect(await firstValue(from: h.repository.refusedStructureChanges()) == [])
        #expect(try await h.outbox().isEmpty == false)

        h.server.update { $0.network = .up }
        await h.repository.retryFailed()
        await h.repository.flush()
        #expect(try await h.outbox().isEmpty)
        #expect(h.server.task(task)?["title"] == .string("Queued offline"))

        // As after a restart: a new repository on the account's store.
        let later = LiveRepository(
            store: h.store, client: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }), dayChanges: .never, userID: nil)
        let listed = await firstValue(from: later.refusedStructureChanges()) { !$0.isEmpty }
        #expect(listed?.map(\.id) == [id])
        #expect(listed?.first?.name == "Finished")

        // Another account has its own store: nothing of this one shows there.
        let other = try await harness(kind)
        #expect(await firstValue(from: other.repository.refusedStructureChanges()) == [])
    }

    @Test("What was entered goes for good when the shared project leaves the account", arguments: StoreKind.allCases)
    func refusalGoesWithLostAccess(kind: StoreKind) async throws {
        let h = try await harness(kind, extraProjects: [Project(id: "shared", name: "Shared", position: 4_000)])
        h.server.write("section", "plan", "name", .string("Plan"), ts: 1)
        h.server.write("section", "plan", "project_id", .string("shared"), ts: 1)
        h.server.write("section", "plan", "position", .number(1_000), ts: 1)
        h.server.update { $0.memberships = [Self.membership("shared", role: "admin")] }
        await h.repository.refresh()
        #expect(await firstValue(from: h.repository.team()) { $0.isShared("shared") } != nil)

        h.server.update { $0.refuse = { Self.structureKinds.contains($0.entity) ? "forbidden" : nil } }
        _ = try await h.repository.perform(StructureCommand(.editProject("shared", name: "Ours", color: nil)))
        _ = try await h.repository.perform(StructureCommand(.renameSection("plan", name: "Roadmap")))
        await h.repository.flush()
        let listed = await firstValue(from: h.repository.refusedStructureChanges()) { $0.count == 2 }
        #expect(listed?.map(\.name) == ["Ours", "Roadmap"])

        // The account is no longer a member: the project is purged, and with it what was entered.
        h.server.update { $0.memberships = [] }
        await h.repository.refresh()
        #expect(await firstValue(from: h.repository.refusedStructureChanges()) { $0.isEmpty } == [])
        let stored = try await h.store.write { tx in try tx.syncMetadata("refused_structure_changes") }
        #expect(stored == nil, "Removed, not only hidden")
    }

    @Test("A refused new section is listed as new, and discarding the notice keeps the other changes",
          arguments: StoreKind.allCases)
    func refusedCreateAndDiscard(kind: StoreKind) async throws {
        let h = try await harness(kind)
        h.server.update { $0.refuse = { $0.entity == "section" ? "forbidden" : nil } }
        let id = try await h.repository.perform(StructureCommand(.createSection("later", projectID: "work", name: "Later")))
        await h.repository.flush()
        let change = try #require(await firstValue(from: h.repository.refusedStructureChanges()) { !$0.isEmpty }?.first)
        #expect(change.id == id)
        #expect(change.isNew)
        #expect(change.name == "Later")
        #expect(!change.canCorrect(with: .personal), "An item the server does not have is not edited")

        // A change queued in the meantime is not touched by discarding the notice.
        h.server.update { $0.network = .offline }
        let (task, _) = try await h.create("Still queued")
        await h.repository.dismissRefusedStructureChange(id)
        #expect(await firstValue(from: h.repository.refusedStructureChanges()) { $0.isEmpty } == [])
        let queued = try await h.outbox()
        #expect(!queued.isEmpty)
        #expect(queued.allSatisfy { $0.entity == .task(task) })
    }

    @Test("A refused deletion restores a section with no prior tombstone", arguments: StoreKind.allCases)
    func refusedDeletion(kind: StoreKind) async throws {
        let h = try await harness(kind)
        h.server.update { $0.refuse = { $0.entity == "section" ? "forbidden" : nil } }
        let id = try await h.repository.perform(StructureCommand(.deleteSection("done")))
        await h.repository.flush()
        let sections = try #require(await firstValue(from: h.repository.sections("work")))
        #expect(sections.contains { $0.id == "done" && $0.deletedAt == nil })
        let notices = await firstValue(from: h.repository.refusedStructureChanges())
        #expect(notices?.map(\.id) == [id])
        #expect(try await h.outbox().isEmpty)
    }

    @Test("Undoing a refused change sends nothing: the server already took it back", arguments: StoreKind.allCases)
    func undoAfterRefusal(kind: StoreKind) async throws {
        let h = try await harness(kind)
        h.server.update { $0.refuse = { $0.entity == "section" ? "forbidden" : nil } }
        let id = try await h.repository.perform(StructureCommand(.renameSection("done", name: "Finished")))
        await h.repository.flush()
        // Also once the notice and its entered value were discarded.
        await h.repository.dismissRefusedStructureChange(id)
        let stored = try await h.store.write { tx in try tx.syncMetadata("refused_structure_changes") }
        #expect(stored == nil)
        await #expect(throws: CommandError.alreadyUndone(id)) { _ = try await h.repository.undo(id) }
        #expect(try await h.outbox().isEmpty)

        // A change the server accepted is undone as before.
        h.server.update { $0.refuse = { _ in nil } }
        let accepted = try await h.repository.perform(StructureCommand(.renameSection("done", name: "Finished")))
        await h.repository.flush()
        _ = try await h.repository.undo(accepted)
        #expect(try await outbox(h) == ["section done name = \"Done\""])
    }
}

/// "Add to note" on ``LiveRepository`` (issue #321): one `appends.<id>` op, as upstream
/// docs/sync.md v1.15.0, "Mergeable documents", rule 5 defines it.
@Suite("LiveRepository: Add to note")
struct LiveNoteAppendTests {
    @Test("An append is one queued op; it shows as pending, then confirmed, and is gone once folded",
          arguments: StoreKind.allCases)
    func appends(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let (task, _) = try await h.create("Plan")
        h.server.update { $0.network = .offline }
        try await h.repository.appendToNote(task, text: "Bring the key", appendID: "a1")
        let op = try #require(try await h.outbox().last)
        #expect(op.field == "appends.a1")
        #expect(jsonValue(op.value) == .string("Bring the key"))
        let pending = await firstValue(from: h.repository.noteAppends(of: task)) { !$0.isEmpty }
        #expect(pending == [NoteAppend(id: "a1", text: "Bring the key", isPending: true)])

        h.server.update { $0.network = .up }
        await h.repository.retryFailed()
        await h.repository.flush()
        #expect(h.server.register("task", task.rawValue, "appends.a1")?.value == .string("Bring the key"))
        let confirmed = await firstValue(from: h.repository.noteAppends(of: task)) { $0.first?.isPending == false }
        #expect(confirmed?.map(\.text) == ["Bring the key"])

        h.server.write(task, "appends.a1", .string(""), ts: Int64(h.clock.now.timeIntervalSince1970 * 1_000) + 60_000)
        await h.repository.refresh()
        #expect(await firstValue(from: h.repository.noteAppends(of: task)) { $0.isEmpty } == [])
    }

    @Test("Blank text, an encrypted note and a viewer's task are refused before anything is queued",
          arguments: StoreKind.allCases)
    func refusals(kind: StoreKind) async throws {
        let now = Fixtures.referenceDate
        let h = try await Harness(
            kind,
            tasks: [
                TaskItem(id: "secret", title: "T", notes: "enc:v1:abc", createdAt: now),
                TaskItem(id: "shared", title: "S", projectID: "team", createdAt: now),
            ],
            projects: [Project(id: "team", name: "Team")])
        await #expect(throws: NoteAppendError.emptyText) {
            try await h.repository.appendToNote("shared", text: "  \n", appendID: "a1")
        }
        h.server.update { $0.memberships = [.object(["projectId": .string("team"), "role": .string("viewer")])] }
        await h.repository.refresh()
        await #expect(throws: NoteAppendError.notAllowed) {
            try await h.repository.appendToNote("shared", text: "Hi", appendID: "a2")
        }
        await #expect(throws: NoteAppendError.encrypted) {
            try await h.repository.appendToNote("secret", text: "Hi", appendID: "a3")
        }
        #expect(try await h.outbox().isEmpty)
    }
}
