import Foundation
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoWatchBridge

// Audit 3: a task dictated on the Watch is called saved, and sent, only once it is on disk.
// Before, a failed write or a missing Application Support folder left it in memory only, while
// the Watch confirmed it, closed the page and sent it.

private func snapshot(_ account: String?, at date: Date = Times.now) -> TodaySnapshot {
    TodaySnapshot(generatedAt: date, buckets: Tasks.buckets, accountKey: account)
}

/// A folder that cannot be found until the test says so: Application Support, as
/// `FileManager` may fail to give it.
private final class Folder: Sendable {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("watch-folder-\(UUID().uuidString)", isDirectory: true)
    private let isFound = Mutex(false)

    func setFound(_ found: Bool) {
        isFound.withLock { $0 = found }
    }

    func storage(named name: String) -> LocatedFileWatchBridgeStorage {
        LocatedFileWatchBridgeStorage(named: name) { try self.locate() }
    }

    private func locate() throws -> URL {
        guard isFound.withLock({ $0 }) else { throw CocoaError(.fileNoSuchFile) }
        return url
    }
}

/// A storage whose save writes and then reports a failure: the outcome the Watch cannot know.
private final class WritesThenFails: WatchBridgeStorage {
    let stored = InMemoryWatchBridgeStorage()
    private let failsAfterWriting = Mutex(false)

    func setFailsAfterWriting(_ fails: Bool) {
        failsAfterWriting.withLock { $0 = fails }
    }

    func load() throws -> Data? { try stored.load() }
    func save(_ data: Data) throws {
        try stored.save(data)
        if failsAfterWriting.withLock({ $0 }) { throw TestFailure.diskFull }
    }
    func setAside() throws { try stored.setAside() }
    func setAsideNames() -> [String] { stored.setAsideNames() }
    func setAsideDate(_ name: String) -> Date? { stored.setAsideDate(name) }
    func loadSetAside(_ name: String) throws -> Data { try stored.loadSetAside(name) }
    func removeSetAside(_ name: String) throws { try stored.removeSetAside(name) }
}

@Suite("Watch: a dictated task is saved before it counts as saved (audit 3)")
@MainActor
struct WatchCaptureDurabilityTests {
    let clock = TestClock()
    let queueStorage = InMemoryWatchBridgeStorage()
    let snapshotStorage = InMemoryWatchBridgeStorage()
    let stamps = WatchDictation(line: "Buy stamps")

    /// A store on the shared storages; a second call is a restarted Watch app.
    private func makeStore(queue: (any WatchBridgeStorage)? = nil) -> WatchTodayStore {
        WatchTodayStore(
            outbox: WatchCommandOutbox(storage: queue ?? queueStorage, now: clock.closure),
            snapshotStorage: snapshotStorage, calendar: Times.calendar, now: clock.closure)
    }

    private func phone(_ transport: FakeTransport, _ repository: FixtureRepository) -> PhoneWatchBridge {
        PhoneWatchBridge(
            transport: transport, storage: InMemoryWatchBridgeStorage(), port: fixturePort(repository),
            accountKey: "account-a", calendar: Times.calendar, timing: .immediate, now: clock.closure)
    }

    private func repository() -> FixtureRepository {
        FixtureRepository(tasks: Tasks.all, calendar: Times.calendar, now: { Times.now })
    }

    private func tasks(titled title: String, in repository: FixtureRepository) async -> [TaskID] {
        await repository.inboxSnapshot().filter { $0.title == title }.map(\.id)
    }

