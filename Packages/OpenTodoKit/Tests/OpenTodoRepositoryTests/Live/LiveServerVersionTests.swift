import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync
import Testing
@testable import OpenTodoRepository

/// The live wiring of issue #31: `LiveRepository` hands its `OpenTodoClient` to the sync
/// engine as the version check, so `GET /api/v1/health` goes over the same transport as
/// `POST /api/v1/sync`, and the client's own classification decides.
@Suite("LiveRepository: the server's version is read again after a reconnect (issue #31)")
struct LiveServerVersionTests {
    private static let health = "GET /api/v1/health"
    private static let sync = "POST /api/v1/sync"

    private func count(_ request: String, in h: Harness) -> Int {
        h.server.requests.filter { $0 == request }.count
    }

    @Test("The client reads the version once before the first sync, not for every page", arguments: StoreKind.allCases)
    func oncePerConnection(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        for index in 0..<3 {
            h.server.seed(TaskItem(id: TaskID("remote-\(index)"), title: "Remote \(index)", createdAt: h.clock.now))
        }
        h.server.update { $0.pageSize = 2 }
        try await h.create("Local")

        await h.repository.refresh()
        await h.repository.refresh(manual: false)

        #expect(h.server.requests.first == Self.health)
        #expect(count(Self.health, in: h) == 1)
        #expect(count(Self.sync, in: h) > 2, "Several pages")
        #expect(try await h.outbox().isEmpty)
    }

    @Test(
        "After the network is back a server below 1.6.0 gets nothing; the change stays queued and is sent once after the update",
        arguments: StoreKind.allCases)
    func reconnectToOldServer(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        await h.repository.refresh()
        let syncs = h.server.syncCalls.count

        // A change made while offline; meanwhile the server went back to an old version.
        let (id, _) = try await h.create("Made offline")
        let queued = try await h.outbox()
        h.server.update { $0.healthVersion = "v1.5.0" }
        await h.repository.syncEngine.trigger(.networkAvailable)
        await h.repository.waitUntilIdle()

        #expect(count(Self.health, in: h) == 2)
        #expect(h.server.syncCalls.count == syncs, "No write and no pull")
        #expect(try await h.outbox() == queued, "The same ops with their IDs")
        let status = try await h.repository.statusSnapshot()
        #expect(status.lastError == .contract(serverVersion: "1.5.0", minimumVersion: "1.6.0"))
        #expect(status.failedChangeCount == 0, "Waiting, not failed")
        #expect(try await h.task(id)?.title == "Made offline")

        // Automatic runs do not ask again; more local changes are kept.
        let (later, _) = try await h.create("Made while refused")
        await h.repository.refresh(manual: false)
        await h.repository.syncEngine.trigger(.periodic)
        await h.repository.waitUntilIdle()
        #expect(count(Self.health, in: h) == 2)
        #expect(h.server.syncCalls.count == syncs)

        // The owner updates the server; the user taps Retry.
        h.server.update { $0.healthVersion = "1.15.0" }
        await h.repository.retryFailed()

        #expect(count(Self.health, in: h) == 3)
        #expect(h.server.task(id)?["title"] == .string("Made offline"))
        #expect(h.server.task(later)?["title"] == .string("Made while refused"))
        let sent = h.server.syncCalls.flatMap(\.ops).map(\.id)
        #expect(sent.count == Set(sent).count, "No op was sent twice")
        #expect(Set(queued.map(\.id.rawValue)).isSubset(of: Set(sent)))
        #expect(try await h.outbox().isEmpty)
        #expect(try await h.repository.statusSnapshot().lastError == nil)
    }

    @Test("A server without the health route is older than 1.1.0: nothing is sent")
    func noHealthRoute() async throws {
        let h = try await Harness()
        h.server.update { $0.hasHealthRoute = false }
        try await h.create("Kept")

        await h.repository.refresh()

        #expect(h.server.syncCalls.isEmpty)
        #expect(
            try await h.repository.statusSnapshot().lastError
                == .contract(serverVersion: nil, minimumVersion: ServerVersion.minimumSupported.description))
    }

    @Test("A server that reports no version (dev) syncs, as at sign-in")
    func unknownVersion() async throws {
        let h = try await Harness()
        h.server.update { $0.healthVersion = "dev" }
        let (id, _) = try await h.create("Sent")

        await h.repository.refresh()

        #expect(h.server.task(id)?["title"] == .string("Sent"))
        #expect(try await h.repository.statusSnapshot().lastError == nil)
    }

    @Test(
        "Access in front of the server: the change fails for the sign-in as before; the version is read once it works")
    func accessGate() async throws {
        let h = try await Harness()
        h.server.update { $0.network = .accessGate }
        let (id, _) = try await h.create("Signed out")

        await h.repository.refresh()

        #expect(h.server.requests == [Self.health, Self.sync])
        let status = try await h.repository.statusSnapshot()
        #expect(status.lastError?.requiresSignIn == true)
        #expect(status.failedChangeCount == 1, "Failed for the sign-in, with Retry")

        // Signed in again: the session retries.
        h.server.update { $0.network = .up }
        await h.repository.retryFailed()
        #expect(count(Self.health, in: h) == 2)
        #expect(Array(h.server.requests.suffix(2)) == [Self.health, Self.sync])
        #expect(h.server.task(id)?["title"] == .string("Signed out"))
        #expect(try await h.outbox().isEmpty)
    }

    @Test("A sync that found the server offline reads the version before the next one")
    func offlineThenBack() async throws {
        let h = try await Harness()
        await h.repository.refresh()
        h.server.update { $0.network = .offline }
        let (id, _) = try await h.create("Offline")
        await h.repository.refresh()
        #expect(try await h.repository.statusSnapshot().isOffline)

        h.server.update { $0.network = .up }
        await h.repository.refresh()

        #expect(count(Self.health, in: h) == 2)
        #expect(Array(h.server.requests.suffix(2)) == [Self.health, Self.sync], "The version came before the write")
        #expect(h.server.task(id)?["title"] == .string("Offline"))
    }
}
