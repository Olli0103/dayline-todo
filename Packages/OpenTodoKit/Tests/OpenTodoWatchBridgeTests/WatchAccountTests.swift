import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoWatchBridge

// Issue #149: the Watch follows the iPhone's account. After a sign-out or an account
// switch it shows neither the previous account's Today nor sends its changes anywhere:
// changes the iPhone never received are dropped with a notice, and the iPhone never
// performs a change tagged with another account.

private let accountA = "account-a"
private let accountB = "account-b"

private func snapshot(_ account: String?, at date: Date = Times.now) -> TodaySnapshot {
    TodaySnapshot(generatedAt: date, buckets: Tasks.buckets, accountKey: account)
}

/// A stream that never yields (the tests hand Today to the bridge directly).
private func silentFeeds() -> PhoneWatchAccountLink.Feeds {
    PhoneWatchAccountLink.Feeds(
        today: AsyncStream { _ in }, completedToday: nil, statusChanges: AsyncStream { _ in })
}

// MARK: - The Watch's queue

@Suite("Watch queue: changes of another account")
struct WatchQueueAccountTests {
    func queue() -> WatchCommandQueue {
        var queue = WatchCommandQueue()
        queue.enqueue(
            .complete(Tasks.today.id, id: "a-saved", issuedAt: Times.now, accountKey: accountA), now: Times.now)
        queue.enqueue(
            .complete(Tasks.timed.id, id: "a-sent", issuedAt: Times.now, accountKey: accountA), now: Times.now)
        queue.apply(.received("a-sent"), now: Times.now)
        queue.enqueue(.createFromDictation(title: "Task x", id: "untagged", issuedAt: Times.now), now: Times.now)
        queue.enqueue(
            .complete(Tasks.overdue.id, id: "b-saved", issuedAt: Times.now, accountKey: accountB), now: Times.now)
        return queue
    }

    @Test("Another account: its changes leave; untagged ones and the account's own stay")
    func otherAccount() {
        var queue = queue()
        let dropped = queue.discardChanges(notFor: .account(accountB), now: Times.at(5))
        #expect(dropped)
        #expect(queue.changes.map(\.id) == ["untagged", "b-saved"])
        // Only the change the iPhone never received counts as not sent.
        #expect(queue.discarded == WatchDiscardedChanges(count: 1, discardedAt: Times.at(5)))
        let again = queue.discardChanges(notFor: .account(accountB), now: Times.at(6))
        #expect(!again, "Nothing left to drop")
    }

    @Test("Signed out: unassigned dictation stays local and account changes leave")
    func signedOut() {
        var queue = queue()
        let dropped = queue.discardChanges(notFor: .signedOut, now: Times.at(5))
        #expect(dropped)
        #expect(queue.changes.map(\.id) == ["untagged"])
        #expect(queue.discarded?.count == 2)
    }

    @Test("An older iPhone (no account known): nothing leaves")
    func unknown() {
        var queue = queue()
        let dropped = queue.discardChanges(notFor: .unknown, now: Times.at(5))
        #expect(!dropped)
        #expect(queue.changes.count == 4)
        #expect(queue.discarded == nil)
    }

    @Test("Notices add up until dismissed")
    func noticesAddUp() {
        var queue = queue()
        queue.discardChanges(notFor: .account(accountB), now: Times.at(5))
        queue.enqueue(
            .complete(Tasks.today.id, id: "b-new", issuedAt: Times.at(6), accountKey: accountB), now: Times.at(6))
        queue.discardChanges(notFor: .signedOut, now: Times.at(7))
        #expect(queue.discarded == WatchDiscardedChanges(count: 3, discardedAt: Times.at(7)))
        let dismissed = queue.dismissDiscarded()
        #expect(dismissed)
        #expect(queue.discarded == nil)
        let dismissedAgain = queue.dismissDiscarded()
        #expect(!dismissedAgain)
    }

    @Test("Only synced or sent changes dropped: no notice")
    func nothingUnsent() {
        var queue = WatchCommandQueue()
        queue.enqueue(.complete(Tasks.today.id, id: "a1", issuedAt: Times.now, accountKey: accountA), now: Times.now)
        queue.apply(.synced("a1"), now: Times.now)
        let dropped = queue.discardChanges(notFor: .account(accountB), now: Times.now)
        #expect(dropped)
        #expect(queue.changes.isEmpty)
        #expect(queue.discarded == nil)
    }
}

