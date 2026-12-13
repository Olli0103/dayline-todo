import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// "Show tasks assigned to others" (issue #159) on ``LiveRepository``: the account's synced
/// `user_prefs.today_assignees`, as upstream keeps it (owner decision, 2026-12-10). The
/// switch writes one ordinary op, `"all"` or `"mine"`, as the web app does (upstream
/// web/src/lib/userPrefs.ts v1.15.0, `setOthersTasksShown`); `"all"` turns it on, every
/// other value reads as off and is kept (openspec/specs/task-assignment/spec.md).
@Suite("LiveRepository: Show tasks assigned to others")
struct LiveOthersTasksSettingTests {
    @Test("Turning the switch on sends today_assignees \"all\"; off sends \"mine\"", arguments: StoreKind.allCases)
    func writesThePreference(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        #expect(await h.repository.currentShowsOthersTasks() == false, "Off by default")
        try await h.repository.setShowsOthersTasks(true)
        let outbox = try await h.outbox()
        #expect(outbox.count == 1, "One op")
        #expect(outbox.first?.entity == EntityRef(kind: "user_prefs", id: "me"))
        #expect(outbox.first?.field == "today_assignees")
        #expect(outbox.first?.commandID == nil, "Not a command: not undoable")

        await h.repository.flush()
        let sent = try #require(h.server.sentOps.last)
        #expect(sent.entity == "user_prefs")
        #expect(sent.entityId == "me")
        #expect(sent.field == "today_assignees")
        #expect(sent.value == .string("all"))
        #expect(try await h.outbox().isEmpty, "Confirmed")
        #expect(await h.repository.currentShowsOthersTasks(), "The confirmed value is read from the register")

        try await h.repository.setShowsOthersTasks(false)
        await h.repository.flush()
        #expect(h.server.register("user_prefs", "me", "today_assignees")?.value == .string("mine"))
        #expect(await h.repository.currentShowsOthersTasks() == false)
    }

    @Test("Only \"all\" is on; empty, \"mine\" and unknown values are off and are not rewritten",
          arguments: StoreKind.allCases)
    func readsTheServersValue(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        for (ts, value, isOn) in [(1, "all", true), (2, "", false), (3, "mine", false), (4, "team", false)] {
            h.server.write("user_prefs", "me", "today_assignees", .string(value), ts: Int64(ts))
            await h.repository.refresh()
            #expect(await h.repository.currentShowsOthersTasks() == isOn, "\(value)")
        }
        #expect(try await h.outbox().isEmpty, "Reading sends nothing")
        #expect(h.server.register("user_prefs", "me", "today_assignees")?.value == .string("team"))
    }

    @Test("The choice applies at once, offline too, and goes out once the server is back",
          arguments: StoreKind.allCases)
    func appliesOffline(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let stream = h.repository.showsOthersTasks()
        #expect(await firstValue(from: stream) == false)
        h.server.update { $0.network = .offline }

        try await h.repository.setShowsOthersTasks(true)
        #expect(await firstValue(from: stream) { $0 } == true, "The stream follows the change without a sync")
        await h.repository.flush()
        #expect(await h.repository.currentShowsOthersTasks(), "Still applied while offline")
        #expect(h.server.register("user_prefs", "me", "today_assignees") == nil, "Nothing reached the server")

        h.server.update { $0.network = .up }
        await h.repository.retryFailed()
        await h.repository.flush()
        #expect(h.server.register("user_prefs", "me", "today_assignees")?.value == .string("all"))
        #expect(try await h.outbox().isEmpty)
    }

    @Test("Switching again before anything was sent replaces the earlier change", arguments: StoreKind.allCases)
    func replacesUnsent(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        try await h.repository.setShowsOthersTasks(true)
        try await h.repository.setShowsOthersTasks(false)
        try await h.repository.setShowsOthersTasks(true)
        let outbox = try await h.outbox()
        #expect(outbox.count == 1, "Only the last change waits")
        #expect(outbox.first.flatMap { jsonValue($0.value) } == .string("all"))
        #expect(await h.repository.currentShowsOthersTasks())
    }

    @Test("A later change on another device wins after sync (last writer wins)", arguments: StoreKind.allCases)
    func laterRemoteChangeWins(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        try await h.repository.setShowsOthersTasks(true)
        await h.repository.flush()
        #expect(await h.repository.currentShowsOthersTasks())

        let later = Int64(h.clock.now.timeIntervalSince1970 * 1_000) + 60_000
        h.server.write("user_prefs", "me", "today_assignees", .string("mine"), ts: later)
        await h.repository.refresh()
        #expect(await h.repository.currentShowsOthersTasks() == false, "The web app turned it off")
    }

    @Test("A final refusal drops the change: the server's value stands", arguments: StoreKind.allCases)
    func refusalDropsTheChange(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        h.server.write("user_prefs", "me", "today_assignees", .string("mine"), ts: 5)
        h.server.update { state in state.refuse = { $0.field == "today_assignees" ? "invalid" : nil } }
        try await h.repository.setShowsOthersTasks(true)
        #expect(await h.repository.currentShowsOthersTasks(), "Applied at once")

        await h.repository.flush()
        #expect(try await h.outbox().isEmpty, "A refused op without a command is not kept")
        #expect(await h.repository.currentShowsOthersTasks() == false, "The server's value")
    }
}
