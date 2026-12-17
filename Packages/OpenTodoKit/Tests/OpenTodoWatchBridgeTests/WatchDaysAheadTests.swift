import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoWatchBridge

// Issue P1-3 of the December 2026 audit: the Watch shows the right Today for a week without
// a new snapshot, says when its data is old, and asks the iPhone for new data.

private let accountKey = "fixture-account"

private func ahead(_ extra: [TaskItem] = []) -> TodayAhead {
    TodayAhead(
        tasks: [
            Tasks.overdue, Tasks.today, Tasks.timed, Tasks.tomorrow,
            Tasks.task("friday", due: .allDay(Times.today.adding(days: 2))),
        ] + extra,
        through: Times.today.adding(days: TodayAhead.sharedDays))
}

private func snapshot(
    at date: Date = Times.now, _ list: TodayAhead = ahead(), order: TodaySnapshot.Order? = nil
) -> TodaySnapshot {
    var snapshot = TodaySnapshot(at: date, ahead: list, calendar: Times.calendar, accountKey: accountKey)
    snapshot.order = order
    return snapshot
}

private func days(_ count: Double) -> TimeInterval { count * 86_400 }

@Suite("Snapshot: the days ahead")
struct SnapshotDaysAheadTests {
    @Test("Today's rows and count stay as before; the next days are kept apart")
    func apart() {
        let snapshot = snapshot()
        #expect(snapshot.items.map(\.id) == [Tasks.overdue.id, Tasks.today.id, Tasks.timed.id])
        #expect(snapshot.totalCount == 3)
        #expect(snapshot.ahead?.map(\.day) == [Times.today.adding(days: 1), Times.today.adding(days: 2)])
        #expect(snapshot.coveredThrough == Times.today.adding(days: 6))
    }

    @Test("Without new data, each day's tasks join on their day and turn overdue after it")
    func rollover() {
        let snapshot = snapshot()
        let thursday = snapshot.rebucketed(now: Times.at(days(1)), calendar: Times.calendar)
        #expect(thursday.items.filter { !$0.isOverdue }.map(\.id) == [Tasks.tomorrow.id])
        #expect(thursday.items.filter(\.isOverdue).count == 3)
        #expect(thursday.ahead?.flatMap(\.items).map(\.id) == ["task-friday"])
        #expect(thursday.totalCount == 4)

        let friday = snapshot.rebucketed(now: Times.at(days(2)), calendar: Times.calendar)
        #expect(friday.items.filter { !$0.isOverdue }.map(\.id) == ["task-friday"])
        #expect(friday.ahead == nil)
        // The iPhone off for days: nothing is skipped.
        let sunday = snapshot.rebucketed(now: Times.at(days(4)), calendar: Times.calendar)
        #expect(sunday.items.count == 5)
        #expect(sunday.items.allSatisfy { $0.isOverdue })
    }

    @Test("The day turns at the account's day start, also for the days ahead")
    func dayStart() {
        let snapshot = TodaySnapshot(
            at: Times.now, ahead: ahead(), calendar: Times.calendar, dayStartMinutes: 4 * 60, accountKey: accountKey)
        // 11:00 → 03:00 is still Wednesday, 05:00 is Thursday.
        let night = snapshot.rebucketed(now: Times.at(16 * 3_600), calendar: Times.calendar)
        #expect(!night.items.contains { $0.id == Tasks.tomorrow.id })
        #expect(snapshot.freshness(now: Times.at(16 * 3_600), calendar: Times.calendar) == .current)
        let morning = snapshot.rebucketed(now: Times.at(18 * 3_600), calendar: Times.calendar)
        #expect(morning.items.contains { $0.id == Tasks.tomorrow.id && !$0.isOverdue })
        #expect(snapshot.freshness(now: Times.at(18 * 3_600), calendar: Times.calendar) == .earlierDay)
    }

