import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoWatchBridge

/// A snapshot of the test tasks as the iPhone builds it at `date`.
private func phoneSnapshot(at date: Date = Times.now, applied: [CommandID] = []) -> TodaySnapshot {
    TodaySnapshot(generatedAt: date, buckets: Tasks.buckets, appliedCommandIDs: applied, accountKey: fixtureAccountKey)
}

@Suite("Watch Today store")
@MainActor
struct WatchTodayStoreTests {
    let clock = TestClock()
    let outboxStorage = InMemoryWatchBridgeStorage()
    let snapshotStorage = InMemoryWatchBridgeStorage()

    /// A store on the shared storages; a second call is a restarted Watch app.
    func makeStore() -> WatchTodayStore {
        WatchTodayStore(
            outbox: WatchCommandOutbox(storage: outboxStorage, now: clock.closure),
            snapshotStorage: snapshotStorage, calendar: Times.calendar, now: clock.closure)
    }

    @Test("Waiting for iPhone until the first snapshot; the last snapshot survives a restart")
    func snapshotPersists() {
        let store = makeStore()
        #expect(store.snapshot.isPlaceholder)
        #expect(store.content().isWaitingForPhone)
        #expect(store.receive(.snapshot(phoneSnapshot())))
        #expect(!store.content().isWaitingForPhone)
        let restarted = makeStore()
        #expect(restarted.snapshot == phoneSnapshot())
        #expect(restarted.content().today.map(\.id) == [Tasks.today.id, Tasks.timed.id])
    }

    @Test("Older snapshots (a delayed delivery) and repeats are ignored")
    func olderSnapshotIgnored() {
        let store = makeStore()
        store.receive(.snapshot(phoneSnapshot(at: Times.at(60))))
        #expect(!store.receive(.snapshot(phoneSnapshot(at: Times.now))))
        #expect(!store.receive(.snapshot(phoneSnapshot(at: Times.at(60)))))
        #expect(store.snapshot.generatedAt == Times.at(60))
        #expect(makeStore().snapshot.generatedAt == Times.at(60))
    }

    @Test("A damaged snapshot file shows Waiting for iPhone; a failed save is reported")
    func damagedAndFailedSave() {
        let damaged = InMemoryWatchBridgeStorage(data: Data("not json".utf8))
        let store = WatchTodayStore(
            outbox: .inMemory(now: clock.closure), snapshotStorage: damaged, calendar: Times.calendar,
            now: clock.closure)
        #expect(store.snapshot.isPlaceholder)
        damaged.setSaveFailure(TestFailure.diskFull)
        #expect(store.receive(.snapshot(phoneSnapshot())))
        #expect(!store.isSnapshotPersisted)
        // Still shown.
        #expect(!store.content().isWaitingForPhone)
        damaged.setSaveFailure(nil)
        store.receive(.snapshot(phoneSnapshot(at: Times.at(1))))
        #expect(store.isSnapshotPersisted)
    }

    @Test("A message from another schema version keeps the last Today and asks for the update")
    func incompatiblePhone() throws {
        let store = makeStore()
        store.receive(.snapshot(phoneSnapshot()))
        store.complete(Tasks.today.id)
        // A snapshot from an iPhone app with an older schema: not used.
        let old = WatchEnvelope(
            schemaVersion: WatchSchema.version - 1, kind: .snapshot,
            body: try WatchMessageCoder.encode(TodaySnapshot(generatedAt: Times.at(60), items: [])))
        #expect(!store.receive(old.decode()))
        #expect(store.updateNotice == .updatePhone)
        #expect(store.snapshot == phoneSnapshot())
        #expect(store.queue.changes.map(\.state) == [.savedOnWatch])
        // A newer iPhone app: this Watch is the one to update.
        store.receive(.incompatible(peerVersion: WatchSchema.version + 1))
        #expect(store.updateNotice == .updateWatch)
        // Malformed messages change nothing; the next compatible message clears the notice.
        store.receive(.malformed)
        #expect(store.updateNotice == .updateWatch)
        store.receive(.snapshot(phoneSnapshot(at: Times.at(120))))
        #expect(store.updateNotice == nil)
    }

