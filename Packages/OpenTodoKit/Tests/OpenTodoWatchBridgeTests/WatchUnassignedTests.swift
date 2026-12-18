import Foundation
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoWatchBridge

// Issue P1-4 of the December 2026 audit: tasks dictated before the Watch knew an account go
// to one only after the user agreed, and can be deleted.

private func snapshot(_ account: String?, at date: Date = Times.now) -> TodaySnapshot {
    TodaySnapshot(generatedAt: date, buckets: Tasks.buckets, accountKey: account)
}

/// Every order of the previous account's three kinds of answer (audit 2).
private let lateStageOrders: [[Ack.Stage]] = [
    [.received, .synced, .rejected], [.received, .rejected, .synced], [.synced, .received, .rejected],
    [.synced, .rejected, .received], [.rejected, .received, .synced], [.rejected, .synced, .received],
]

@Suite("Watch: tasks not assigned yet")
@MainActor
struct WatchUnassignedTests {
    let clock = TestClock()
    let queueStorage = InMemoryWatchBridgeStorage()
    let snapshotStorage = InMemoryWatchBridgeStorage()

    private func makeStore() -> WatchTodayStore {
        WatchTodayStore(
            outbox: WatchCommandOutbox(storage: queueStorage, now: clock.closure), snapshotStorage: snapshotStorage,
            calendar: Times.calendar, now: clock.closure)
    }