// MARK: - The Watch's store

@Suite("Watch store: follows the iPhone's account")
@MainActor
struct WatchStoreAccountTests {
    let clock = TestClock()
    let outboxStorage = InMemoryWatchBridgeStorage()
    let snapshotStorage = InMemoryWatchBridgeStorage()

    func makeStore() -> WatchTodayStore {
        WatchTodayStore(
            outbox: WatchCommandOutbox(storage: outboxStorage, now: clock.closure),
            snapshotStorage: snapshotStorage, calendar: Times.calendar, now: clock.closure)
    }

    @Test("New changes carry the account of the snapshot on screen")
    func changesAreTagged() {
        let store = makeStore()
        store.addFromDictation("Before any snapshot")
        store.receive(.snapshot(snapshot(accountA)))
        store.complete(Tasks.today.id)
        store.uncomplete(Tasks.today.id)
        store.addFromDictation("Task x")
        #expect(store.queue.changes.map(\.command.accountKey) == [nil, accountA, accountA, accountA])
        let local = store.queue.changes[0].id
        #expect(store.delivery(isPhoneReachable: true, force: true)?.commands.count == 3)
        #expect(!store.receive(.ack(.received(local))))
        #expect(makeStore().queue.changes.first?.id == local)
    }

    @Test("Signed out: Today and changes go, unsent dictation stays, nothing new is taken, the notice lasts")
    func signedOut() {
        let store = makeStore()
        store.receive(.snapshot(snapshot(accountA)))
        store.complete(Tasks.today.id)
        store.addFromDictation("Task x")
        clock.advance(by: 60)
        #expect(store.receive(.snapshot(.signedOut(at: clock.now))))

        let content = store.content()
        #expect(content.isPhoneSignedOut)
        #expect(!content.isWaitingForPhone)
        #expect(content.isTodayEmpty && content.addedToInbox.isEmpty, "Nothing of the account")
        // Audit G-12: the words dictated on the Watch stay on it, for no account, until the user decides.
        #expect(content.unassigned.map(\.item.title) == ["Task x"])
        #expect(store.queue.changes.map(\.command.accountKey) == [nil])
        #expect(content.discarded?.count == 1, "The completion")
        #expect(!store.acceptsChanges)
        #expect(!store.complete(Tasks.today.id))
        #expect(!store.addFromDictation("Task y"))
        #expect(store.delivery(isPhoneReachable: true, force: true) == nil, "Nothing to send")

        let restarted = makeStore()
        #expect(restarted.content().isPhoneSignedOut)
        #expect(restarted.discarded?.count == 1)
        restarted.dismissDiscarded()
        #expect(makeStore().discarded == nil)
    }

    @Test("Another account: its Today replaces the previous one and the previous account's changes go")
    func switched() {
        let store = makeStore()
        store.receive(.snapshot(snapshot(accountA)))
        store.complete(Tasks.today.id)
        clock.advance(by: 60)
        let other = TodaySnapshot(
            generatedAt: clock.now,
            buckets: TodayBucketing.buckets(for: [Tasks.timed], now: clock.now, calendar: Times.calendar),
            accountKey: accountB)
        store.receive(.snapshot(other))
        #expect(store.content().allRows.map(\.id) == [Tasks.timed.id])
        #expect(store.content().row(for: Tasks.today.id) == nil)
        #expect(store.queue.changes.isEmpty)
        #expect(store.discarded?.count == 1)
        #expect(store.acceptsChanges)
        store.complete(Tasks.timed.id)
        #expect(store.queue.changes.map(\.command.accountKey) == [accountB])
    }

    @Test("While no account is known, dictation stays local and task completion is unavailable")
    func olderPhone() {
        let store = makeStore()
        store.receive(.snapshot(snapshot(nil)))
        #expect(!store.complete(Tasks.today.id))
        #expect(store.addFromDictation("Synthetic task"))
        clock.advance(by: 60)
        store.receive(.snapshot(snapshot(nil, at: clock.now)))
        #expect(store.queue.changes.count == 1)
        #expect(store.queue.changes.first?.command.accountKey == nil)
        #expect(store.delivery(isPhoneReachable: true, force: true) == nil)
        #expect(store.discarded == nil)
    }

