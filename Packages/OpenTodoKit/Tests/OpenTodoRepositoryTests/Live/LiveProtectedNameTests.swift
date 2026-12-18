import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// The names of the structure that a project, section or label carries end-to-end encrypted
/// (issue #32) on ``LiveRepository``: no write of this client replaces one. The check runs in
/// the write transaction, so a change planned on a stale screen, a change made offline, and
/// an undo or redo after sync brought an encrypted name are refused alike, with nothing
/// queued and nothing stored. Ordinary names behave as before.
@Suite("LiveRepository: protected names")
struct LiveProtectedNameTests {
    static let sealed = "enc:v1:c2VhbGVk"
    /// A later format version, also unreadable here.
    static let resealed = "enc:v2:bmV3ZXI"

    /// The item of each kind: project "work", its section "doing", label "red".
    enum Item: String, CaseIterable, CustomTestStringConvertible, Sendable {
        case project, section, label

        var id: String {
            switch self {
            case .project: "work"
            case .section: "doing"
            case .label: "red"
            }
        }

        var plainName: String {
            switch self {
            case .project: "Work"
            case .section: "Doing"
            case .label: "urgent"
            }
        }

        /// The change that gives the item `name`.
        func rename(_ name: String) -> StructureIntent {
            switch self {
            case .project: .editProject("work", name: name, color: nil)
            case .section: .renameSection("doing", name: name)
            case .label: .editLabel("red", name: name, color: nil)
            }
        }

        var testDescription: String { rawValue }
    }

    static let cases = StoreKind.allCases.flatMap { kind in Item.allCases.map { (kind, $0) } }

    /// A repository whose items came from the server, as in the app; `names` replaces the
    /// plaintext name of an item.
    private func harness(_ kind: StoreKind, names: [Item: String] = [:]) async throws -> Harness {
        let h = try await Harness(kind)
        func name(_ item: Item) -> JSONValue { .string(names[item] ?? item.plainName) }
        h.server.write("project", "work", "name", name(.project), ts: 1)
        h.server.write("project", "work", "position", .number(1_000), ts: 1)
        h.server.write("project", "work", "color", .string("#3b82f6"), ts: 1)
        h.server.write("section", "doing", "name", name(.section), ts: 1)
        h.server.write("section", "doing", "project_id", .string("work"), ts: 1)
        h.server.write("section", "doing", "position", .number(1_000), ts: 1)
        h.server.write("section", "next", "name", .string("Next"), ts: 1)
        h.server.write("section", "next", "project_id", .string("work"), ts: 1)
        h.server.write("section", "next", "position", .number(2_000), ts: 1)
        h.server.write("label", "red", "name", name(.label), ts: 1)
        h.server.write("label", "red", "color", .string("#ef4444"), ts: 1)
        h.server.write("label", "red", "position", .number(1), ts: 1)
        await h.repository.refresh()
        #expect(try await storedName(h, .project) == names[.project] ?? Item.project.plainName)
        return h
    }

    /// Another device's name for `item`, later than every change of this one, brought in by sync.
    private func receive(_ name: String, for item: Item, _ h: Harness) async {
        let later = Int64(h.clock.now.timeIntervalSince1970 * 1_000) + 60_000
        h.server.write(item.rawValue, item.id, "name", .string(name), ts: later)
        await h.repository.refresh()
    }

    private func storedName(_ h: Harness, _ item: Item) async throws -> String? {
        try await h.store.read { tx in
            switch item {
            case .project: try tx.project("work")?.name
            case .section: try tx.section("doing")?.name
            case .label: try tx.label("red")?.name
            }
        }
    }

    private func serverName(_ h: Harness, _ item: Item) -> JSONValue? {
        h.server.entity(item.rawValue, item.id)?["name"]
    }

