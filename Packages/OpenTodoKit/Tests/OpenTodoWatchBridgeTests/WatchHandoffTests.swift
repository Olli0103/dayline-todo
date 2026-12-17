import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoWatchBridge

/// Issue #405: "Last sent" only for a snapshot WatchConnectivity took, and a snapshot that
/// was skipped or refused goes out again although its content did not change.
@Suite("iPhone: what became of a snapshot")
struct WatchHandoffTests {
    let port = FakePort()
    let transport = FakeTransport()

    func makeBridge() -> PhoneWatchBridge {
        PhoneWatchBridge(
            transport: transport, storage: InMemoryWatchBridgeStorage(), port: port.port,
            accountKey: fixtureAccountKey, calendar: Times.calendar, timing: .immediate, now: { Times.now })
    }

    @Test("No Watch app to send to: nothing counts as sent, and activation sends it")
    func absentPeer() async {
        transport.setLatestResult(.skipped)
        let bridge = makeBridge()
        await bridge.todayChanged(Tasks.buckets)
        #expect(transport.snapshots.isEmpty)
        #expect(transport.notTaken.count == 1)
        #expect(await bridge.lastHandoff == .skipped)
        #expect(await bridge.lastSentAt == nil)
        #expect(await bridge.lastPublished == nil)

        // The Watch app was installed, or the session activated: the adapter republishes.
        transport.setLatestResult(.accepted)
        await bridge.republish()
        #expect(transport.snapshots.count == 1)
        #expect(await bridge.lastHandoff == .accepted)
        #expect(await bridge.lastSentAt == Times.now)
        #expect(await bridge.lastPublished != nil)
    }

    @Test("A refused update is sent again by an unchanged retry, then not a third time")
    func rejectedThenUnchangedRetry() async {
        transport.setLatestResult(.failed)
        let bridge = makeBridge()
        await bridge.todayChanged(Tasks.buckets)
        #expect(transport.snapshots.isEmpty)
        #expect(await bridge.lastHandoff == .failed)
        #expect(await bridge.lastSentAt == nil)

        transport.setLatestResult(.accepted)
        await bridge.todayChanged(Tasks.buckets)
        #expect(transport.snapshots.count == 1, "The same content was not suppressed: it never arrived")
        #expect(await bridge.lastSentAt == Times.now)

        await bridge.todayChanged(Tasks.buckets)
        #expect(transport.snapshots.count == 1, "Accepted content is not sent again unchanged")
    }

    @Test("A refusal after a sent snapshot keeps the earlier \"Last sent\" and retries the new content")
    func rejectedAfterSent() async {
        let clock = TestClock()
        let bridge = PhoneWatchBridge(
            transport: transport, storage: InMemoryWatchBridgeStorage(), port: port.port,
            accountKey: fixtureAccountKey, calendar: Times.calendar, timing: .immediate, now: clock.closure)
        await bridge.todayChanged(Tasks.buckets)
        let firstSent = await bridge.lastSentAt
        #expect(firstSent == Times.now)

        clock.advance(by: 60)
        transport.setLatestResult(.failed)
        let fewer = TodayBucketing.buckets(for: [Tasks.today], now: Times.now, calendar: Times.calendar)
        await bridge.todayChanged(fewer)
        #expect(await bridge.lastSentAt == firstSent)
        #expect(transport.snapshots.count == 1)

        clock.advance(by: 60)
        transport.setLatestResult(.accepted)
        await bridge.todayChanged(fewer)
        #expect(transport.snapshots.count == 2)
        #expect(transport.snapshots.last?.items.map(\.id) == [Tasks.today.id])
        #expect(await bridge.lastSentAt == Times.at(120))
    }

    @Test("Send Today Now reports what became of the snapshot, so a skipped one is never called sent (audit G-9)")
    func republishReportsHandoff() async {
        let bridge = makeBridge()
        #expect(await bridge.republish() == nil, "No Today from the Repository yet: nothing went out")

        transport.setLatestResult(.skipped)
        await bridge.todayChanged(Tasks.buckets)
        #expect(await bridge.republish() == .skipped)
        transport.setLatestResult(.failed)
        #expect(await bridge.republish() == .failed)
        transport.setLatestResult(.accepted)
        #expect(await bridge.republish() == .accepted)

        bridge.close()
        #expect(await bridge.republish() == nil, "Closed: nothing goes out")
    }

    @Test("Send Today Now while Watch commands wait for the Repository's Today: not sent yet")
    func republishWhileAwaitingToday() async {
        let timing = PhoneWatchBridge.Timing(
            snapshotInterval: 0, bucketsTimeout: 2, sleep: { _ in try await Task.sleep(for: .seconds(3_600)) })
        let bridge = PhoneWatchBridge(
            transport: transport, storage: InMemoryWatchBridgeStorage(), port: port.port,
            accountKey: fixtureAccountKey, calendar: Times.calendar, timing: timing, now: { Times.now })
        await bridge.todayChanged(Tasks.buckets)
        await bridge.receive(commandsEnvelope(.complete(Tasks.today.id, id: "cmd-1", issuedAt: Times.now)))
        #expect(await bridge.republish() == nil, "It goes out with the next Today, or after the timeout")
    }

