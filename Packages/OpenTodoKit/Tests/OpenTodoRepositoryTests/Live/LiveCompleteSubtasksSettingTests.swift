import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// Settings' "Complete subtasks with parent" (issue #148) on ``LiveRepository``: the switch
/// writes `user_prefs.complete_subtasks` as one ordinary sync op, `"keep"` or `""`, as the
/// web app does (upstream web/src/lib/userPrefs.ts v1.15.0, `setKeepOpenSubtasks`), on the
/// row `me`; the choice applies at once, offline too, and converges last writer wins.
@Suite("LiveRepository: Complete subtasks with parent")
struct LiveCompleteSubtasksSettingTests {
    @Test("Turning the switch off sends complete_subtasks \"keep\"; on again sends \"\"", arguments: StoreKind.allCases)
    func writesThePreference(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        try await h.repository.setKeepsOpenSubtasks(true)
        let outbox = try await h.outbox()
        #expect(outbox.count == 1, "One op")
        #expect(outbox.first?.entity == EntityRef(kind: "user_prefs", id: "me"))
        #expect(outbox.first?.field == "complete_subtasks")
        #expect(outbox.first?.commandID == nil, "Not a command: not undoable")

        await h.repository.flush()
        let sent = try #require(h.server.sentOps.last)
        #expect(sent.entity == "user_prefs")
        #expect(sent.entityId == "me")
        #expect(sent.field == "complete_subtasks")
        #expect(sent.value == .string("keep"))
        #expect(h.server.register("user_prefs", "me", "complete_subtasks")?.value == .string("keep"))
        #expect(try await h.outbox().isEmpty, "Confirmed")
        #expect(await h.repository.currentKeepsOpenSubtasks(), "The confirmed value is read from the register")

        try await h.repository.setKeepsOpenSubtasks(false)
        await h.repository.flush()
        #expect(h.server.register("user_prefs", "me", "complete_subtasks")?.value == .string(""))
        #expect(await h.repository.currentKeepsOpenSubtasks() == false)
    }

    @Test("The choice applies at once, offline too, and goes out once the server is back",
          arguments: StoreKind.allCases)
    func appliesOffline(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let stream = h.repository.keepsOpenSubtasks()
        #expect(await firstValue(from: stream) == false)
        h.server.update { $0.network = .offline }

        try await h.repository.setKeepsOpenSubtasks(true)
        #expect(await firstValue(from: stream) { $0 } == true, "The stream follows the change without a sync")
        await h.repository.flush()
        #expect(await h.repository.currentKeepsOpenSubtasks(), "Still applied while offline")
        #expect(h.server.register("user_prefs", "me", "complete_subtasks") == nil, "Nothing reached the server")

        h.server.update { $0.network = .up }
        await h.repository.retryFailed()
        await h.repository.flush()
        #expect(h.server.register("user_prefs", "me", "complete_subtasks")?.value == .string("keep"))
        #expect(try await h.outbox().isEmpty)
    }

    @Test("Switching again before anything was sent replaces the earlier change", arguments: StoreKind.allCases)
    func replacesUnsent(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        try await h.repository.setKeepsOpenSubtasks(true)
        try await h.repository.setKeepsOpenSubtasks(false)
        try await h.repository.setKeepsOpenSubtasks(true)
        let outbox = try await h.outbox()
        #expect(outbox.count == 1, "Only the last change waits")
        #expect(outbox.first.flatMap { jsonValue($0.value) } == .string("keep"))
        #expect(await h.repository.currentKeepsOpenSubtasks())
    }

    @Test("A later change on another device wins after sync (last writer wins)", arguments: StoreKind.allCases)
    func laterRemoteChangeWins(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        try await h.repository.setKeepsOpenSubtasks(true)
        await h.repository.flush()
        #expect(await h.repository.currentKeepsOpenSubtasks())

        let later = Int64(h.clock.now.timeIntervalSince1970 * 1_000) + 60_000
        h.server.write("user_prefs", "me", "complete_subtasks", .string(""), ts: later)
        await h.repository.refresh()
        #expect(await h.repository.currentKeepsOpenSubtasks() == false, "The web app turned it back on")
        #expect(try await h.outbox().isEmpty, "Reading sends nothing")
    }

    @Test("A final refusal drops the change: the server's value stands", arguments: StoreKind.allCases)
    func refusalDropsTheChange(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        h.server.write("user_prefs", "me", "complete_subtasks", .string(""), ts: 5)
        h.server.update { state in state.refuse = { $0.field == "complete_subtasks" ? "invalid" : nil } }
        try await h.repository.setKeepsOpenSubtasks(true)
        #expect(await h.repository.currentKeepsOpenSubtasks(), "Applied at once")

        await h.repository.flush()
        #expect(try await h.outbox().isEmpty, "A refused op without a command is not kept")
        #expect(await h.repository.currentKeepsOpenSubtasks() == false, "The server's value")
        #expect(h.server.register("user_prefs", "me", "complete_subtasks")?.value == .string(""))
    }
}