    @Test("Changes on the Watch: complete, undo, dictation trimmed, blank refused")
    func changes() throws {
        let store = makeStore()
        store.receive(.snapshot(phoneSnapshot()))
        #expect(store.complete(Tasks.today.id))
        #expect(try #require(store.content().row(for: Tasks.today.id)).isCompleted)
        #expect(store.uncomplete(Tasks.today.id))
        #expect(try #require(store.content().row(for: Tasks.today.id)).isCompleted == false)
        #expect(!store.addFromDictation("   \n"))
        #expect(store.addFromDictation("  Buy stamps  "))
        #expect(store.content().addedToInbox.map(\.item.title) == ["Buy stamps"])
        #expect(store.queue.changes.map(\.command.kind) == [.complete, .uncomplete, .createFromDictation])
        #expect(store.queue.changes.allSatisfy { $0.command.issuedAt == Times.now })
        // Everything unconfirmed goes out in one batch, oldest first, guaranteed.
        let delivery = try #require(store.delivery(isPhoneReachable: false, force: true))
        #expect(delivery.commands.map(\.kind) == [.complete, .uncomplete, .createFromDictation])
        #expect(delivery.needsGuaranteedDelivery)
        // And survives a restart.
        #expect(makeStore().queue == store.queue)
    }

    @Test("Midnight: the list re-buckets without new data")
    func midnight() throws {
        let store = makeStore()
        store.receive(.snapshot(phoneSnapshot()))
        clock.advance(by: 13 * 3_600 - 30)  // 11 March, 23:59:30
        #expect(!store.refreshDay())
        #expect(store.content().today.map(\.id) == [Tasks.today.id, Tasks.timed.id])
        // The next wake-up is at midnight, not a minute later.
        #expect(store.nextWake(isPhoneReachable: true) == 30)
        #expect(store.nextDayStart == Times.at(13 * 3_600))
        clock.advance(by: 30)
        #expect(store.refreshDay())
        #expect(store.day == Times.today.adding(days: 1))
        let content = store.content()
        #expect(content.today.isEmpty)
        #expect(content.overdue.map(\.id) == [Tasks.overdue.id, Tasks.today.id, Tasks.timed.id])
        #expect(try #require(content.row(for: Tasks.today.id)).due == .overdue(days: 1))
        #expect(!store.refreshDay())
    }

    @Test("A new day lets yesterday's synced changes go once a snapshot shows them")
    func newDayPrunes() throws {
        let store = makeStore()
        store.receive(.snapshot(phoneSnapshot()))
        store.complete(Tasks.today.id)
        let id = try #require(store.queue.changes.first?.id)
        store.receive(.ack(.received(id)))
        store.receive(.ack(.synced(id)))
        store.receive(.snapshot(phoneSnapshot(applied: [id])))
        clock.advance(by: 86_400)
        #expect(store.refreshDay())
        #expect(store.queue.changes.isEmpty)
        #expect(makeStore().queue.changes.isEmpty)
    }

    @Test("Wake-ups: the earliest of a due resend, midnight and one minute")
    func nextWake() {
        let store = makeStore()
        #expect(store.nextWake(isPhoneReachable: true) == 60)
        #expect(store.nextWake(maximumWait: 3_600, isPhoneReachable: true) == 3_600)
        store.receive(.snapshot(phoneSnapshot()))
        store.complete(Tasks.today.id)
        // New commands are due at once (a second at least).
        #expect(store.nextWake(isPhoneReachable: true) == 1)
        _ = store.delivery(isPhoneReachable: true, force: true)
        // Then the first retry after 30 s.
        #expect(store.nextWake(isPhoneReachable: true) == 30)
    }
}

// MARK: - Watch and iPhone together