    @Test("The outbox says what became of a change: saved, in memory only, not saved, or a duplicate")
    func outboxOutcomes() {
        let outbox = WatchCommandOutbox(storage: queueStorage, now: clock.closure)
        let first = WatchCommand.createFromDictation(
            title: "Task a", taskID: "task-a", id: "cmd-1", issuedAt: Times.now)
        #expect(outbox.submit(first, requiresSaving: true) == .saved)
        #expect(outbox.submit(first, requiresSaving: true) == .duplicate)

        queueStorage.setSaveFailure(TestFailure.diskFull)
        #expect(outbox.submit(.complete(Tasks.today.id, id: "cmd-2", issuedAt: Times.now)) == .memoryOnly)
        #expect(!outbox.isPersisted)
        let dictated = WatchCommand.createFromDictation(
            title: "Task b", taskID: "task-b", id: "cmd-3", issuedAt: Times.now)
        #expect(outbox.submit(dictated, requiresSaving: true) == .notSaved)
        #expect(outbox.queue.changes.map(\.id) == ["cmd-1", "cmd-2"], "Not queued, so never sent")
        #expect(
            outbox.delivery(isPhoneReachable: true, force: true)?.commands.map(\.id) == ["cmd-1", "cmd-2"])
        #expect(WatchCommandOutbox(storage: queueStorage, now: clock.closure).queue.changes.map(\.id) == ["cmd-1"])