    @Test("A new name over an encrypted one is refused; nothing is queued or stored", arguments: cases)
    func refusesRename(kind: StoreKind, item: Item) async throws {
        let h = try await harness(kind, names: [item: Self.sealed])
        await #expect(throws: StructureError.protectedName) {
            try await h.repository.perform(StructureCommand(item.rename("Renamed")))
        }
        // A stale screen's plaintext name is a new name too.
        await #expect(throws: StructureError.protectedName) {
            try await h.repository.perform(StructureCommand(item.rename(item.plainName)))
        }
        #expect(try await h.outbox().isEmpty)
        #expect(try await storedName(h, item) == Self.sealed)
    }

    @Test("An encrypted name passed back unchanged keeps it; the colour and the order still change",
          arguments: StoreKind.allCases)
    func keepsUnchangedName(kind: StoreKind) async throws {
        let h = try await harness(kind, names: [.project: Self.sealed, .section: Self.resealed, .label: Self.sealed])
        try await h.repository.perform(StructureCommand(.editProject("work", name: Self.sealed, color: "#ef4444")))
        try await h.repository.perform(StructureCommand(.renameSection("doing", name: Self.resealed)))
        try await h.repository.perform(StructureCommand(.editLabel("red", name: nil, color: "#22c55e")))
        try await h.repository.perform(StructureCommand(.moveSection("doing", .bottom)))
        let ops = try await h.outbox().map { "\($0.entity.kind.rawValue) \($0.field)" }
        #expect(ops == ["project color", "label color", "section position"])
        await h.repository.flush()
        #expect(serverName(h, .project) == .string(Self.sealed))
        #expect(serverName(h, .section) == .string(Self.resealed))
        #expect(serverName(h, .label) == .string(Self.sealed))
        #expect(h.server.entity("project", "work")?["color"] == .string("#ef4444"))
    }

    @Test("A rename planned before sync brought an encrypted name is refused in the write transaction",
          arguments: cases)
    func staleEdit(kind: StoreKind, item: Item) async throws {
        let h = try await harness(kind)
        let store = HeldStore(h.store)
        let repository = h.repository(store: store)
        await store.hold.arm()
        let rename = Task { try await repository.perform(StructureCommand(item.rename("Renamed"))) }
        try await store.hold.reached()
        // Sync lands between the screen's read and the write.
        await receive(Self.sealed, for: item, h)
        await store.hold.release()
        await #expect(throws: StructureError.protectedName) { try await rename.value }
        #expect(try await h.outbox().isEmpty)
        #expect(try await storedName(h, item) == Self.sealed)
    }

    @Test("Offline the refusal is the same, and a repeat of the command is refused again; nothing goes out later",
          arguments: cases)
    func offlineAndRepeat(kind: StoreKind, item: Item) async throws {
        let h = try await harness(kind)
        await receive(Self.resealed, for: item, h)
        h.server.update { $0.network = .offline }
        let command = StructureCommand(item.rename("Renamed"))
        for _ in 0..<2 {
            await #expect(throws: StructureError.protectedName) { try await h.repository.perform(command) }
        }
        await #expect(throws: CommandError.unknownCommand(command.id)) { try await h.repository.undo(command.id) }
        #expect(try await h.outbox().isEmpty)
        h.server.update { $0.network = .up }
        await h.repository.retryFailed()
        await h.repository.flush()
        #expect(serverName(h, item) == .string(Self.resealed))
        #expect(try await storedName(h, item) == Self.resealed)
    }

    @Test("Undo after sync brought an encrypted name is refused, nothing queued; it stays undoable", arguments: cases)
    func undoAfterSync(kind: StoreKind, item: Item) async throws {
        let h = try await harness(kind)
        let id = try await h.repository.perform(StructureCommand(item.rename("Renamed")))
        await h.repository.flush()
        await receive(Self.sealed, for: item, h)
        #expect(try await h.outbox().isEmpty)

        for _ in 0..<2 {
            await #expect(throws: StructureError.protectedName) { try await h.repository.undo(id) }
        }
        #expect(try await h.outbox().isEmpty)
        #expect(try await storedName(h, item) == Self.sealed)
        await h.repository.flush()
        #expect(serverName(h, item) == .string(Self.sealed))
    }

    @Test("Redo after sync brought an encrypted name is refused, nothing queued", arguments: cases)
    func redoAfterSync(kind: StoreKind, item: Item) async throws {
        let h = try await harness(kind)
        let id = try await h.repository.perform(StructureCommand(item.rename("Renamed")))
        let undo = try await h.repository.undo(id)
        await h.repository.flush()
        #expect(serverName(h, item) == .string(item.plainName))
        await receive(Self.resealed, for: item, h)

        await #expect(throws: StructureError.protectedName) { try await h.repository.undo(undo) }
        #expect(try await h.outbox().isEmpty)
        #expect(try await storedName(h, item) == Self.resealed)
    }

    @Test("Undo of a project's name and colour is refused whole when the name became encrypted",
          arguments: StoreKind.allCases)
    func undoIsWhole(kind: StoreKind) async throws {
        let h = try await harness(kind)
        let id = try await h.repository.perform(
            StructureCommand(.editProject("work", name: "Renamed", color: "#ef4444")))
        await h.repository.flush()
        await receive(Self.sealed, for: .project, h)
        await #expect(throws: StructureError.protectedName) { try await h.repository.undo(id) }
        #expect(try await h.outbox().isEmpty)
        let project = try await h.store.read { tx in try tx.project("work") }
        #expect(project?.name == Self.sealed)
        #expect(project?.color == "#ef4444")
    }

    @Test("Ordinary names: undo and redo write over another device's plaintext name as before", arguments: cases)
    func ordinaryUndoRedo(kind: StoreKind, item: Item) async throws {
        let h = try await harness(kind)
        let id = try await h.repository.perform(StructureCommand(item.rename("Renamed")))
        await h.repository.flush()
        await receive("Elsewhere", for: item, h)
        let undo = try await h.repository.undo(id)
        #expect(try await storedName(h, item) == item.plainName)
        _ = try await h.repository.undo(undo)
        #expect(try await storedName(h, item) == "Renamed")
        await h.repository.flush()
        #expect(serverName(h, item) == .string("Renamed"))
    }
}