/// A Watch and an iPhone connected the way WatchConnectivity connects them, with the
/// situations the tests switch on: out of range, the iPhone app not running, either app
/// restarted. Both apps keep their state in storage that survives a restart.
///
/// - Watch → iPhone: the Watch's delivery goes as an immediate message when in range
///   and the iPhone app runs, and, when it holds unconfirmed commands, as the one queued
///   transfer (replacing the previous one, as `WatchConnectivityLink` does), delivered by
///   ``flushTransfers()`` once in range and the iPhone app runs.
/// - iPhone → Watch: acks (queued and, when in range, immediate) and the application
///   context, delivered by ``deliverToWatch()`` while in range (the Watch app gets the
///   latest context and the queued transfers when it runs; immediate messages out of range
///   are lost).
@MainActor
final class PairedDevices {
    let clock = TestClock()
    let port = FakePort()
    let outboxStorage = InMemoryWatchBridgeStorage()
    let snapshotStorage = InMemoryWatchBridgeStorage()
    let ledgerStorage = InMemoryWatchBridgeStorage()
    let phoneTransport = FakeTransport()

    private(set) var watch: WatchTodayStore
    /// `nil` while the iPhone app is not running.
    private(set) var phone: PhoneWatchBridge?
    /// WCSession reachability (both in range).
    private(set) var isInRange = true

    /// The Watch's queued command transfer, not yet delivered.
    private var queuedCommands: [WatchCommand]?
    /// iPhone → Watch messages not yet delivered (queued acks, latest context).
    private var pendingAcks: [Ack] = []
    private var pendingContext: TodaySnapshot?

    /// Every state the Watch showed for each change, in order (repeats folded).
    private(set) var shownStates: [CommandID: [SyncState]] = [:]

    init() {
        watch = Self.makeWatch(clock: clock, outbox: outboxStorage, snapshots: snapshotStorage)
        phone = makePhone()
    }

    private static func makeWatch(
        clock: TestClock, outbox: InMemoryWatchBridgeStorage, snapshots: InMemoryWatchBridgeStorage
    ) -> WatchTodayStore {
        WatchTodayStore(
            outbox: WatchCommandOutbox(storage: outbox, now: clock.closure), snapshotStorage: snapshots,
            calendar: Times.calendar, now: clock.closure)
    }

    private func makePhone() -> PhoneWatchBridge {
        PhoneWatchBridge(
            transport: phoneTransport, storage: ledgerStorage, port: port.port, accountKey: fixtureAccountKey, calendar: Times.calendar,
            timing: .immediate, now: clock.closure)
    }

    // MARK: Situations

    func setInRange(_ inRange: Bool) async {
        isInRange = inRange
        phoneTransport.setReachable(inRange)
        // The Watch sends its whole queue when reachability changes.
        if inRange { await watchSends(force: true) }
    }

    /// The Watch app is terminated and launched again: state from disk, then the
    /// launch-time send of everything unconfirmed.
    func restartWatch() async {
        watch = Self.makeWatch(clock: clock, outbox: outboxStorage, snapshots: snapshotStorage)
        recordStates()
        await watchSends(force: true)
    }

    /// The iPhone app is terminated (or not launched yet).
    func terminatePhone() {
        phone = nil
    }

    /// The iPhone app starts (`PhoneWatchLink.start`): ledger from disk, then the progress
    /// check that `run()` does first.
    func launchPhone(today: TodayBuckets = Tasks.buckets) async {
        let phone = makePhone()
        self.phone = phone
        await phone.todayChanged(today)
        await phone.refreshProgress()
        collectFromPhone()
    }

    // MARK: Traffic

    /// What the Watch sends now (at launch, after a change, on reachability: `force`;
    /// on the periodic wake-up: not).
    func watchSends(force: Bool) async {
        guard let delivery = watch.delivery(isPhoneReachable: isInRange, force: force) else { return }
        if delivery.needsGuaranteedDelivery { queuedCommands = delivery.commands }
        if isInRange, let phone {
            await phone.receive(try! WatchEnvelope.commands(delivery.commands))
            collectFromPhone()
        }
    }

    /// The system delivers the Watch's queued transfer.
    func flushTransfers() async {
        guard isInRange, let phone, let commands = queuedCommands else { return }
        queuedCommands = nil
        await phone.receive(try! WatchEnvelope.commands(commands))
        collectFromPhone()
    }

    /// The iPhone's Repository publishes a new Today list (for example without a task the
    /// Watch completed).
    func phoneToday(_ tasks: [TaskItem]) async {
        guard let phone else { return }
        await phone.todayChanged(TodayBucketing.buckets(for: tasks, now: clock.now, calendar: Times.calendar))
        collectFromPhone()
    }