        queueStorage.setSaveFailure(nil)
        #expect(outbox.submit(dictated, requiresSaving: true) == .saved)
        #expect(outbox.isPersisted, "The change only in memory is saved with it")
        #expect(
            WatchCommandOutbox(storage: queueStorage, now: clock.closure).queue.changes.map(\.id)
                == ["cmd-1", "cmd-2", "cmd-3"])
    }

    @Test("Offline before the first snapshot, the write fails: not saved, nothing sent; the retry is one task")
    func writeFailureBeforeFirstSnapshot() async throws {
        let store = makeStore()
        let began = store.phoneAccount
        queueStorage.setSaveFailure(TestFailure.diskFull)
        #expect(store.capture(stamps, startedFor: began) == .notSaved)
        let id = try #require(store.unsavedCapture)
        #expect(store.queue.changes.isEmpty)
        #expect(store.content().unassigned.isEmpty, "Not listed as saved on the Watch")
        #expect(store.capture(stamps, startedFor: began) == .notSaved, "Tried again, still failing")
        #expect(store.unsavedCapture == id, "The same task each time")
        #expect(store.queue.changes.isEmpty)

        queueStorage.setSaveFailure(nil)
        #expect(store.capture(stamps, startedFor: began) == nil)
        #expect(store.unsavedCapture == nil)
        #expect(store.queue.changes.map(\.id) == [id.commandID])
        #expect(store.queue.changes.map(\.taskID) == [id.taskID])

        // Restarted, then the iPhone of account A connects.
        let restarted = makeStore()
        #expect(restarted.content().unassigned.map(\.item.title) == ["Buy stamps"])
        restarted.receive(.snapshot(snapshot("account-a")))
        #expect(restarted.assign(try #require(restarted.content().assignmentOffer)))
        let delivery = try #require(restarted.delivery(isPhoneReachable: true, force: true))
        #expect(delivery.commands.map(\.id) == [id.commandID], "Never handed out before: its first ID (audit 2)")

        let (transport, repository) = (FakeTransport(), repository())
        let iPhone = phone(transport, repository)
        await iPhone.receive(try WatchEnvelope.commands(delivery.commands))
        await iPhone.receive(try WatchEnvelope.commands(delivery.commands))
        for sent in transport.drain() { restarted.receive(sent.envelope.decode()) }
        #expect(restarted.queue.changes.map(\.state) == [.synced])
        #expect(await tasks(titled: "Buy stamps", in: repository) == [id.taskID], "Exactly one task")
        #expect(makeStore().delivery(isPhoneReachable: true, force: true) == nil, "Nothing left to send")
    }

    @Test("The write fails for the account open on the iPhone: nothing is sent until the retry saves it")
    func writeFailureIsNotSent() throws {
        let store = makeStore()
        store.receive(.snapshot(snapshot("account-a")))
        queueStorage.setSaveFailure(TestFailure.diskFull)
        #expect(store.capture(stamps, startedFor: store.phoneAccount) == .notSaved)
        #expect(store.delivery(isPhoneReachable: true, force: true) == nil, "No send while it could be lost")
        #expect(store.content().addedToInbox.isEmpty)
        let id = try #require(store.unsavedCapture)

        queueStorage.setSaveFailure(nil)
        #expect(store.capture(stamps, startedFor: store.phoneAccount) == nil)
        let delivery = try #require(store.delivery(isPhoneReachable: true, force: true))
        #expect(delivery.commands.map(\.id) == [id.commandID])
        clock.advance(by: 30)
        let resend = store.delivery(isPhoneReachable: true, force: false)
        #expect(resend?.commands.map(\.id) == [id.commandID], "The resend")
        #expect(makeStore().delivery(isPhoneReachable: true, force: true)?.commands.map(\.id) == [id.commandID])
    }

    @Test("Application Support cannot be found: nothing in memory passes for saved; found, the retry saves it")
    func folderUnavailable() async throws {
        let folder = Folder()
        defer { try? FileManager.default.removeItem(at: folder.url) }
        let store = makeStore(queue: folder.storage(named: "watch-outbox.json"))
        #expect(!store.isQueuePersisted, "Not readable yet: no queue on disk")
        #expect(store.capture(stamps, startedFor: store.phoneAccount) == .notSaved)
        store.receive(.snapshot(snapshot("account-a")))
        #expect(store.capture(stamps, startedFor: store.phoneAccount) == .notSaved)
        #expect(store.queue.changes.isEmpty)
        #expect(store.delivery(isPhoneReachable: true, force: true) == nil)
        let id = try #require(store.unsavedCapture)

        folder.setFound(true)
        #expect(store.capture(stamps, startedFor: store.phoneAccount) == nil)
        #expect(store.isQueuePersisted)
        #expect(store.delivery(isPhoneReachable: true, force: true)?.commands.map(\.id) == [id.commandID])
        #expect(FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("watch-outbox.json").path))

        let restarted = makeStore(queue: folder.storage(named: "watch-outbox.json"))
        #expect(restarted.queue.changes.map(\.id) == [id.commandID], "On disk")
    }

    @Test("A snapshot storage without its folder reports the failed save and keeps nothing")
    func snapshotFolderUnavailable() {
        let folder = Folder()
        defer { try? FileManager.default.removeItem(at: folder.url) }
        let storage = folder.storage(named: "watch-snapshot.json")
        #expect(throws: (any Error).self) { try storage.load() }
        #expect(storage.setAsideNames().isEmpty)
        let store = WatchTodayStore(
            outbox: .inMemory(now: clock.closure), snapshotStorage: storage, calendar: Times.calendar,
            now: clock.closure)
        #expect(store.receive(.snapshot(snapshot("account-a"))))
        #expect(!store.isSnapshotPersisted)
        folder.setFound(true)
        store.receive(.snapshot(snapshot("account-a", at: Times.at(60))))
        #expect(store.isSnapshotPersisted)
    }

    @Test("Changed words after a failed save: the same task and delivery, with the new words, once")
    func changedWordsOnRetry() throws {
        let store = makeStore()
        store.receive(.snapshot(snapshot("account-a")))
        queueStorage.setSaveFailure(TestFailure.diskFull)
        #expect(store.capture(stamps, startedFor: store.phoneAccount) == .notSaved)
        let id = try #require(store.unsavedCapture)

        queueStorage.setSaveFailure(nil)
        let changed = WatchDictation("Buy stamps and envelopes tomorrow", now: Times.now, calendar: Times.calendar)
        #expect(store.capture(changed, startedFor: store.phoneAccount) == nil)
        let change = try #require(store.queue.changes.first)
        #expect(store.queue.changes.count == 1)
        #expect(change.id == id.commandID)
        #expect(change.taskID == id.taskID)
        #expect(change.command.dictatedTitle == "Buy stamps and envelopes")
        #expect(change.command.recognised == changed.recognised)
    }

    @Test("Cancelled after a failed save: nothing is sent, also after a restart and a reconnection")
    func cancelAfterFailure() async throws {
        let store = makeStore()
        store.receive(.snapshot(snapshot("account-a")))
        queueStorage.setSaveFailure(TestFailure.diskFull)
        #expect(store.capture(stamps, startedFor: store.phoneAccount) == .notSaved)
        // The user cancels: the page closes, the words are gone.
        let cancelled = try #require(store.unsavedCapture)
        store.endCapture()
        #expect(store.unsavedCapture == nil)
        queueStorage.setSaveFailure(nil)

        let restarted = makeStore()
        #expect(restarted.queue.changes.isEmpty)
        #expect(restarted.content().addedToInbox.isEmpty)
        #expect(restarted.delivery(isPhoneReachable: true, force: true) == nil)
        #expect(store.delivery(isPhoneReachable: true, force: true) == nil, "Nor by the app that was not restarted")

        // The next capture is saved and sent alone.
        let plumber = WatchDictation(line: "Call the plumber")
        #expect(store.capture(plumber, startedFor: store.phoneAccount) == nil)
        let delivery = try #require(store.delivery(isPhoneReachable: true, force: true))
        let next = try #require(delivery.commands.first)
        #expect(next.id != cancelled.commandID)
        #expect(next.taskID != cancelled.taskID)
        let (transport, repository) = (FakeTransport(), repository())
        await phone(transport, repository).receive(try WatchEnvelope.commands(delivery.commands))
        #expect(await tasks(titled: "Buy stamps", in: repository).isEmpty, "No ghost of the cancelled one")
        #expect(await tasks(titled: "Call the plumber", in: repository).count == 1)
    }

    @Test("The iPhone switches accounts between a failed save and the retry: kept for no account, sent only when added")
    func accountSwitchBetweenTries() throws {
        let store = makeStore()
        store.receive(.snapshot(snapshot("account-a")))
        let began = store.phoneAccount
        queueStorage.setSaveFailure(TestFailure.diskFull)
        #expect(store.capture(stamps, startedFor: began) == .notSaved)
        let id = try #require(store.unsavedCapture)
        store.receive(.snapshot(snapshot("account-b", at: Times.at(60))))

        queueStorage.setSaveFailure(nil)
        #expect(store.capture(stamps, startedFor: began) == nil)
        #expect(store.content().unassigned.map(\.item.title) == ["Buy stamps"])
        #expect(store.delivery(isPhoneReachable: true, force: true) == nil, "Never sent to B unasked")
        #expect(store.assign(try #require(store.content().assignmentOffer)))
        let delivery = try #require(store.delivery(isPhoneReachable: true, force: true))
        #expect(delivery.commands.map(\.id) == [id.commandID], "A never had it: its first ID")
        #expect(delivery.commands.map(\.accountKey) == ["account-b"])
    }

    @Test("A queue that cannot be read nor moved aside: not saved, the file stays; readable, the retry joins it")
    func unreadableQueue() throws {
        let first = makeStore()
        first.receive(.snapshot(snapshot("account-a")))
        #expect(first.capture(WatchDictation(line: "Call the plumber"), startedFor: first.phoneAccount) == nil)
        let stored = try #require(queueStorage.data)
        queueStorage.setLoadFailure(TestFailure.diskFull)
        queueStorage.setSetAsideFailure(TestFailure.diskFull)

        clock.advance(by: 60)
        let store = makeStore()
        #expect(store.capture(stamps, startedFor: store.phoneAccount) == .notSaved)
        #expect(queueStorage.data == stored, "Never overwritten")
        #expect(store.delivery(isPhoneReachable: true, force: true) == nil)

        queueStorage.setLoadFailure(nil)
        queueStorage.setSetAsideFailure(nil)
        #expect(store.capture(stamps, startedFor: store.phoneAccount) == nil)
        #expect(store.queue.changes.map(\.command.dictatedTitle) == ["Call the plumber", "Buy stamps"])
        #expect(makeStore().queue.changes.map(\.command.dictatedTitle) == ["Call the plumber", "Buy stamps"])
    }

    @Test("A queue that cannot be read but can be moved aside: saved at once, and the earlier changes come back")
    func unreadableQueueMovedAside() throws {
        let first = makeStore()
        first.receive(.snapshot(snapshot("account-a")))
        #expect(first.capture(WatchDictation(line: "Call the plumber"), startedFor: first.phoneAccount) == nil)
        queueStorage.setLoadFailure(TestFailure.diskFull)

        clock.advance(by: 60)
        let store = makeStore()
        #expect(store.capture(stamps, startedFor: store.phoneAccount) == nil)
        #expect(store.isQueuePersisted)
        #expect(store.queue.unreadableSince != nil)
        queueStorage.setLoadFailure(nil)
        #expect(store.refreshDay())
        #expect(store.queue.changes.map(\.command.dictatedTitle) == ["Call the plumber", "Buy stamps"])
        #expect(makeStore().queue.changes.count == 2)
    }

    @Test("An error after the atomic write is resolved by reading the exact queue back")
    func verifiedAfterWriteError() throws {
        let storage = WritesThenFails()
        let store = makeStore(queue: storage)
        store.receive(.snapshot(snapshot("account-a")))
        storage.setFailsAfterWriting(true)
        #expect(store.capture(stamps, startedFor: store.phoneAccount) == nil)
        #expect(store.unsavedCapture == nil)
        let restarted = makeStore(queue: storage)
        #expect(restarted.queue.changes.count == 1)
        #expect(restarted.queue.changes == store.queue.changes)
    }

    @Test("A save whose outcome the Watch cannot know: the retry is the same change, never a second")
    func unknownOutcome() throws {
        let storage = WritesThenFails()
        let store = makeStore(queue: storage)
        store.receive(.snapshot(snapshot("account-a")))
        storage.setFailsAfterWriting(true)
        storage.stored.setLoadFailure(TestFailure.diskFull)
        #expect(store.capture(stamps, startedFor: store.phoneAccount) == .notSaved)
        let id = try #require(store.unsavedCapture)
        #expect(store.delivery(isPhoneReachable: true, force: true) == nil)

        storage.setFailsAfterWriting(false)
        storage.stored.setLoadFailure(nil)
        #expect(store.capture(stamps, startedFor: store.phoneAccount) == nil)
        #expect(store.queue.changes.map(\.id) == [id.commandID])
        let restarted = makeStore(queue: storage)
        #expect(restarted.queue.changes.map(\.id) == [id.commandID])
        #expect(restarted.delivery(isPhoneReachable: true, force: true)?.commands.map(\.taskID) == [id.taskID])
    }

    @Test("A queue saved before audit 2 stays as it was through a failed save, and keeps its delivery notes")
    func olderQueueKept() throws {
        let fixture = Data(WatchAccountWireTests.queueBeforeAudit2.utf8)
        let storage = InMemoryWatchBridgeStorage(data: fixture)
        let store = makeStore(queue: storage)
        storage.setSaveFailure(TestFailure.diskFull)
        #expect(store.capture(stamps, startedFor: store.phoneAccount) == .notSaved)
        #expect(storage.data == fixture)
        let id = try #require(store.unsavedCapture)

        storage.setSaveFailure(nil)
        #expect(store.capture(stamps, startedFor: store.phoneAccount) == nil)
        let reloaded = makeStore(queue: storage).queue
        #expect(reloaded.changes.map(\.id) == ["cmd-moved", "cmd-sent", "cmd-complete", id.commandID])
        #expect(reloaded.changes.first?.earlierDeliveries == [.init(accountKey: nil, commandID: "cmd-moved")])
        #expect(reloaded.changes.map(\.state) == [.savedOnWatch, .sentToPhone, .savedOnWatch, .savedOnWatch])
    }
}