    @Test("Current, of an earlier day, too old; an older iPhone app's snapshot covers only its day")
    func freshness() {
        let snapshot = snapshot()
        let at = { (count: Double) in snapshot.freshness(now: Times.at(days(count)), calendar: Times.calendar) }
        #expect(at(0) == .current)
        #expect(at(1) == .earlierDay)
        #expect(at(6) == .earlierDay)
        #expect(at(7) == .outdated)
        let legacy = TodaySnapshot(generatedAt: Times.now, buckets: Tasks.buckets)
        #expect(legacy.freshness(now: Times.at(days(1)), calendar: Times.calendar) == .outdated)
        #expect(TodaySnapshot.none.freshness(now: Times.now, calendar: Times.calendar) == .current)
        #expect(
            TodaySnapshot.signedOut(at: Times.now).freshness(now: Times.at(days(9)), calendar: Times.calendar)
                == .current)
    }

    @Test("A long week is cut at the end, and the snapshot says how far it still reaches")
    func cap() {
        let many = (0..<TodaySnapshot.maximumAheadItemCount).map {
            Tasks.task("sat-\($0)", due: .allDay(Times.today.adding(days: 3)))
        }
        let snapshot = snapshot(ahead(many))
        let count = (snapshot.ahead ?? []).reduce(0) { $0 + $1.items.count }
        #expect(count == TodaySnapshot.maximumAheadItemCount)
        #expect(snapshot.coveredThrough == Times.today.adding(days: 2))
        #expect(snapshot.freshness(now: Times.at(days(3)), calendar: Times.calendar) == .outdated)
    }

    @Test("Too large for one message: the days ahead are left out before today's rows")
    func wireSize() throws {
        // As long as a title may be, so none is cut.
        let title = String(repeating: "W", count: WatchSchema.maximumTitleBytes)
        let long = { (name: String, offset: Int) in
            var task = Tasks.task(name, due: .allDay(Times.today.adding(days: offset)))
            task.title = title
            return task
        }
        let list = TodayAhead(
            tasks: (0..<30).map { long("a\($0)", 0) } + (0..<50).map { long("b\($0)", 1 + $0 % 6) },
            through: Times.today.adding(days: 6))
        let whole = snapshot(list)
        guard case let .snapshot(sent) = WatchEnvelope.decode(try WatchEnvelope.snapshot(whole).dictionary) else {
            Issue.record("Not a snapshot")
            return
        }
        #expect(sent.items == whole.items)
        #expect((sent.ahead ?? []).reduce(0) { $0 + $1.items.count } > 0)
        #expect((sent.ahead ?? []).reduce(0) { $0 + $1.items.count } < 50)
        let reaches = try #require(sent.coveredThrough)
        #expect(reaches < Times.today.adding(days: 6))
        let complete = (whole.ahead ?? []).filter { $0.day <= reaches }
        let arrived = (sent.ahead ?? []).filter { $0.day <= reaches }
        #expect(arrived == complete)
    }
}

@Suite("Snapshot: old and new apps")
struct SnapshotDaysAheadWireTests {
    @Test("The schema version stays; a round trip keeps every new field")
    func roundTrip() throws {
        let sent = snapshot(order: TodaySnapshot.Order(series: "s", number: 7))
        let envelope = try WatchEnvelope.snapshot(sent)
        #expect(WatchSchema.version == 2)
        #expect(WatchEnvelope.decode(envelope.dictionary) == .snapshot(sent))
    }

    /// The snapshot as an app from before the new fields declares it.
    private struct LegacySnapshot: Codable, Equatable {
        struct Item: Codable, Equatable {
            var id: TaskID
            var title: String
            var isOverdue: Bool
            var isCompleted: Bool
        }
        var generatedAt: Date
        var items: [Item]
        var totalCount: Int
    }

    @Test("An older Watch app reads today's rows and their count, and nothing of the next days")
    func olderWatch() throws {
        let data = try WatchMessageCoder.encode(snapshot(order: TodaySnapshot.Order(series: "s", number: 1)))
        let legacy = try WatchMessageCoder.decode(LegacySnapshot.self, from: data)
        #expect(legacy.items.map(\.id) == [Tasks.overdue.id, Tasks.today.id, Tasks.timed.id])
        #expect(legacy.totalCount == 3)
    }