    /// The iPhone's repository reports the server's confirmation (or another outcome).
    func server(_ progress: CommandProgress, for id: CommandID) async {
        port.setProgress(progress, of: id)
        guard let phone else { return }
        await phone.refreshProgress()
        collectFromPhone()
    }

    /// Takes what the iPhone handed to WatchConnectivity.
    private func collectFromPhone() {
        for (channel, envelope) in phoneTransport.drain() {
            switch (channel, envelope.decode()) {
            case let (.transfer, .ack(ack)): pendingAcks.append(ack)
            case let (.now, .ack(ack)) where isInRange: pendingAcks.append(ack)
            case let (.latest, .snapshot(snapshot)): pendingContext = snapshot
            default: break
            }
        }
    }

    /// Delivers to the Watch what is waiting for it, if in range.
    func deliverToWatch() {
        guard isInRange else { return }
        if let pendingContext { watch.receive(.snapshot(pendingContext)) }
        pendingContext = nil
        for ack in pendingAcks { watch.receive(.ack(ack)) }
        pendingAcks = []
        recordStates()
    }

    /// Acks lost on the way (both channels).
    func dropPendingAcks() {
        pendingAcks = []
    }

    func recordStates() {
        for change in watch.queue.changes where shownStates[change.id]?.last != change.state {
            shownStates[change.id, default: []].append(change.state)
        }
    }

    func state(of id: CommandID) -> SyncState? {
        watch.queue.changes.first { $0.id == id }?.state
    }

    /// The Watch's most recent change.
    var lastChangeID: CommandID {
        watch.queue.changes.last!.id
    }
}

@Suite("Watch and iPhone: sync states end to end")
@MainActor
struct WatchPhoneScenarioTests {
    let devices = PairedDevices()

    /// Every change reaches "Synced" exactly once, through the three states in order.
    func expectSyncedOnce(_ id: CommandID, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(devices.shownStates[id] == [.savedOnWatch, .sentToPhone, .synced], sourceLocation: sourceLocation)
        #expect(devices.port.performedIDs.filter { $0 == id }.count == 1, sourceLocation: sourceLocation)
    }

    func complete(_ task: TaskItem) async -> CommandID {
        devices.watch.complete(task.id)
        devices.recordStates()
        await devices.watchSends(force: true)
        return devices.lastChangeID
    }

    @Test("In range: Saved on Watch, Sent to iPhone, Synced; duplicate deliveries change nothing")
    func inRange() async {
        await devices.launchPhone()
        devices.deliverToWatch()
        #expect(devices.watch.snapshot.items.map(\.id).contains(Tasks.today.id))
        let id = await complete(Tasks.today)
        // The Repository's Today list no longer has the completed task.
        await devices.phoneToday(Tasks.all.filter { $0.id != Tasks.today.id })
        // The queued transfer arrives after the immediate message: a duplicate.
        await devices.flushTransfers()
        devices.deliverToWatch()
        #expect(devices.state(of: id) == .sentToPhone)
        await devices.server(.synced, for: id)
        devices.deliverToWatch()
        expectSyncedOnce(id)
        // The snapshot after the change lists it as applied: the iPhone's state is shown.
        #expect(devices.watch.snapshot.appliedCommandIDs == [id])
        #expect(devices.watch.content().row(for: Tasks.today.id)?.isCompleted == true)
    }

    @Test("iPhone out of range: changes stay Saved on Watch, then sync once in range, in Watch order")
    func outOfRange() async {
        await devices.launchPhone()
        devices.deliverToWatch()
        await devices.setInRange(false)
        let first = await complete(Tasks.today)
        devices.watch.addFromDictation("Buy stamps")
        devices.recordStates()
        await devices.watchSends(force: true)
        let second = devices.lastChangeID
        // Retries while out of range go nowhere; the queue keeps one transfer.
        devices.clock.advance(by: 31)
        await devices.watchSends(force: false)
        devices.deliverToWatch()
        #expect(devices.state(of: first) == .savedOnWatch)
        #expect(devices.state(of: second) == .savedOnWatch)
        #expect(devices.port.performedIDs.isEmpty)

        await devices.setInRange(true)
        await devices.flushTransfers()
        devices.deliverToWatch()
        #expect(devices.port.performedIDs == [first, second])
        await devices.server(.synced, for: first)
        await devices.server(.synced, for: second)
        devices.deliverToWatch()
        expectSyncedOnce(first)
        expectSyncedOnce(second)
    }