    @Test("A restart drops what the saved snapshot's account does not own (a crash between the two saves)")
    func launchDropsForeignChanges() {
        let outbox = WatchCommandOutbox(storage: outboxStorage, now: clock.closure)
        outbox.submit(.complete(Tasks.today.id, issuedAt: clock.now, accountKey: accountA))
        snapshotStorage.saveValue(snapshot(accountB))
        let store = makeStore()
        #expect(store.queue.changes.isEmpty)
        #expect(store.discarded?.count == 1)
    }

    @Test("The Watch restores legacy dictation without overlaying unassigned task changes")
    func legacyQueuePreservesOnlyDictation() {
        let outbox = WatchCommandOutbox(storage: outboxStorage, now: clock.closure)
        outbox.submit(.complete(Tasks.today.id, issuedAt: clock.now))
        outbox.submit(.createFromDictation(title: "Synthetic task", issuedAt: clock.now))
        snapshotStorage.saveValue(snapshot(accountB))
        let store = makeStore()
        #expect(store.queue.changes.map(\.command.kind) == [.createFromDictation])
        #expect(store.content().row(for: Tasks.today.id)?.isCompleted == false)
        #expect(store.discarded?.count == 1)
    }
}

// MARK: - The iPhone

@Suite("iPhone: the bridge serves one account")
struct PhoneBridgeAccountTests {
    let port = FakePort()
    let transport = FakeTransport()
    let ledger = InMemoryWatchBridgeStorage()

    func makeBridge(_ key: String? = accountA) -> PhoneWatchBridge {
        PhoneWatchBridge(
            transport: transport, storage: ledger, port: port.port, accountKey: key, calendar: Times.calendar,
            timing: .immediate, now: { Times.now })
    }

    @Test("Snapshots carry the account's key")
    func snapshotsCarryKey() async {
        let bridge = makeBridge()
        await bridge.todayChanged(Tasks.buckets)
        #expect(transport.snapshots.last?.accountKey == accountA)
        #expect(await bridge.lastSentAt == Times.now)
    }

    @Test("A command for another account is never performed, acked or recorded; the snapshot goes out again")
    func foreignCommandRefused() async {
        let bridge = makeBridge()
        await bridge.todayChanged(Tasks.buckets)
        transport.clear()
        let foreign = WatchCommand.complete(Tasks.today.id, id: "foreign", issuedAt: Times.now, accountKey: accountB)
        let own = WatchCommand.complete(Tasks.timed.id, id: "own", issuedAt: Times.now, accountKey: accountA)
        await bridge.receive(commandsEnvelope(foreign, own))
        #expect(port.performedIDs == ["own"])
        #expect(await bridge.knownCommandIDs == ["own"])
        #expect(transport.stages(of: "foreign").isEmpty)
        #expect(transport.snapshots.last?.accountKey == accountA, "The Watch learns which account is open")

        transport.clear()
        await bridge.receive(commandsEnvelope(foreign))
        #expect(port.performedIDs == ["own"])
        #expect(transport.acks().isEmpty)
        #expect(transport.snapshots.count == 1)
    }

    @Test("Closed: no snapshot, ack or ledger write any more")
    func closed() async {
        let bridge = makeBridge()
        await bridge.todayChanged(Tasks.buckets)
        let ledgerBefore = ledger.data
        bridge.close()
        #expect(bridge.isClosed)
        transport.clear()
        await bridge.todayChanged(TodayBucketing.buckets(for: [Tasks.today], now: Times.now, calendar: Times.calendar))
        await bridge.republish()
        await bridge.receive(commandsEnvelope(.complete(Tasks.today.id, id: "late", accountKey: accountA)))
        #expect(transport.drain().isEmpty)
        #expect(port.performedIDs.isEmpty)
        #expect(ledger.data == ledgerBefore)
    }
}

@Suite("iPhone: the Watch link follows the account")
@MainActor
struct PhoneWatchAccountLinkTests {
    let transport = FakeTransport()
    let portA = FakePort()
    let portB = FakePort()