/// Copies across sharing scopes (issue #334) next to issue #32: a task whose subtree holds an
/// encrypted value never moves into a shared project, also when sync brought the value after
/// the move was decided. The subtree is read in the write transaction.
@Suite("LiveRepository: protected values in copies across scopes")
struct LiveProtectedScopeCopyTests {
    @Test("A move into a shared project is refused when sync encrypted a subtask meanwhile; nothing is queued",
          arguments: StoreKind.allCases)
    func staleMoveIntoShared(kind: StoreKind) async throws {
        let now = Fixtures.referenceDate
        let h = try await Harness(
            kind,
            projects: [Project(id: "garden", name: "Garden", position: 1), Project(id: "team", name: "Team", position: 2)],
            userID: "u-me")
        h.server.update {
            $0.memberships = [
                .object(["projectId": .string("team"), "role": .string("editor"), "ownerId": .string("u-alex")])
            ]
        }
        h.server.seed(TaskItem(id: "own", title: "Plan", projectID: "garden", createdAt: now))
        h.server.seed(TaskItem(id: "sub", title: "Step", projectID: "garden", createdAt: now))
        h.server.write("sub", "parent_id", .string("own"), ts: 2)
        await h.repository.refresh()
        let own = try #require(try await h.task("own"))

        let store = HeldStore(h.store)
        let repository = h.repository(store: store)
        // The first write decides that the move crosses scopes; the second plans it.
        await store.hold.arm(skipping: 1)
        let move = Command.move(id: .generate(), taskID: own.id, from: own.placement, to: TaskPlacement(projectID: "team"))
        let moving = Task { try await repository.perform(move) }
        try await store.hold.reached()
        let later = Int64(h.clock.now.timeIntervalSince1970 * 1_000) + 60_000
        h.server.write("sub", "title", .string(LiveProtectedNameTests.sealed), ts: later)
        await h.repository.refresh()
        await store.hold.release()

        await #expect(throws: StructureError.cannotMoveTask) { try await moving.value }
        #expect(try await h.outbox().isEmpty)
        #expect(try await h.task("own")?.isDeleted == false)
        #expect(try await h.task("sub")?.title == LiveProtectedNameTests.sealed)
        #expect(await repository.replacement(of: "own") == nil)
    }
}