    private func dictated(_ titles: String...) -> WatchTodayStore {
        let store = makeStore()
        for title in titles { #expect(store.addFromDictation(title)) }
        return store
    }

    @Test("Before the first snapshot: listed as not assigned, with nothing to add them to")
    func waiting() {
        let content = dictated("Buy stamps").content()
        #expect(content.unassigned.map(\.item.title) == ["Buy stamps"])
        #expect(content.unassigned.first?.unassignedCommandID != nil)
        #expect(content.addedToInbox.isEmpty)
        #expect(content.assignmentOffer == nil)
    }

    @Test("An account opens: offered, but nothing is sent until the user agrees")
    func consent() throws {
        let store = dictated("Buy stamps", "Call the plumber")
        let before = store.queue.changes
        store.receive(.snapshot(snapshot("account-a")))
        #expect(store.delivery(isPhoneReachable: true, force: true) == nil)

        let offer = try #require(store.content().assignmentOffer)
        #expect(offer == WatchAssignmentOffer(accountKey: "account-a", commandIDs: before.map(\.id)))
        #expect(store.assign(offer))
        let delivery = try #require(store.delivery(isPhoneReachable: true, force: false), "Due at once")
        #expect(delivery.commands.map(\.id) == before.map(\.id), "The same commands, applied once")
        #expect(delivery.commands.map(\.taskID) == before.map(\.taskID))
        #expect(delivery.commands.allSatisfy { $0.accountKey == "account-a" })
        #expect(store.content().unassigned.isEmpty)
        #expect(store.content().addedToInbox.count == 2)
        #expect(store.content().assignmentOffer == nil)
        #expect(makeStore().queue.changes.allSatisfy { $0.command.accountKey == "account-a" }, "Kept on disk")
    }

    @Test("An offer is for one account and the tasks it listed")
    func staleOffer() throws {
        let store = dictated("Buy stamps")
        store.receive(.snapshot(snapshot("account-a")))
        let offer = try #require(store.content().assignmentOffer)
        store.receive(.snapshot(snapshot("account-b", at: Times.at(60))))
        #expect(!store.assign(offer), "Agreed for account A, not for B")
        #expect(store.content().unassigned.count == 1)
        #expect(store.content().assignmentOffer?.accountKey == "account-b")
        store.receive(.snapshot(.signedOut(at: Times.at(120))))
        #expect(store.content().assignmentOffer == nil)
        #expect(store.content().unassigned.count == 1)
        #expect(!store.assign(offer))
        #expect(store.queue.changes.allSatisfy { $0.command.accountKey == nil })
    }

    @Test("Deleting removes the task for good; a change of an account cannot be deleted this way")
    func deletion() throws {
        let store = dictated("Buy stamps", "Call the plumber")
        let id = try #require(store.content().unassigned.first?.unassignedCommandID)
        #expect(store.deleteUnassigned(id))
        #expect(!store.deleteUnassigned(id))
        #expect(makeStore().content().unassigned.map(\.item.title) == ["Call the plumber"])

        store.receive(.snapshot(snapshot("account-a")))
        #expect(store.assign(try #require(store.content().assignmentOffer)))
        let assigned = try #require(store.queue.changes.first?.id)
        #expect(!store.deleteUnassigned(assigned))
        #expect(store.queue.changes.count == 1)
    }

    @Test("A task of no account cannot be completed")
    func noCompletion() throws {
        let store = dictated("Buy stamps")
        let task = try #require(store.queue.changes.first?.taskID)
        store.receive(.snapshot(snapshot("account-a")))
        #expect(!store.complete(task))
        #expect(!store.uncomplete(task))
        #expect(store.queue.changes.count == 1)
    }

    @Test("Begun before an account was known, saved after one appeared: still the user's decision")
    func captureAcrossFirstSnapshot() {
        let store = makeStore()
        let began = store.phoneAccount
        store.receive(.snapshot(snapshot("account-a")))
        #expect(store.capture(WatchDictation(line: "Buy stamps"), startedFor: began) == nil)
        #expect(store.content().unassigned.count == 1)
        #expect(store.content().assignmentOffer?.accountKey == "account-a")
        #expect(store.delivery(isPhoneReachable: true, force: true) == nil)
    }

    @Test("Why a task is not taken")
    func refusals() {
        let store = makeStore()
        store.receive(.snapshot(snapshot("account-a")))
        let account = store.phoneAccount
        #expect(store.capture(WatchDictation(line: "  "), startedFor: account) == .blank)
        let long = String(repeating: "word ", count: 5_000)
        #expect(store.capture(WatchDictation(line: long), startedFor: account) == .tooLong)
        store.receive(.snapshot(.signedOut(at: Times.at(120))))
        // Begun while signed out: there never was an account to add it to.
        #expect(store.capture(WatchDictation(line: "Buy stamps"), startedFor: store.phoneAccount) == .signedOut)
        #expect(store.queue.changes.isEmpty)
    }

    @Test("Begun for one account, saved after another opened: kept for no account, the user decides (audit G-12)")
    func captureAcrossAccountSwitch() throws {
        let store = makeStore()
        store.receive(.snapshot(snapshot("account-a")))
        let began = store.phoneAccount
        store.receive(.snapshot(snapshot("account-b", at: Times.at(60))))
        #expect(store.capture(WatchDictation(line: "Buy stamps"), startedFor: began) == nil)
        #expect(store.content().unassigned.map(\.item.title) == ["Buy stamps"])
        #expect(store.content().assignmentOffer?.accountKey == "account-b")
        #expect(store.delivery(isPhoneReachable: true, force: true) == nil, "Never sent to B unasked")
        #expect(makeStore().content().unassigned.count == 1, "Kept on disk")
    }

    @Test("Begun for an account, saved after the iPhone signed out: kept on the Watch (audit G-12)")
    func captureAcrossSignOut() {
        let store = makeStore()
        store.receive(.snapshot(snapshot("account-a")))
        let began = store.phoneAccount
        store.receive(.snapshot(.signedOut(at: Times.at(60))))
        #expect(store.capture(WatchDictation(line: "Buy stamps"), startedFor: began) == nil)
        #expect(store.content().unassigned.map(\.item.title) == ["Buy stamps"])
        #expect(store.content().assignmentOffer == nil, "No account to add it to yet")
        #expect(!store.acceptsChanges, "Still nothing new while signed out")
    }

    @Test("A dictated task the iPhone never received stays at a switch; other unsent changes go (audit G-12)")
    func unsentCaptureSurvivesSwitch() throws {
        let store = makeStore()
        store.receive(.snapshot(snapshot("account-a")))
        let dictation = WatchDictation("Buy stamps tomorrow", now: Times.now, calendar: Times.calendar)
        #expect(store.addFromDictation(dictation))
        #expect(store.addFromDictation("Call the plumber"))
        #expect(store.complete(Tasks.today.id))
        let received = try #require(store.queue.changes.last { $0.command.kind == .createFromDictation }?.id)
        #expect(store.receive(.ack(.received(received))), "The plumber reached A's iPhone")
        store.receive(.snapshot(snapshot("account-b", at: Times.at(60))))

        #expect(store.content().unassigned.map(\.item.title) == ["Buy stamps"])
        #expect(store.discarded?.count == 1, "Only the completion was dropped unsent")
        #expect(store.delivery(isPhoneReachable: true, force: true) == nil, "Never sent to B unasked")
        let kept = try #require(store.queue.unassigned.first)
        #expect(kept.command.recognised == dictation.recognised, "With the date its words named")

        #expect(store.assign(try #require(store.content().assignmentOffer)))
        let delivery = try #require(store.delivery(isPhoneReachable: true, force: true))
        #expect(delivery.commands.map(\.taskID) == [kept.taskID], "The same task")
        #expect(delivery.commands.map(\.id) != [kept.id], "Under B's own delivery ID: A may have it (audit 2)")
        #expect(delivery.commands.first?.accountKey == "account-b")
        #expect(delivery.commands.first?.recognised == dictation.recognised)
    }

    // MARK: Audit 2: a task the user moves to another account

    /// When the previous account's late answers reach the Watch. The iPhone sends each answer
    /// twice: queued (`transferUserInfo`, delivered even after the Watch restarted) and, while
    /// the Watch is reachable, at once (`sendMessage`).
    enum LateArrival: String, CaseIterable, Sendable {
        /// The immediate copies while the task is for no account; the queued ones after the restart.
        case immediateWhileUnassigned
        /// The immediate copies once the task was added to B; the queued ones after the restart.
        case immediateAfterAssignment
        /// Both copies after the restart.
        case bothAfterRestart
    }

    /// `ack` as WatchConnectivity hands it over.
    private func carried(_ ack: Ack) throws -> WatchInbound {
        WatchEnvelope.decode(try WatchEnvelope.ack(ack).dictionary)
    }

    @Test(
        "A's late answers never settle the task the user added to B; only B's do (audit 2)",
        arguments: lateStageOrders, LateArrival.allCases)
    func lateAnswersOfPreviousAccount(stages: [Ack.Stage], arrival: LateArrival) throws {
        let store = makeStore()
        store.receive(.snapshot(snapshot("account-a")))
        #expect(store.addFromDictation("Buy stamps"))
        let toA = try #require(store.delivery(isPhoneReachable: true, force: true)?.commands.first)
        // A's iPhone answers, but nothing arrives before it switches to B.
        let late = try stages.map { stage in
            try carried(Ack(id: toA.id, stage: stage, reason: stage == .rejected ? "forbidden" : nil))
        }
        store.receive(.snapshot(snapshot("account-b", at: Times.at(60))))
        if arrival == .immediateWhileUnassigned {
            for inbound in late { #expect(!store.receive(inbound)) }
        }
        #expect(store.assign(try #require(store.content().assignmentOffer)))
        let toB = try #require(store.delivery(isPhoneReachable: true, force: true)?.commands.first)
        #expect(toB.taskID == toA.taskID, "The same task")
        #expect(toB.accountKey == "account-b")
        #expect(toB.id != toA.id, "B's own delivery: no answer about A's can match it")
        if arrival == .immediateAfterAssignment {
            for inbound in late { #expect(!store.receive(inbound)) }
        }

        let restarted = makeStore()
        for inbound in late {
            #expect(!restarted.receive(inbound))
            if arrival == .bothAfterRestart { #expect(!restarted.receive(inbound)) }
        }
        #expect(restarted.queue.changes.map(\.id) == [toB.id])
        #expect(restarted.queue.changes.map(\.state) == [.savedOnWatch], "B has not answered")
        #expect(restarted.content().addedToInbox.map(\.change) == [.savedOnWatch])
        #expect(
            restarted.delivery(isPhoneReachable: true, force: true)?.commands.map(\.id) == [toB.id],
            "Still on its way to B")

        // Only B's own answers settle it, and A's later copies change nothing after that.
        #expect(restarted.receive(try carried(.received(toB.id))))
        #expect(restarted.queue.changes.map(\.state) == [.sentToPhone])
        #expect(restarted.receive(try carried(.synced(toB.id))))
        for inbound in late { #expect(!restarted.receive(inbound)) }
        #expect(restarted.queue.changes.map(\.state) == [.synced])
    }

    @Test("A, B, then A again: each account gets its own delivery, and only its own answers count (audit 2)")
    func backAndForth() throws {
        let store = makeStore()
        store.receive(.snapshot(snapshot("account-a")))
        #expect(store.addFromDictation("Buy stamps"))
        let toA = try #require(store.delivery(isPhoneReachable: true, force: true)?.commands.first)
        store.receive(.snapshot(snapshot("account-b", at: Times.at(60))))
        #expect(store.assign(try #require(store.content().assignmentOffer)))
        let toB = try #require(store.delivery(isPhoneReachable: true, force: true)?.commands.first)
        // B does not answer either; the iPhone goes back to A.
        store.receive(.snapshot(snapshot("account-a", at: Times.at(120))))
        let kept = try #require(store.queue.unassigned.first)
        #expect(
            kept.earlierDeliveries == [
                .init(accountKey: "account-a", commandID: toA.id), .init(accountKey: "account-b", commandID: toB.id),
            ])
        #expect(store.assign(try #require(store.content().assignmentOffer)))
        let again = try #require(store.delivery(isPhoneReachable: true, force: true)?.commands.first)
        #expect(again.id == toA.id, "A's own delivery again: A's iPhone knows it and answers with its copy")
        #expect(again.taskID == toA.taskID)
        #expect(again.accountKey == "account-a")

        let restarted = makeStore()
        for stage in Ack.Stage.allCases {
            let ack = Ack(id: toB.id, stage: stage, failure: .offline, reason: "forbidden")
            #expect(!restarted.receive(try carried(ack)), "B's answers are about B's delivery")
        }
        #expect(restarted.queue.changes.map(\.state) == [.savedOnWatch])
        #expect(restarted.receive(try carried(.received(toA.id))), "A's answers are about this copy")
        #expect(restarted.queue.changes.map(\.state) == [.sentToPhone])
    }

    @Test("Resends to the same account keep the delivery ID")
    func resendsKeepTheID() throws {
        let store = makeStore()
        store.receive(.snapshot(snapshot("account-a")))
        #expect(store.addFromDictation("Buy stamps"))
        let first = try #require(store.delivery(isPhoneReachable: true, force: true)?.commands.first)
        store.receive(.snapshot(snapshot("account-b", at: Times.at(60))))
        #expect(store.assign(try #require(store.content().assignmentOffer)))
        let toB = try #require(store.delivery(isPhoneReachable: true, force: true)?.commands.first)
        #expect(toB.id != first.id)
        clock.advance(by: 30)
        #expect(store.delivery(isPhoneReachable: true, force: false)?.commands.map(\.id) == [toB.id], "The retry")
        let restarted = makeStore().delivery(isPhoneReachable: true, force: true)
        #expect(restarted?.commands.map(\.id) == [toB.id], "After a restart")
    }

    // MARK: Audit 2 end to end, with each account's iPhone

    private func repository() -> FixtureRepository {
        FixtureRepository(tasks: Tasks.all, calendar: Times.calendar, now: { Times.now })
    }

    private func phone(
        _ account: String, _ transport: FakeTransport, _ repository: FixtureRepository
    ) -> PhoneWatchBridge {
        PhoneWatchBridge(
            transport: transport, storage: InMemoryWatchBridgeStorage(), port: fixturePort(repository),
            accountKey: account, calendar: Times.calendar, timing: .immediate, now: clock.closure)
    }

    private func dictatedTasks(in repository: FixtureRepository) async -> [TaskID] {
        await repository.inboxSnapshot().filter { $0.title == "Buy stamps" }.map(\.id)
    }

    @Test("End to end: A keeps what it stored; B gets its own delivery, and only B's answers settle it (audit 2)")
    func endToEndAcrossAccounts() async throws {
        let (transportA, transportB) = (FakeTransport(), FakeTransport())
        let (repositoryA, repositoryB) = (repository(), repository())
        let phoneA = phone("account-a", transportA, repositoryA)
        let phoneB = phone("account-b", transportB, repositoryB)
        let store = makeStore()
        store.receive(.snapshot(snapshot("account-a")))
        #expect(store.addFromDictation("Buy stamps"))
        let toA = try #require(store.delivery(isPhoneReachable: true, force: true))
        await phoneA.receive(try WatchEnvelope.commands(toA.commands))
        // A stored and synced it. Its answers, on both channels, are still on their way when
        // the iPhone switches to B.
        let fromA = transportA.drain()
        #expect(Set(fromA.map(\.channel)) == [.transfer, .now])
        store.receive(.snapshot(snapshot("account-b", at: Times.at(60))))
        #expect(store.assign(try #require(store.content().assignmentOffer)))
        let toB = try #require(store.delivery(isPhoneReachable: true, force: true))
        await phoneB.receive(try WatchEnvelope.commands(toB.commands))
        let fromB = transportB.drain()

        let restarted = makeStore()
        for sent in fromA.reversed() { #expect(!restarted.receive(sent.envelope.decode())) }
        #expect(restarted.queue.changes.map(\.state) == [.savedOnWatch])
        for sent in fromB { restarted.receive(sent.envelope.decode()) }
        #expect(restarted.queue.changes.map(\.state) == [.synced])
        for sent in fromA { #expect(!restarted.receive(sent.envelope.decode())) }

        // What each iPhone derived: its own Repository command, for the one task ID.
        let task = try #require(toA.commands.first?.taskID)
        #expect(await dictatedTasks(in: repositoryA) == [task])
        #expect(await dictatedTasks(in: repositoryB) == [task])
        #expect(await phoneA.knownCommandIDs == toA.commands.map(\.id))
        #expect(await phoneB.knownCommandIDs == toB.commands.map(\.id))
        #expect(toA.commands.map(\.id) != toB.commands.map(\.id))
    }

    @Test("End to end, back on A: the same delivery again, so A creates the task once (audit 2)")
    func endToEndBackOnTheSameAccount() async throws {
        let transportA = FakeTransport()
        let repositoryA = repository()
        let phoneA = phone("account-a", transportA, repositoryA)
        let store = makeStore()
        store.receive(.snapshot(snapshot("account-a")))
        #expect(store.addFromDictation("Buy stamps"))
        let first = try #require(store.delivery(isPhoneReachable: true, force: true))
        await phoneA.receive(try WatchEnvelope.commands(first.commands))
        _ = transportA.drain()  // A's answers are lost.
        store.receive(.snapshot(snapshot("account-b", at: Times.at(60))))
        store.receive(.snapshot(snapshot("account-a", at: Times.at(120))))
        #expect(store.assign(try #require(store.content().assignmentOffer)))

        let restarted = makeStore()
        let again = try #require(restarted.delivery(isPhoneReachable: true, force: true))
        #expect(again.commands.map(\.id) == first.commands.map(\.id))
        await phoneA.receive(try WatchEnvelope.commands(again.commands))
        for sent in transportA.drain() { restarted.receive(sent.envelope.decode()) }
        #expect(restarted.queue.changes.map(\.state) == [.synced], "A's answer about the copy it has")
        #expect(await dictatedTasks(in: repositoryA) == first.commands.map(\.taskID), "Created once")
        #expect(await phoneA.knownCommandIDs == first.commands.map(\.id))
    }
}

@Suite("Watch: a change queue that cannot be read")
@MainActor
struct WatchUnreadableQueueTests {
    let clock = TestClock()
    let storage = InMemoryWatchBridgeStorage()

    private func makeOutbox(_ storage: (any WatchBridgeStorage)? = nil) -> WatchCommandOutbox {
        WatchCommandOutbox(storage: storage ?? self.storage, now: clock.closure)
    }

    private func command(_ id: CommandID) -> WatchCommand {
        .createFromDictation(title: "Task \(id.rawValue)", id: id, issuedAt: Times.now, accountKey: fixtureAccountKey)
    }

    private func ids(_ outbox: WatchCommandOutbox) -> [CommandID] { outbox.queue.changes.map(\.id) }

    private func stored(_ commands: WatchCommand...) throws -> Data {
        var queue = WatchCommandQueue()
        for command in commands { queue.enqueue(command, now: command.issuedAt) }
        return try WatchMessageCoder.encode(queue)
    }

    @Test("Nothing stored is an empty queue, not an unreadable one")
    func missing() {
        let outbox = makeOutbox()
        #expect(ids(outbox).isEmpty)
        #expect(outbox.queue.unreadableSince == nil)
        #expect(outbox.isPersisted)
        #expect(storage.setAsideNames().isEmpty)
    }

    @Test("Not readable yet: kept, and read later, before the changes made meanwhile")
    func readableLater() {
        makeOutbox().submit(command("c1"))
        storage.setLoadFailure(TestFailure.diskFull)
        let outbox = makeOutbox()
        #expect(ids(outbox).isEmpty)
        #expect(!outbox.isPersisted)
        #expect(!outbox.retryLoading())
        storage.setLoadFailure(nil)
        #expect(outbox.retryLoading())
        #expect(ids(outbox) == ["c1"])
        #expect(outbox.isPersisted)
        #expect(outbox.queue.unreadableSince == nil)
    }

    @Test("A change made meanwhile never overwrites it: set aside, then merged back in order")
    func neverOverwritten() {
        makeOutbox().submit(command("c1"))
        storage.setLoadFailure(TestFailure.diskFull)
        let outbox = makeOutbox()
        outbox.submit(command("c2"))
        #expect(outbox.isPersisted)
        #expect(outbox.queue.unreadableSince == Times.now)
        #expect(storage.setAsideNames().count == 1)
        storage.setLoadFailure(nil)
        #expect(outbox.retryLoading())
        #expect(ids(outbox) == ["c1", "c2"])
        #expect(outbox.queue.unreadableSince == nil)
        #expect(storage.setAsideNames().isEmpty)
        #expect(ids(makeOutbox()) == ["c1", "c2"])
    }

    @Test("It cannot be set aside either: the new change stays in memory, the file stays as it is")
    func cannotSetAside() {
        makeOutbox().submit(command("c1"))
        let stored = storage.data
        storage.setLoadFailure(TestFailure.diskFull)
        storage.setSetAsideFailure(TestFailure.diskFull)
        let outbox = makeOutbox()
        outbox.submit(command("c2"))
        #expect(!outbox.isPersisted)
        #expect(storage.data == stored)
        storage.setLoadFailure(nil)
        #expect(outbox.retryLoading())
        #expect(outbox.isPersisted)
        #expect(ids(makeOutbox()) == ["c1", "c2"])
    }

    @Test("Damaged: set aside at once, said until dismissed, and the copy is kept")
    func damaged() throws {
        let damaged = InMemoryWatchBridgeStorage(data: Data("{ half a file".utf8))
        let outbox = makeOutbox(damaged)
        #expect(outbox.queue.unreadableSince == Times.now)
        #expect(outbox.isPersisted)
        outbox.submit(command("c2"))
        let restarted = makeOutbox(damaged)
        #expect(ids(restarted) == ["c2"])
        #expect(restarted.queue.unreadableSince == Times.now)
        restarted.dismissUnreadable()
        #expect(makeOutbox(damaged).queue.unreadableSince == nil)
        let name = try #require(damaged.setAsideNames().first)
        #expect(try damaged.loadSetAside(name) == Data("{ half a file".utf8))
    }

    @Test("A recovered copy whose changes cannot be saved is not deleted")
    func recoveryNeedsSaving() throws {
        makeOutbox().submit(command("c1"))
        try storage.setAside()
        storage.setSaveFailure(TestFailure.diskFull)
        #expect(ids(makeOutbox()) == ["c1"])
        #expect(storage.setAsideNames().count == 1)
        storage.setSaveFailure(nil)
        #expect(ids(makeOutbox()) == ["c1"])
        #expect(storage.setAsideNames().isEmpty)
    }

    @Test("Recovered changes of another account are never sent: a dictated task waits for the user, the rest go")
    func otherAccount() {
        let outbox = makeOutbox()
        outbox.submit(command("c1"))
        outbox.submit(.complete(Tasks.today.id, id: "c2", issuedAt: Times.now, accountKey: fixtureAccountKey))
        storage.setLoadFailure(TestFailure.diskFull)
        let store = WatchTodayStore(
            outbox: makeOutbox(), snapshotStorage: InMemoryWatchBridgeStorage(), calendar: Times.calendar,
            now: clock.closure)
        store.receive(.snapshot(snapshot("another-account")))
        storage.setLoadFailure(nil)
        #expect(store.refreshDay())
        #expect(store.queue.unassigned.map(\.id) == ["c1"])
        #expect(store.queue.changes.count == 1)
        #expect(store.discarded?.count == 1, "The completion")
        #expect(store.delivery(isPhoneReachable: true, force: true) == nil)
    }

    @Test("Recovered changes go where their time puts them, not in front of newer ones (audit G-10)")
    func recoveredInTimeOrder() throws {
        let task = Tasks.today.id
        // Two copies whose names sort against their times: the Watch's clock was set back
        // between the two, so the copy with the later change comes first.
        try storage.save(stored(.complete(task, id: "late", issuedAt: Times.at(120), accountKey: fixtureAccountKey)))
        try storage.setAside()
        try storage.save(stored(command("early")))
        try storage.setAside()
        // The queue on disk: a reopen made between them.
        try storage.save(stored(.uncomplete(task, id: "middle", issuedAt: Times.at(60), accountKey: fixtureAccountKey)))

        let outbox = makeOutbox()
        #expect(ids(outbox) == ["early", "middle", "late"])
        #expect(storage.setAsideNames().isEmpty)
        #expect(outbox.queue.isCompleted(task, base: false), "The latest change wins: completed at 120")
        let delivery = try #require(outbox.delivery(isPhoneReachable: true, force: true, forAccount: fixtureAccountKey))
        #expect(delivery.commands.map(\.id) == ["early", "middle", "late"], "The iPhone applies them in time order")
        #expect(ids(makeOutbox()) == ["early", "middle", "late"], "Saved in that order")
    }

    @Test("Read later, a stored change newer than one made meanwhile goes after it")
    func storedAfterMeanwhile() throws {
        try storage.save(
            stored(.complete(Tasks.today.id, id: "stored", issuedAt: Times.at(120), accountKey: fixtureAccountKey)))
        storage.setLoadFailure(TestFailure.diskFull)
        storage.setSetAsideFailure(TestFailure.diskFull)
        let outbox = makeOutbox()
        outbox.submit(command("meanwhile"))
        storage.setLoadFailure(nil)
        #expect(outbox.retryLoading())
        #expect(ids(outbox) == ["meanwhile", "stored"])
    }

    @Test("A copy that never becomes readable goes after its lifetime, and the notice with it (audit G-11)")
    func expiredCopy() throws {
        let damaged = InMemoryWatchBridgeStorage(data: Data("{ half a file".utf8), now: clock.closure)
        #expect(makeOutbox(damaged).queue.unreadableSince == Times.now)
        #expect(damaged.setAsideNames().count == 1)

        clock.advance(by: WatchCommandOutbox.setAsideLifetime - 60)
        #expect(makeOutbox(damaged).queue.unreadableSince == Times.now)
        #expect(damaged.setAsideNames().count == 1, "Still tried at every launch")

        clock.advance(by: 120)
        let outbox = makeOutbox(damaged)
        #expect(damaged.setAsideNames().isEmpty)
        #expect(outbox.queue.unreadableSince == nil)
        #expect(makeOutbox(damaged).queue.unreadableSince == nil, "Saved")
    }

    @Test("An old copy that can be read by now is taken over, not dropped")
    func oldReadableCopy() throws {
        let copies = InMemoryWatchBridgeStorage(now: clock.closure)
        try copies.save(stored(command("c1")))
        try copies.setAside()
        clock.advance(by: WatchCommandOutbox.setAsideLifetime * 2)
        #expect(ids(makeOutbox(copies)) == ["c1"])
        #expect(copies.setAsideNames().isEmpty)
    }

    @Test("A file copy's name says when it was set aside")
    func fileCopyDate() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = FileWatchBridgeStorage(fileURL: folder.appendingPathComponent("watch-outbox.json"))
        try file.save(Data("one".utf8))
        let before = Date()
        try file.setAside()
        let name = try #require(file.setAsideNames().first)
        let date = try #require(file.setAsideDate(name))
        #expect(abs(date.timeIntervalSince(before)) < 5)
        #expect(file.setAsideDate("watch-outbox.json.unreadable-not-a-time") == nil)
        #expect(file.setAsideDate("other.json") == nil)
    }

    @Test("Files: a copy next to the queue, found again at the next launch")
    func files() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = FileWatchBridgeStorage(fileURL: folder.appendingPathComponent("watch-outbox.json"))
        #expect(file.setAsideNames().isEmpty)
        try file.setAside()
        try file.save(Data("one".utf8))
        try file.setAside()
        #expect(try file.load() == nil)
        try file.save(Data("two".utf8))
        try file.setAside()
        let names = file.setAsideNames()
        #expect(names.count == 2)
        let copies = try names.map { try file.loadSetAside($0) }
        #expect(Set(copies) == [Data("one".utf8), Data("two".utf8)])
        try file.removeSetAside(names[0])
        #expect(file.setAsideNames() == [names[1]])
        #expect(throws: (any Error).self) { try file.loadSetAside("../other.json") }

        // A folder in the file's place: it exists, but reading it fails.
        try FileManager.default.createDirectory(at: file.fileURL, withIntermediateDirectories: true)
        let outbox = makeOutbox(file)
        #expect(!outbox.isPersisted)
        outbox.submit(command("c1"))
        #expect(outbox.isPersisted)
        #expect(ids(makeOutbox(file)) == ["c1"])
    }
}