    @Test("An older iPhone app's snapshot has none of them and works as before")
    func olderPhone() throws {
        let data = try WatchMessageCoder.encode(
            LegacySnapshot(
                generatedAt: Times.now,
                items: [.init(id: "a", title: "A", isOverdue: false, isCompleted: false)], totalCount: 1))
        let read = try WatchMessageCoder.decode(TodaySnapshot.self, from: data)
        #expect(read.ahead == nil && read.coveredThrough == nil && read.order == nil)
        #expect(read.items.map(\.id) == ["a"])
        // Nothing new is written for a snapshot without the new fields either.
        let written = String(decoding: try WatchMessageCoder.encode(read), as: UTF8.self)
        for key in ["ahead", "coveredThrough", "order", "\"start\""] { #expect(!written.contains(key)) }
    }

    @Test("A request is a message kind an older iPhone app ignores as malformed")
    func requestKind() throws {
        let request = WatchSnapshotRequest(requestedAt: Times.now)
        let envelope = try WatchEnvelope.snapshotRequest(request)
        #expect(envelope.schemaVersion == WatchSchema.version)
        #expect(WatchEnvelope.decode(envelope.dictionary) == .snapshotRequest(request))
    }
}

@Suite("Snapshot: which one is newer")
@MainActor
struct SnapshotOrderTests {
    private func order(_ number: Int, _ series: String = "s") -> TodaySnapshot.Order {
        TodaySnapshot.Order(series: series, number: number)
    }

    @Test("The iPhone's clock was corrected backwards: the higher number still wins")
    func correctedClock() {
        let clock = TestClock()
        let store = WatchTodayStore.inMemory(calendar: Times.calendar, now: clock.closure)
        #expect(store.receive(.snapshot(snapshot(at: Times.at(3_600), order: order(4)))))
        let corrected = snapshot(TodayAhead(tasks: [Tasks.today]), order: order(5))
        #expect(store.receive(.snapshot(corrected)))
        #expect(store.snapshot == corrected)
        // A delayed delivery, with a later time.
        #expect(!store.receive(.snapshot(snapshot(at: Times.at(7_200), order: order(3)))))
        #expect(!store.receive(.snapshot(corrected)))
        #expect(store.snapshot == corrected)
    }

    @Test("A new series (a new installation) and an updated or older iPhone app are taken when not older")
    func series() {
        let held = snapshot(order: order(900))
        #expect(snapshot(at: Times.at(60), order: order(1, "other")).supersedes(held, now: Times.now))
        // Audit G-6: numbers of two series say nothing, so an older one is not taken.
        #expect(!snapshot(at: Times.at(-60), order: order(1, "other")).supersedes(held, now: Times.now))
        #expect(snapshot(order: order(1)).supersedes(snapshot(), now: Times.now))
        // Without a number, by time as before.
        #expect(snapshot(at: Times.at(60)).supersedes(held, now: Times.now))
        #expect(!snapshot(at: Times.at(-60)).supersedes(held, now: Times.now))
        #expect(snapshot(order: order(1)).supersedes(.none, now: Times.now))
    }

    @Test("Numbers grow over restarts; a lost or unwritable count starts a new series")
    func sequence() throws {
        let storage = InMemoryWatchBridgeStorage()
        let first = WatchSnapshotSequence(storage: storage)
        let numbers = (0..<250).map { _ in first.next() }
        #expect(Set(numbers.map(\.series)).count == 1)
        #expect(zip(numbers, numbers.dropFirst()).allSatisfy { $0.number < $1.number })
        let restarted = WatchSnapshotSequence(storage: storage).next()
        #expect(restarted.series == numbers[0].series)
        #expect(restarted.number > numbers[249].number)

        let lost = WatchSnapshotSequence(storage: InMemoryWatchBridgeStorage(data: Data("damaged".utf8))).next()
        #expect(lost.series != restarted.series)

        storage.setSaveFailure(TestFailure.diskFull)
        let unsaved = WatchSnapshotSequence(storage: storage).next()
        #expect(unsaved.series != restarted.series, "Going on would repeat numbers after a restart")
    }
}

@Suite("iPhone: days ahead and snapshot requests")
struct PhoneSnapshotRequestTests {
    let transport = FakeTransport()
    let clock = TestClock()

    private func makeBridge() -> PhoneWatchBridge {
        PhoneWatchBridge(
            transport: transport, storage: InMemoryWatchBridgeStorage(), port: FakePort().port, accountKey: accountKey,
            calendar: Times.calendar, timing: .immediate, now: clock.closure)
    }

    private func request() throws -> WatchEnvelope {
        try .snapshotRequest(WatchSnapshotRequest(requestedAt: Times.now))
    }

    private func immediateSnapshots() -> [TodaySnapshot] {
        transport.drain().filter { $0.channel == .now }.compactMap { sent in
            if case let .snapshot(snapshot) = sent.envelope.decode() { return snapshot }
            return nil
        }
    }

