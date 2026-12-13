import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoRepository

/// The account's `user_prefs.week_start` read through ``LiveRepository/weekStart()`` (issue
/// #121): it arrives through sync, and the stream follows it.
@Suite("LiveRepository: week start")
struct LiveWeekStartTests {
    @Test("System until the account's week start is synced, then the synced value", arguments: StoreKind.allCases)
    func syncedWeekStart(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let weekStart = h.repository.weekStart()
        #expect(await firstValue(from: weekStart) == .system)

        h.server.write("user_prefs", "me", "week_start", .string("sun"), ts: 1)
        await h.repository.refresh()
        #expect(await firstValue(from: weekStart) { $0 == .sunday } == .sunday)
        #expect(await h.repository.currentWeekStart() == .sunday)

        // Changed again in the web app.
        h.server.write("user_prefs", "me", "week_start", .string("sat"), ts: 2)
        await h.repository.refresh()
        #expect(await firstValue(from: weekStart) { $0 == .saturday } == .saturday)
    }

    @Test("A value this client does not know reads as System", arguments: StoreKind.allCases)
    func unknownValue(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        h.server.write("user_prefs", "me", "week_start", .string("mon"), ts: 1)
        await h.repository.refresh()
        #expect(await h.repository.currentWeekStart() == .monday)

        h.server.write("user_prefs", "me", "week_start", .string("fri"), ts: 2)
        await h.repository.refresh()
        #expect(await h.repository.currentWeekStart() == .system)

        h.server.write("user_prefs", "me", "week_start", .number(1), ts: 3)
        await h.repository.refresh()
        #expect(await h.repository.currentWeekStart() == .system)
    }

    @Test("Reading the week start sends nothing: this client never writes week_start")
    func readOnly() async throws {
        let h = try await Harness()
        h.server.write("user_prefs", "me", "week_start", .string("sun"), ts: 1)
        await h.repository.refresh()
        #expect(await h.repository.currentWeekStart() == .sunday)
        #expect(try await h.outbox().isEmpty)
    }
}