    func makeLink() -> PhoneWatchAccountLink {
        PhoneWatchAccountLink(transport: transport, calendar: Times.calendar, timing: .immediate, now: { Times.now })
    }

    func account(_ key: String, _ port: FakePort) -> PhoneWatchAccountLink.Account {
        PhoneWatchAccountLink.Account(key: key, storage: InMemoryWatchBridgeStorage(), port: port.port)
    }

    @Test("Sign-out: the signed-out snapshot is the last word, also after the old bridge tries to publish")
    func signOut() async throws {
        let link = makeLink()
        link.open(account(accountA, portA), feeds: silentFeeds())
        #expect(link.state == .open(accountKey: accountA))
        let bridgeA = try #require(link.bridge)
        await bridgeA.todayChanged(Tasks.buckets)
        #expect(await link.todaySentAt() == Times.now)

        link.signOut()
        #expect(link.state == .signedOut(since: Times.now))
        #expect(link.bridge == nil)
        #expect(await link.todaySentAt() == nil)
        // A Today update of the closed account arriving late changes nothing.
        await bridgeA.todayChanged(TodayBucketing.buckets(for: [Tasks.today], now: Times.now, calendar: Times.calendar))
        let first = try #require(transport.snapshots.last)
        #expect(first.hasSameContent(as: .signedOut(at: Times.now)))
        #expect(first.generatedAt == Times.now)

        // While signed out, Watch commands are not taken in, and the Watch is told again.
        transport.clear()
        await link.receive(commandsEnvelope(.complete(Tasks.today.id, id: "a1", accountKey: accountA)))
        #expect(portA.performedIDs.isEmpty)
        #expect(transport.snapshots.map(\.phoneAccount) == [.signedOut])
        #expect(transport.snapshots.last?.supersedes(first, now: Times.now) == true, "Each has a number of its own")
        #expect(transport.acks().isEmpty)

        // Send Today Now while signed out: the signed-out state again.
        transport.clear()
        await link.republish()
        #expect(transport.snapshots.map(\.phoneAccount) == [.signedOut])
    }

    @Test("Account switch: the next account's bridge publishes its key and refuses the old account's commands")
    func switchAccount() async throws {
        let link = makeLink()
        link.open(account(accountA, portA), feeds: silentFeeds())
        let bridgeA = try #require(link.bridge)
        await bridgeA.todayChanged(Tasks.buckets)
        // AccountSession reports nil, then the new repository.
        link.signOut()
        link.open(account(accountB, portB), feeds: silentFeeds())
        #expect(bridgeA.isClosed)
        let bridgeB = try #require(link.bridge)
        await bridgeB.todayChanged(Tasks.buckets)
        #expect(transport.snapshots.map(\.phoneAccount) == [.account(accountA), .signedOut, .account(accountB)])

        await link.receive(commandsEnvelope(.complete(Tasks.today.id, id: "a1", accountKey: accountA)))
        #expect(portA.performedIDs.isEmpty)
        #expect(portB.performedIDs.isEmpty)
        await link.receive(commandsEnvelope(.complete(Tasks.today.id, id: "b1", accountKey: accountB)))
        #expect(portB.performedIDs == ["b1"])
    }

    @Test("Not told about an account yet: nothing is sent or taken in")
    func idle() async {
        let link = makeLink()
        await link.receive(commandsEnvelope(.complete(Tasks.today.id, id: "x")))
        await link.republish()
        #expect(transport.drain().isEmpty)
        #expect(link.state == .idle)
    }
}

// MARK: - End to end

/// A Watch store and the iPhone's account link, wired the way WatchConnectivity carries
/// messages (see `PairedDevices` in WatchTodayStoreTests): the iPhone's latest application
/// context and its queued acks wait until ``deliverToWatch()``; the Watch's queued command
/// transfer waits until ``flushTransfers()``.
@MainActor
final class AccountDevices {
    let clock = TestClock()
    let transport = FakeTransport()
    let outboxStorage = InMemoryWatchBridgeStorage()
    let snapshotStorage = InMemoryWatchBridgeStorage()
    let link: PhoneWatchAccountLink
    private(set) var watch: WatchTodayStore
    /// Each account's Repository.
    private(set) var ports: [String: FakePort] = [:]