    @Test("Published with the next days and a running number; unchanged content is not sent again")
    func publishes() async {
        let bridge = makeBridge()
        await bridge.todayChanged(ahead())
        await bridge.todayChanged(ahead())
        #expect(transport.snapshots.count == 1)
        #expect(transport.snapshots[0].ahead?.count == 2)
        await bridge.todayChanged(TodayAhead(tasks: [Tasks.today], through: Times.today.adding(days: 6)))
        let orders = transport.snapshots.compactMap(\.order)
        #expect(orders.count == 2 && orders[0].number < orders[1].number && orders[0].series == orders[1].series)
    }

    @Test("A request is answered even if nothing changed, at once when the Watch is reachable")
    func answers() async throws {
        let bridge = makeBridge()
        await bridge.todayChanged(ahead())
        transport.clear()
        await bridge.receive(try request())
        #expect(transport.snapshots.count == 1)
        #expect(immediateSnapshots().count == 1)
        // Only the answer goes out twice, not every later snapshot.
        await bridge.todayChanged(TodayAhead(tasks: [Tasks.today]))
        #expect(immediateSnapshots().isEmpty)

        transport.setReachable(false)
        await bridge.receive(try request())
        #expect(transport.snapshots.count == 1)
        #expect(immediateSnapshots().isEmpty)
    }

    @Test("Asked before the Repository reported Today: answered as soon as it does")
    func notReadyYet() async throws {
        let bridge = makeBridge()
        await bridge.receive(try request())
        #expect(transport.snapshots.isEmpty)
        await bridge.todayChanged(ahead())
        #expect(immediateSnapshots().count == 1)
    }

    @Test("The app was suspended past midnight: the answer shows the new day")
    func suspendedPastMidnight() async throws {
        let bridge = makeBridge()
        await bridge.todayChanged(ahead())
        transport.clear()
        clock.advance(by: days(1))
        await bridge.receive(try request())
        let sent = try #require(transport.snapshots.last)
        #expect(sent.items.contains { $0.id == Tasks.tomorrow.id && !$0.isOverdue })
        #expect(sent.items.first { $0.id == Tasks.today.id }?.isOverdue == true)
        #expect(sent.freshness(now: clock.now, calendar: Times.calendar) == .current)
    }

    @Test("While signed out, a request is answered with the signed-out state")
    @MainActor
    func signedOut() async throws {
        let link = PhoneWatchAccountLink(
            transport: transport, calendar: Times.calendar, timing: .immediate, now: clock.closure)
        link.signOut()
        transport.clear()
        await link.receive(try request())
        #expect(transport.snapshots.map(\.phoneAccount) == [.signedOut])
        #expect(immediateSnapshots().map(\.phoneAccount) == [.signedOut])
    }
}

@Suite("Watch: asking for a snapshot and waking up")
@MainActor
struct WatchRefreshTests {
    let clock = TestClock()

    private func makeStore(_ snapshot: TodaySnapshot = .none) -> WatchTodayStore {
        .inMemory(snapshot: snapshot, calendar: Times.calendar, now: clock.closure)
    }

    @Test("Asked without a snapshot, with an old one and one of an earlier day; not more than needed")
    func requests() {
        let waiting = makeStore()
        #expect(waiting.takeSnapshotRequest(isPhoneReachable: false) == nil)
        #expect(waiting.takeSnapshotRequest(isPhoneReachable: true) != nil)
        #expect(waiting.takeSnapshotRequest(isPhoneReachable: true) == nil, "Just asked")
        clock.advance(by: 5 * 60)
        #expect(waiting.takeSnapshotRequest(isPhoneReachable: true) != nil)

        let fresh = makeStore(snapshot(at: clock.now))
        #expect(fresh.takeSnapshotRequest(isPhoneReachable: true) == nil)
        clock.advance(by: 31 * 60)
        #expect(fresh.takeSnapshotRequest(isPhoneReachable: true) != nil)

        // 23:50, then 00:05: only 15 minutes old, but of yesterday.
        let late = makeStore(snapshot(at: Times.at(12 * 3_600 + 50 * 60)))
        clock.advance(by: Times.at(13 * 3_600 + 5 * 60).timeIntervalSince(clock.now))
        #expect(late.takeSnapshotRequest(isPhoneReachable: true) != nil)
    }