    @Test("The account link reports the handoff of the open account's Today and of the signed-out state")
    @MainActor
    func linkReportsHandoff() async throws {
        let link = PhoneWatchAccountLink(
            transport: transport, calendar: Times.calendar, timing: .immediate, now: { Times.now })
        #expect(await link.republish() == nil, "Not told about an account yet")

        let account = PhoneWatchAccountLink.Account(
            key: fixtureAccountKey, storage: InMemoryWatchBridgeStorage(), port: port.port)
        link.open(
            account,
            feeds: PhoneWatchAccountLink.Feeds(
                today: AsyncStream { _ in }, completedToday: nil, statusChanges: AsyncStream { _ in }))
        #expect(await link.republish() == nil, "No Today from the Repository yet")
        let bridge = try #require(link.bridge)
        await bridge.todayChanged(Tasks.buckets)
        transport.setLatestResult(.skipped)
        #expect(await link.republish() == .skipped)
        transport.setLatestResult(.accepted)
        #expect(await link.republish() == .accepted)

        link.signOut()
        transport.setLatestResult(.failed)
        #expect(await link.republish() == .failed)
        transport.setLatestResult(.accepted)
        #expect(await link.republish() == .accepted)
    }
}

/// Issue #405: the sender keeps the encoded snapshot within its byte budget.
@Suite("The snapshot's byte budget")
struct WatchSnapshotBudgetTests {
    let applied = (0..<TodaySnapshot.maximumAppliedCommandCount).map { CommandID(rawValue: "cmd-\($0)") }

    func snapshot(titles: [String], completed: Int = 0, totalCount: Int) -> TodaySnapshot {
        let items = titles.enumerated().map { index, title in
            let done = index >= titles.count - completed
            return TodaySnapshot.Item(
                id: TaskID("task-\(index)"), title: title, due: .allDay(Times.today), isOverdue: false,
                isCompleted: done, completedAt: done ? Times.now : nil, priority: 2)
        }
        return TodaySnapshot(
            generatedAt: Times.now, items: items, totalCount: totalCount, appliedCommandIDs: applied,
            dayStartMinutes: 240, accountKey: fixtureAccountKey)
    }

    func received(_ envelope: WatchEnvelope) throws -> TodaySnapshot {
        guard case let .snapshot(snapshot) = WatchEnvelope.decode(envelope.dictionary) else {
            throw TestFailure.diskFull
        }
        return snapshot
    }

    @Test("An ordinary snapshot is sent as it is")
    func ordinary() throws {
        let snapshot = TodaySnapshot(generatedAt: Times.now, buckets: Tasks.buckets, accountKey: fixtureAccountKey)
        #expect(try received(.snapshot(snapshot)) == snapshot)
    }

    @Test("Fifty long multibyte titles round-trip: shortened between characters, every row and count kept")
    func longMultibyteTitles() throws {
        let long = String(repeating: "Übergröße 🙂 日本語 👨‍👩‍👧 ", count: 400)
        #expect(long.utf8.count > 12_000)
        let original = snapshot(titles: Array(repeating: long, count: TodaySnapshot.maximumItemCount), totalCount: 120)
        let envelope = try WatchEnvelope.snapshot(original)
        #expect(envelope.body.count <= WatchSchema.maximumSnapshotBodyBytes)

        let decoded = try received(envelope)
        #expect(decoded.items.count == TodaySnapshot.maximumItemCount)
        #expect(decoded.items.map(\.id) == original.items.map(\.id))
        #expect(decoded.totalCount == 120)
        #expect(decoded.hiddenCount == 70)
        #expect(decoded.appliedCommandIDs == applied)
        #expect(decoded.accountKey == fixtureAccountKey)
        #expect(decoded.dayStartMinutes == 240)
        for item in decoded.items {
            #expect(WatchSchema.permitsTitle(item.title))
            #expect(item.title.hasSuffix("…"))
            // Cut between characters: what is left is the start of the title, whole.
            #expect(long.hasPrefix(String(item.title.dropLast())))
        }
    }

    @Test("A title at the limit is not touched")
    func titleAtLimit() throws {
        let exact = String(repeating: "ä", count: WatchSchema.maximumTitleBytes / 2)
        let decoded = try received(.snapshot(snapshot(titles: [exact], totalCount: 1)))
        #expect(decoded.items.first?.title == exact)
    }

    @Test("Still too large: open rows are left out from the end and counted as hidden")
    func dropsRows() throws {
        // Control characters take six bytes each in JSON: titles within the title limit
        // that still add up to far more than the budget.
        let heavy = String(repeating: "\u{01}", count: WatchSchema.maximumTitleBytes)
        let original = snapshot(
            titles: Array(repeating: heavy, count: TodaySnapshot.maximumItemCount), completed: 2, totalCount: 60)
        #expect(try WatchMessageCoder.encode(original).count > WatchSchema.maximumSnapshotBodyBytes)

        let envelope = try WatchEnvelope.snapshot(original)
        #expect(envelope.body.count <= WatchSchema.maximumSnapshotBodyBytes)
        let decoded = try received(envelope)
        #expect(decoded.items.count < original.items.count)
        #expect(!decoded.items.isEmpty)
        // The first open rows and both completed ones are kept, in order.
        let open = decoded.items.filter { !$0.isCompleted }
        #expect(open.map(\.id) == original.items.prefix(open.count).map(\.id))
        #expect(decoded.items.filter(\.isCompleted).map(\.id) == ["task-48", "task-49"])
        #expect(decoded.items.allSatisfy { $0.title == heavy })
        #expect(decoded.totalCount == 60)
        #expect(decoded.hiddenCount == 60 - open.count)
        #expect(decoded.appliedCommandIDs == applied)
        #expect(decoded.accountKey == fixtureAccountKey)
    }
}
