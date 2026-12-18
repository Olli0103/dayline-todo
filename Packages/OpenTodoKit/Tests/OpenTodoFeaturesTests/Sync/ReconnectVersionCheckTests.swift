import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoRepository
import OpenTodoSync
import Testing
@testable import OpenTodoFeatures

/// Issue #31 from the app's side: the network path the app reports reaches the account's
/// sync engine through ``SyncScheduler`` and ``SyncTarget/live(_:)``, and the engine reads
/// the server's version with the account's own client before the next exchange.
@MainActor
@Suite("Reconnect: the server's version is read again before the next exchange (issue #31)")
struct ReconnectVersionCheckTests {
    /// `POST /api/v1/sync`: every sent op applied, nothing to pull.
    private static let syncAnswer: ScriptedTransport.Handler = { request in
        struct Sent: Decodable {
            struct Op: Decodable {}
            var ops: [Op]
        }
        let applied = (try? JSONDecoder().decode(Sent.self, from: request.body ?? Data()))?.ops.count ?? 0
        return try Answer.json(
            200,
            #"{"applied":\#(applied),"duplicates":0,"ops":[],"cursor":3,"hasMore":false,"#
                + #""serverTime":1765000000000,"generation":"generation-1","rejected":[],"purged":[]}"#)(request)
    }

    @Test("The network path coming back makes the next run read the version; an old server gets no write")
    func networkPathBack() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ReconnectVersionCheck-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let transport = ScriptedTransport()
        transport.on("/api/v1/health", Answer.health("1.15.0"))
        transport.on("/api/v1/sync", Self.syncAnswer)
        let server = try #require(ServerConfiguration(baseURL: URL(string: "https://\(liveHost)")!))
        let client = OpenTodoClient(
            server: server, transport: transport, auth: OpenTodoTokenAuth(token: OpenTodoAPI.Secret(liveToken)),
            retryPolicy: RetryPolicy(maximumAttempts: 1), environment: testEnvironment)
        let repository = try LiveRepository.open(
            databaseAt: folder.appendingPathComponent("db.sqlite"), client: client,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }))
        let scheduler = SyncScheduler(clock: ManualSleeper().clock)
        scheduler.networkPathChanged(isSatisfied: true)
        scheduler.attach(.live(repository))
        await scheduler.waitUntilTriggersSent()
        await repository.waitUntilIdle()
        #expect(transport.requests.map(\.url.path) == ["/api/v1/health", "/api/v1/sync"])

        // Offline: a change is made. Meanwhile the server went back to an old version.
        scheduler.networkPathChanged(isSatisfied: false)
        try await repository.perform(
            .create(id: .generate(), task: TaskItem(id: "t-1", title: "Made offline", createdAt: Date())))
        transport.on("/api/v1/health", Answer.health("1.5.0"))
        scheduler.networkPathChanged(isSatisfied: true)
        await scheduler.waitUntilTriggersSent()
        await repository.waitUntilIdle()

        #expect(transport.requests(to: "/api/v1/health").count == 2)
        #expect(transport.requests(to: "/api/v1/sync").count == 1, "Nothing was written to the old server")
        let status = try await repository.statusSnapshot()
        #expect(status.lastError == .contract(serverVersion: "1.5.0", minimumVersion: "1.6.0"))
        #expect(status.pendingChangeCount > 0 && status.failedChangeCount == 0, "Waiting, not failed")

        // The server is updated; pull to refresh sends the change.
        transport.on("/api/v1/health", Answer.health("1.15.0"))
        await scheduler.refresh()
        #expect(transport.requests(to: "/api/v1/health").count == 3)
        let sent = try #require(transport.requests(to: "/api/v1/sync").last?.body)
        #expect(String(decoding: sent, as: UTF8.self).contains("Made offline"))
        #expect(try await repository.statusSnapshot().pendingChangeCount == 0)
    }
}
