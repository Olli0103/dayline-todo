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
        await try #require(link.bridge).todayChanged(Tasks.buckets)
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
        await try #require(link.bridge).todayChanged(Tasks.buckets)
        let next = try #require(transport.snapshots.last)
        #expect(next.phoneAccount == .account("account-b"))
        #expect(next.order?.series != series)
        #expect(next.supersedes(signedOut, now: Times.now))
    }
}