    private var pendingContext: TodaySnapshot?
    private var pendingAcks: [Ack] = []
    private var queuedCommands: [WatchCommand]?

    init() {
        link = PhoneWatchAccountLink(
            transport: transport, calendar: Times.calendar, timing: .immediate, now: clock.closure)
        watch = WatchTodayStore(
            outbox: WatchCommandOutbox(storage: outboxStorage, now: clock.closure), snapshotStorage: snapshotStorage,
            calendar: Times.calendar, now: clock.closure)
    }

    func port(_ key: String) -> FakePort {
        if let port = ports[key] { return port }
        let port = FakePort()
        ports[key] = port
        return port
    }

    /// Every command any account performed.
    var performed: [String: [CommandID]] { ports.mapValues(\.performedIDs) }

    /// The iPhone opens `key`'s account (sign-in) and its Repository publishes Today.
    func signIn(_ key: String) async {
        clock.advance(by: 1)
        link.open(
            PhoneWatchAccountLink.Account(key: key, storage: InMemoryWatchBridgeStorage(), port: port(key).port),
            feeds: silentFeeds())
        await link.bridge?.todayChanged(Tasks.buckets)
        collect()
    }

    func signOut() {
        clock.advance(by: 1)
        link.signOut()
        collect()
    }

    /// The Watch sends what is due; `reachable` also delivers it at once.
    func watchSends(reachable: Bool) async {
        guard let delivery = watch.delivery(isPhoneReachable: reachable, force: true) else { return }
        if delivery.needsGuaranteedDelivery { queuedCommands = delivery.commands }
        if reachable {
            await link.receive(try! WatchEnvelope.commands(delivery.commands))
            collect()
        }
    }

    /// The system delivers the Watch's queued command transfer to the iPhone.
    func flushTransfers() async {
        guard let commands = queuedCommands else { return }
        queuedCommands = nil
        await link.receive(try! WatchEnvelope.commands(commands))
        collect()
    }

    /// The Watch gets the latest context and the queued acks.
    func deliverToWatch() {
        if let pendingContext { watch.receive(.snapshot(pendingContext)) }
        pendingContext = nil
        for ack in pendingAcks { watch.receive(.ack(ack)) }
        pendingAcks = []
    }

    private func collect() {
        for (channel, envelope) in transport.drain() {
            switch (channel, envelope.decode()) {
            case let (.latest, .snapshot(snapshot)): pendingContext = snapshot
            case let (.transfer, .ack(ack)): pendingAcks.append(ack)
            default: break
            }
        }
    }
}

@Suite("Watch and iPhone: sign-out and account switch end to end (issue #149)")
@MainActor
struct WatchAccountScenarioTests {
    let devices = AccountDevices()

    @Test("Sign-out: Today and unsent changes go, a dictated task stays; the next account gets it only if asked")
    func signOutThenAnotherAccount() async {
        await devices.signIn(accountA)
        devices.deliverToWatch()
        #expect(devices.watch.phoneAccount == .account(accountA))
        // Out of range: a completion and a dictation wait on the Watch.
        devices.watch.complete(Tasks.today.id)
        devices.watch.addFromDictation("Task for A")
        await devices.watchSends(reachable: false)

        devices.signOut()
        devices.deliverToWatch()
        #expect(devices.watch.content().isPhoneSignedOut)
        // Audit G-12: the dictated task stays on the Watch for no account; the completion goes.
        #expect(devices.watch.content().allRows.map(\.item.title) == ["Task for A"])
        #expect(devices.watch.content().unassigned.count == 1)
        #expect(devices.watch.discarded?.count == 1)
        #expect(!devices.watch.addFromDictation("While signed out"))

        // The Watch's queued transfer still reaches the iPhone, and then B signs in.
        await devices.flushTransfers()
        await devices.signIn(accountB)
        await devices.flushTransfers()
        devices.deliverToWatch()
        #expect(devices.performed.values.allSatisfy { $0.isEmpty }, "No account performed A's changes")
        #expect(devices.watch.phoneAccount == .account(accountB))
        #expect(devices.watch.content().today.map(\.id) == [Tasks.today.id, Tasks.timed.id])
        #expect(devices.watch.content().assignmentOffer?.accountKey == accountB, "B gets it only if the user agrees")

        // B's own changes sync as usual.
        devices.watch.complete(Tasks.timed.id)
        await devices.watchSends(reachable: true)
        devices.deliverToWatch()
        #expect(devices.performed[accountB]?.count == 1)
        #expect(devices.watch.queue.changes.filter { !$0.isUnassigned }.map(\.state) == [.sentToPhone])
        #expect(devices.watch.queue.unassigned.count == 1, "Still waiting for the user's word")
    }

