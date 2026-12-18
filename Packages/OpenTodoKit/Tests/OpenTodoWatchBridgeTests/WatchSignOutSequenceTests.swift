import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoWatchBridge

/// At sign-out the iPhone's count of Watch snapshots (``WatchSnapshotSequence``) starts
/// over, so nothing kept on the device links the next account's snapshots to the
/// previous account's.
@Suite("Watch link: the snapshot count at sign-out")
@MainActor
struct WatchSignOutSequenceTests {
    private func feeds() -> PhoneWatchAccountLink.Feeds {
        PhoneWatchAccountLink.Feeds(
            today: AsyncStream { _ in }, completedToday: nil, statusChanges: AsyncStream { _ in })
    }

    @Test("The signed-out snapshot ends the old series; the next account starts a new one, also on disk")
    func newSeries() async throws {
        let transport = FakeTransport()
        let storage = InMemoryWatchBridgeStorage()
        let link = PhoneWatchAccountLink(
            transport: transport, calendar: Times.calendar, timing: .immediate,
            sequence: WatchSnapshotSequence(storage: storage), now: { Times.now })
        let port = FakePort()
        link.open(
            PhoneWatchAccountLink.Account(key: "account-a", storage: InMemoryWatchBridgeStorage(), port: port.port),
            feeds: feeds())
        try await #require(link.bridge).todayChanged(Tasks.buckets)
        let series = try #require(transport.snapshots.last?.order?.series)

        link.signOut()
        let signedOut = try #require(transport.snapshots.last)
        #expect(signedOut.phoneAccount == .signedOut)
        // Still the old series, so the Watch takes it whatever the clocks say.
        #expect(signedOut.order?.series == series)
        let stored = try #require(try storage.load())
        #expect(!String(decoding: stored, as: UTF8.self).contains(series), "Nothing of the old count stays")

        link.open(
            PhoneWatchAccountLink.Account(key: "account-b", storage: InMemoryWatchBridgeStorage(), port: port.port),
            feeds: feeds())
        try await #require(link.bridge).todayChanged(Tasks.buckets)
        let next = try #require(transport.snapshots.last)
        #expect(next.phoneAccount == .account("account-b"))
        #expect(next.order?.series != series)
        #expect(next.supersedes(signedOut, now: Times.now))
    }

    @Test(
        "On the Watch's complications the sign-out is written even after a failed write, and A's late snapshot stays out (audit 6)"
    )
    func complicationsAfterSignOut() async throws {
        let clock = TestClock()
        let transport = FakeTransport()
        let link = PhoneWatchAccountLink(
            transport: transport, calendar: Times.calendar, timing: .immediate,
            sequence: WatchSnapshotSequence(storage: InMemoryWatchBridgeStorage()), now: clock.closure)
        let port = FakePort()
        link.open(
            PhoneWatchAccountLink.Account(key: "account-a", storage: InMemoryWatchBridgeStorage(), port: port.port),
            feeds: feeds())
        try await #require(link.bridge).todayChanged(Tasks.buckets)
        let accountA = try #require(transport.snapshots.last)
        clock.advance(by: 60)
        link.signOut()
        let signedOut = try #require(transport.snapshots.last)
        clock.advance(by: 60)
        link.open(
            PhoneWatchAccountLink.Account(key: "account-b", storage: InMemoryWatchBridgeStorage(), port: port.port),
            feeds: feeds())
        try await #require(link.bridge).todayChanged(Tasks.buckets)
        let accountB = try #require(transport.snapshots.last)
        #expect(accountB.phoneAccount == .account("account-b"))

        // The Watch, as its complication writer hands these on.
        let storage = InMemoryWatchBridgeStorage()
        let file = WatchComplicationFile(storage: storage)
        let publisher = WatchComplicationPublisher(file: file) {}
        func publish(_ snapshot: TodaySnapshot) -> WatchComplicationWrite {
            let made = WatchComplicationSnapshot(
                snapshot: snapshot, queue: WatchCommandQueue(), now: clock.now, calendar: Times.calendar)
            return publisher.publish(made, now: clock.now)
        }
        #expect(publish(accountA) == .written)
        #expect(file.read()?.days.first?.next.isEmpty == false)

        storage.setSaveFailure(TestFailure.diskFull)
        #expect(publish(signedOut) == .failed)
        #expect(file.read()?.status == .ready, "A's titles are still there")
        storage.setSaveFailure(nil)
        #expect(publish(signedOut) == .written, "exactly the same sign-out again is written")
        #expect(file.read()?.status == .signedOut)
        #expect(file.read()?.days.isEmpty == true)
        #expect(publish(signedOut) == .unchanged)
        #expect(publish(accountA) == .stale, "A's snapshot, delivered late")
        #expect(file.read()?.status == .signedOut)

        #expect(publish(accountB) == .written)
        #expect(publish(accountA) == .stale)
        #expect(publish(signedOut) == .stale)
        #expect(file.read()?.status == .ready)
    }
}