    @Test("Not while an app needs an update; a clock moved back does not stop the asking")
    func requestLimits() {
        let store = makeStore()
        store.receive(.incompatible(peerVersion: WatchSchema.version - 1))
        #expect(store.takeSnapshotRequest(isPhoneReachable: true) == nil)

        let moved = makeStore()
        #expect(moved.takeSnapshotRequest(isPhoneReachable: true) != nil)
        clock.advance(by: -days(2))
        #expect(moved.takeSnapshotRequest(isPhoneReachable: true) != nil)
    }

    @Test("Signed out on the iPhone, the Watch does not keep asking: an opened account sends its Today (audit G-7)")
    func signedOutDoesNotAsk() {
        let store = makeStore(.signedOut(at: clock.now))
        #expect(store.takeSnapshotRequest(isPhoneReachable: true) == nil)
        for _ in 0..<12 {
            clock.advance(by: 31 * 60)
            #expect(store.takeSnapshotRequest(isPhoneReachable: true) == nil)
        }
        clock.advance(by: days(1))
        #expect(store.takeSnapshotRequest(isPhoneReachable: true) == nil)
        // Signed in again: an old snapshot of the account is asked for as before.
        store.receive(.snapshot(snapshot(at: clock.now)))
        clock.advance(by: 31 * 60)
        #expect(store.takeSnapshotRequest(isPhoneReachable: true) != nil)
    }

    @Test("Out of reach, an overdue status query does not wake the app every second")
    func wakeLoop() throws {
        let store = makeStore(snapshot())
        #expect(store.complete(Tasks.today.id))
        let id = try #require(store.queue.changes.first?.id)
        _ = store.delivery(isPhoneReachable: true, force: true)
        store.receive(.ack(.received(id)))
        clock.advance(by: WatchResendPolicy.standard.statusQueryInterval + 60)
        #expect(store.delivery(isPhoneReachable: false, force: false) == nil)
        #expect(store.nextWake(isPhoneReachable: false) == 60)
        #expect(store.nextWake(isPhoneReachable: true) == 1)
    }

    @Test("The content follows the week and says how old it is")
    func content() {
        let store = makeStore(snapshot())
        #expect(store.content().freshness == .current)
        clock.advance(by: days(2))
        #expect(store.refreshDay())
        #expect(store.content().today.map(\.id) == ["task-friday"])
        #expect(store.content().freshness == .earlierDay)
        clock.advance(by: days(5))
        #expect(store.content().freshness == .outdated)
    }
}

@Suite("Watch due line: deadlines and started tasks")
struct WatchDeadlineSummaryTests {
    private func summary(
        due: Due? = nil, deadline: Int? = nil, start: Int? = nil, isOverdue: Bool = false
    ) -> WatchDueSummary {
        WatchDueSummary(
            item: TodaySnapshot.Item(
                id: "t", title: "T", due: due, isOverdue: isOverdue,
                deadline: deadline.map { Times.today.adding(days: $0) }, start: start.map { Times.today.adding(days: $0) }),
            now: Times.now, calendar: Times.calendar)
    }

    @Test("A task in Today because of its deadline says so, not Inbox")
    func deadline() {
        #expect(summary(deadline: 0) == .deadline(Times.today))
        #expect(summary(deadline: -1, isOverdue: true) == .deadline(Times.today.adding(days: -1)))
        // Due next week, but the deadline is today.
        #expect(summary(due: .allDay(Times.today.adding(days: 5)), deadline: 0) == .deadline(Times.today))
        // A due date that is here already is said first, as before.
        #expect(summary(due: .allDay(Times.today), deadline: 0) == .todayAllDay)
        #expect(summary(due: .allDay(Times.today.adding(days: -2)), deadline: 0, isOverdue: true) == .overdue(days: 2))
        #expect(summary(start: -3) == .started)
        #expect(summary() == .noDueDate)
    }

    @Test("A row without any date from an older iPhone app has started; a dictated one is in the Inbox")
    func olderPhone() {
        let content = WatchTodayContent(
            snapshot: TodaySnapshot(
                generatedAt: Times.now, items: [.init(id: "s", title: "S", due: nil, isOverdue: false)],
                accountKey: accountKey),
            queue: WatchCommandQueue(changes: [
                .init(
                    command: .createFromDictation(title: "D", taskID: "d", issuedAt: Times.now, accountKey: accountKey),
                    state: .savedOnWatch)
            ]), now: Times.now, calendar: Times.calendar)
        #expect(content.today.map(\.due) == [.started])
        #expect(content.addedToInbox.map(\.due) == [.noDueDate])
    }
}