    @Test("Switch while the Watch is away: A's queued changes reach B's iPhone first and are refused, then dropped")
    func switchBeforeWatchKnows() async {
        await devices.signIn(accountA)
        devices.deliverToWatch()
        devices.watch.complete(Tasks.today.id)
        await devices.watchSends(reachable: false)

        // Sign-out and B's sign-in happen while the Watch is away; the Watch only ever sees
        // B's snapshot (application context keeps the latest).
        devices.signOut()
        await devices.signIn(accountB)
        await devices.flushTransfers()
        #expect(devices.performed[accountB] == [], "B refuses A's change")
        #expect(devices.performed[accountA] == [])

        devices.deliverToWatch()
        #expect(devices.watch.phoneAccount == .account(accountB))
        #expect(devices.watch.queue.changes.isEmpty)
        #expect(devices.watch.discarded?.count == 1)
        devices.watch.dismissDiscarded()
        #expect(devices.watch.content().discarded == nil)
    }

    @Test("Switch with a change already on the iPhone: it stays with A and leaves the Watch without a notice")
    func switchAfterReceipt() async {
        await devices.signIn(accountA)
        devices.deliverToWatch()
        devices.watch.complete(Tasks.today.id)
        await devices.watchSends(reachable: true)
        devices.deliverToWatch()
        #expect(devices.watch.queue.changes.map(\.state) == [.sentToPhone])
        #expect(devices.performed[accountA]?.count == 1)

        devices.signOut()
        await devices.signIn(accountB)
        devices.deliverToWatch()
        #expect(devices.watch.queue.changes.isEmpty)
        #expect(devices.watch.discarded == nil, "The iPhone's sign-out warned about its unsent changes")
        #expect(devices.performed[accountB] == [])
    }

    @Test("Mixed-version peers require an update before commands can be exchanged")
    func olderWatch() async throws {
        await devices.signIn(accountB)
        var older = try WatchEnvelope.commands([])
        older.schemaVersion = WatchSchema.version - 1
        await devices.link.receive(older)
        #expect(devices.performed[accountB] == [])
        #expect(older.decode() == .incompatible(peerVersion: WatchSchema.version - 1))
    }
}

// MARK: - Settings › Apple Watch

@Suite("Settings › Apple Watch: connection and Send Today Now")
struct PhoneWatchStatusTests {
    @Test("Connection from the session's state")
    func connection() {
        #expect(PhoneWatchStatus().connection == .connecting)
        #expect(PhoneWatchStatus(isActivated: true).connection == .notPaired)
        #expect(PhoneWatchStatus(isActivated: true, isPaired: true).connection == .appNotInstalled)
        #expect(
            PhoneWatchStatus(isActivated: true, isPaired: true, isWatchAppInstalled: true).connection
                == .notReachable)
        #expect(
            PhoneWatchStatus(isActivated: true, isPaired: true, isWatchAppInstalled: true, isReachable: true)
                .connection == .reachable)
    }

    @Test("The page shows only with a paired Watch")
    func pageShown() {
        #expect(!PhoneWatchStatus().showsSettingsPage)
        #expect(!PhoneWatchStatus(isActivated: true).showsSettingsPage)
        #expect(PhoneWatchStatus(isActivated: true, isPaired: true).showsSettingsPage)
    }

    @Test("Send Today Now needs an account and the Watch app, not reachability")
    func sendToday() {
        let installed = PhoneWatchStatus(isActivated: true, isPaired: true, isWatchAppInstalled: true)
        #expect(!installed.canSendToday, "Signed out")
        var signedIn = installed
        signedIn.isSignedIn = true
        #expect(signedIn.canSendToday)
        #expect(!PhoneWatchStatus(isActivated: true, isPaired: true, isSignedIn: true).canSendToday)
    }
}