    @Test("Watch restarted: pending changes and the last Today survive and still sync once")
    func watchRestarted() async {
        await devices.launchPhone()
        devices.deliverToWatch()
        await devices.setInRange(false)
        let pending = await complete(Tasks.today)
        await devices.setInRange(true)
        devices.deliverToWatch()
        #expect(devices.state(of: pending) == .sentToPhone)
        let another = await complete(Tasks.timed)
        // Terminated before the iPhone answered the second change.
        devices.dropPendingAcks()

        await devices.restartWatch()
        #expect(devices.watch.snapshot.items.map(\.id).contains(Tasks.timed.id))
        #expect(devices.state(of: pending) == .sentToPhone)
        #expect(devices.watch.content().row(for: Tasks.timed.id)?.isCompleted == true)
        // The launch-time send repeats the second change; the iPhone acks it again.
        devices.deliverToWatch()
        #expect(devices.state(of: another) == .sentToPhone)
        await devices.server(.synced, for: pending)
        await devices.server(.synced, for: another)
        devices.deliverToWatch()
        expectSyncedOnce(pending)
        expectSyncedOnce(another)
    }

    @Test("iPhone app terminated after receipt: Synced arrives after its next start")
    func phoneTerminatedAfterReceipt() async {
        await devices.launchPhone()
        devices.deliverToWatch()
        let id = await complete(Tasks.today)
        devices.deliverToWatch()
        #expect(devices.state(of: id) == .sentToPhone)
        devices.terminatePhone()
        // The server confirms what the iPhone sent before it was terminated; the next
        // start's progress check finds it and acks.
        devices.port.setProgress(.synced, of: id)
        await devices.launchPhone()
        devices.deliverToWatch()
        expectSyncedOnce(id)
    }

    @Test("Acks lost on the way: the Watch's status query repairs them")
    func lostAcks() async {
        await devices.launchPhone()
        devices.deliverToWatch()
        let id = await complete(Tasks.today)
        devices.deliverToWatch()
        await devices.server(.synced, for: id)
        devices.dropPendingAcks()
        #expect(devices.state(of: id) == .sentToPhone)
        // Asked again after the status query interval, by immediate message.
        devices.clock.advance(by: WatchResendPolicy.standard.statusQueryInterval + 1)
        await devices.watchSends(force: false)
        devices.deliverToWatch()
        expectSyncedOnce(id)
    }

    @Test("iPhone app not running: the queued transfer delivers the change when it starts")
    func phoneNotRunning() async {
        await devices.launchPhone()
        devices.deliverToWatch()
        devices.terminatePhone()
        let id = await complete(Tasks.today)
        await devices.flushTransfers()
        devices.deliverToWatch()
        #expect(devices.state(of: id) == .savedOnWatch)
        await devices.launchPhone()
        await devices.flushTransfers()
        devices.deliverToWatch()
        #expect(devices.state(of: id) == .sentToPhone)
        await devices.server(.synced, for: id)
        devices.deliverToWatch()
        expectSyncedOnce(id)
    }

    @Test("A sync failure shows Not synced until the iPhone's retry succeeds")
    func failureThenSynced() async {
        await devices.launchPhone()
        devices.deliverToWatch()
        let id = await complete(Tasks.today)
        devices.deliverToWatch()
        await devices.server(.failed(.offline), for: id)
        devices.deliverToWatch()
        #expect(devices.state(of: id) == .failed(.offline))
        await devices.server(.pending, for: id)
        await devices.server(.synced, for: id)
        devices.deliverToWatch()
        #expect(devices.shownStates[id] == [.savedOnWatch, .sentToPhone, .failed(.offline), .synced])
        #expect(devices.port.performedIDs == [id])
    }
}
