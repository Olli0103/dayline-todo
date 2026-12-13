import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// An account signed in before the app knew about teams has no stored ID (issue #159).
/// The repository learns it itself (owner decision, 2026-12-10): after the next sync run
/// that ends without an error it asks `GET /api/v1/me` once and keeps `user.id` in the
/// account's database, with no new sign-in.
@Suite("LiveRepository: the account's own ID")
struct LiveAccountIdentityTests {
    private static let assigned = TaskItem(
        id: "mine", title: "Order paint", assigneeID: "u-me", createdAt: Fixtures.referenceDate)

    private func meRequests(_ server: FakeServer) -> Int {
        server.requests.filter { $0 == "GET /api/v1/me" }.count
    }

    @Test("Without an ID, the next sync asks /api/v1/me, keeps the ID, and Assigned to me follows",
          arguments: StoreKind.allCases)
    func learnsTheIDAfterTheNextSync(kind: StoreKind) async throws {
        let h = try await Harness(kind, userID: nil)
        h.server.seed(Self.assigned)
        h.server.write(Self.assigned.id, "assignee_id", .string("u-me"), ts: 1)
        let teams = h.repository.team()
        let assigned = h.repository.assignedToMe()
        #expect(await firstValue(from: teams)?.me == nil)
        #expect(await firstValue(from: assigned) == [])
        #expect(meRequests(h.server) == 0, "Nothing is asked before a sync")

        await h.repository.refresh()
        #expect(await firstValue(from: teams) { $0.me != nil }?.me == "u-me")
        #expect(await firstValue(from: assigned) { !$0.isEmpty }?.map(\.id) == ["mine"])
        #expect(h.repository.userID == "u-me")
        #expect(meRequests(h.server) == 1)

        await h.repository.refresh()
        #expect(meRequests(h.server) == 1, "Asked once")
        let stored = try await h.store.write { tx in try tx.syncMetadata(AccountIdentity.key) }
        #expect(stored.flatMap { String(data: $0, encoding: .utf8) } == "u-me")
    }

    @Test("The kept ID is read on the next launch without asking again", arguments: StoreKind.allCases)
    func readsTheKeptID(kind: StoreKind) async throws {
        let h = try await Harness(kind, userID: nil)
        let teams = h.repository.team()
        await h.repository.refresh()
        #expect(await firstValue(from: teams) { $0.me != nil }?.me == "u-me")

        let relaunched = LiveRepository(
            store: h.store, client: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }), dayChanges: .never)
        #expect(await firstValue(from: relaunched.team()) { $0.me != nil }?.me == "u-me")
        #expect(meRequests(h.server) == 1, "Not asked again")
    }

    @Test("A failed sync or a failed answer asks again after the next run", arguments: StoreKind.allCases)
    func asksAgainAfterAFailure(kind: StoreKind) async throws {
        let h = try await Harness(kind, userID: nil)
        let teams = h.repository.team()
        #expect(await firstValue(from: teams)?.me == nil)

        h.server.update { $0.network = .offline }
        await h.repository.refresh()
        h.server.update { $0.network = .up }
        #expect(meRequests(h.server) == 0, "Not asked after a failed run")

        h.server.update { $0.meError = (status: 403, code: "token_restricted") }
        await h.repository.refresh()
        #expect(await waitUntil { meRequests(h.server) >= 1 }, "Asked after a clean run")
        #expect(h.repository.userID == nil, "A failed answer leaves it unknown")

        h.server.update { $0.meError = nil }
        await h.repository.refresh()
        #expect(await firstValue(from: teams) { $0.me != nil }?.me == "u-me")
    }

    @Test("An ID from the sign-in is used as it is: nothing is asked", arguments: StoreKind.allCases)
    func signInIDIsUsed(kind: StoreKind) async throws {
        let h = try await Harness(kind, userID: "u-signed-in")
        let teams = h.repository.team()
        await h.repository.refresh()
        await h.repository.refresh()
        #expect(await firstValue(from: teams)?.me == "u-signed-in")
        #expect(meRequests(h.server) == 0)
    }
}

/// Polls `condition` for up to 5 seconds.
private func waitUntil(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<500 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}
