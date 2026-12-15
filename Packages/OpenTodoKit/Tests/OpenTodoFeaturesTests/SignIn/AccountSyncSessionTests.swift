import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

@MainActor
struct AccountSyncSessionTests {
    private func session(_ id: String, _ log: TargetLog) -> AccountSyncSession {
        let repository = FixtureRepository(projects: [], tasks: [])
        let opened = OpenedRepository(
            repository: repository, sync: log.target, live: LiveUpdatesSource { throw AppError.offline })
        return AccountSyncSession(
            owner: AccountID(rawValue: id), opened: opened,
            channels: AccountSyncChannels(transport: PausableTransport(ScriptedTransport())))
    }

    @Test func independentPauseRecoveryAndRemoval() async throws {
        let first = TargetLog()
        let second = TargetLog()
        let a = session("A", first)
        let b = session("B", second)
        var owners = Set<AccountID>()
        a.start { owner, _ in owners.insert(owner) }
        b.start { owner, _ in owners.insert(owner) }
        try await waitUntil { owners == [a.owner, b.owner] }
        a.channels.pause(because: .accessExpired)
        await a.channels.sync.refresh()
        await b.channels.sync.refresh()
        #expect(first.refreshes == 0)
        #expect(second.refreshes == 1)
        #expect(b.channels.transport.pauseReason == nil)
        #expect(a.channels.transport.pauseReason == .accessExpired)
        a.channels.resume()
        await a.channels.sync.refresh()
        #expect(first.refreshes == 1)
        await a.stop()?.cancelScheduledRuns()
        #expect(a.stop() == nil)
        #expect(first.cancels == 1)
        #expect(!a.channels.live.isAttached)
        #expect(b.channels.live.isAttached)
        await b.channels.sync.refresh()
        #expect(second.refreshes == 2)
        #expect(second.cancels == 0)
        await b.stop()?.cancelScheduledRuns()
    }

    @Test func queuedTriggerCannotSurvivePauseAndRenewal() async {
        let scheduler = SyncScheduler()
        let log = TargetLog()
        scheduler.attach(log.target)
        scheduler.setPaused(true)
        scheduler.setPaused(false)
        await scheduler.waitUntilTriggersSent()
        #expect(log.triggers.isEmpty)
        await scheduler.refresh()
        #expect(log.refreshes == 1)
        scheduler.detach()
    }

    @Test func detachedLaunchCannotReachOldTarget() async {
        let scheduler = SyncScheduler()
        let old = TargetLog()
        let new = TargetLog()
        scheduler.attach(old.target)
        scheduler.detach()
        scheduler.attach(new.target)
        await scheduler.waitUntilTriggersSent()
        #expect(old.triggers.isEmpty)
        #expect(new.triggers == [.launch])
        scheduler.detach()
    }
}
