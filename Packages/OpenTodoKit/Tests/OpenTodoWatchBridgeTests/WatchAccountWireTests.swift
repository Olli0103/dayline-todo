import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoWatchBridge

// Issue #149: the snapshot names the account it is from (`accountKey`) or says the iPhone
// app is signed out (`signedOut`), and a Watch command names the account it is for. All
// three keys are optional on the wire and keep `WatchSchema.version` at 1, so these tests
// cover both directions: an older Watch app with a newer iPhone app, and a newer Watch app
// with an older iPhone app.

/// The `TodaySnapshot` body as schema version 1 defined it before issue #149 (after #113).
/// Synthesized `Codable`, as in those builds.
private struct SnapshotBefore149: Codable, Equatable {
    struct Item: Codable, Equatable {
        var id: TaskID
        var title: String
        var due: Due?
        var deadline: CalendarDay?
        var isOverdue: Bool
        var isCompleted: Bool
        var completedAt: Date?
        var priority: Int?
        var isEvening: Bool?
    }

    var generatedAt: Date
    var items: [Item]
    var totalCount: Int
    var appliedCommandIDs: [CommandID]?
    var dayStartMinutes: Int?
}

/// The `WatchCommand` body before issue #149.
private struct CommandBefore149: Codable, Equatable {
    var id: CommandID
    var kind: WatchCommand.Kind
    var payload: WatchCommand.Payload
    var issuedAt: Date
}

/// One change of `watch-outbox.json` as builds before audit 2 read it (synthesized `Codable`).
private struct ChangeBeforeAudit2: Codable {
    var command: WatchCommand
    var state: SyncState
    var sendCount: Int
    var nextAttemptAt: Date?
    var settledAt: Date?
}

private struct QueueBeforeAudit2: Codable {
    var changes: [ChangeBeforeAudit2]
}

private func jsonObject(_ data: Data) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

/// Through the property-list dictionary, as WatchConnectivity carries it.
private func carried(_ envelope: WatchEnvelope) throws -> WatchEnvelope {
    try #require(WatchEnvelope(dictionary: envelope.dictionary))
}

@Suite("Watch wire: the account (issue #149)")
struct WatchAccountWireTests {
    static let snapshot = TodaySnapshot(generatedAt: Times.now, buckets: Tasks.buckets, accountKey: "account-a")

    @Test("Account snapshots use schema version 2")
    func schemaVersion() throws {
        #expect(WatchSchema.version == 2)
        let envelope = try WatchEnvelope.snapshot(Self.snapshot)
        #expect(envelope.schemaVersion == 2)
        #expect(envelope.decode() == .snapshot(Self.snapshot))
        let signedOut = try WatchEnvelope.snapshot(.signedOut(at: Times.now))
        #expect(try carried(signedOut).decode() == .snapshot(.signedOut(at: Times.now)))
    }

    @Test("On the wire: accountKey, signedOut only when true, and no new key without them")
    func wireShape() throws {
        let body = try jsonObject(WatchMessageCoder.encode(Self.snapshot))
        #expect(body["accountKey"] as? String == "account-a")
        #expect(body["signedOut"] == nil)

        let signedOut = try jsonObject(WatchMessageCoder.encode(TodaySnapshot.signedOut(at: Times.now)))
        #expect(signedOut["signedOut"] as? Bool == true)
        #expect(signedOut["accountKey"] == nil)
        #expect((signedOut["items"] as? [Any])?.isEmpty == true)

        let bare = try jsonObject(WatchMessageCoder.encode(TodaySnapshot(generatedAt: Times.now, items: [])))
        #expect(Set(bare.keys) == ["generatedAt", "items", "totalCount", "appliedCommandIDs"])

        let command = try jsonObject(
            WatchMessageCoder.encode(WatchCommand.complete(Tasks.today.id, issuedAt: Times.now, accountKey: "a")))
        #expect(command["accountKey"] as? String == "a")
        let bareCommand = try jsonObject(WatchMessageCoder.encode(WatchCommand.complete(Tasks.today.id)))
        #expect(Set(bareCommand.keys) == ["id", "kind", "payload", "issuedAt"])
    }

    @Test("An empty key is no key")
    func emptyKey() {
        #expect(TodaySnapshot(generatedAt: Times.now, items: [], accountKey: "").accountKey == nil)
        #expect(WatchCommand.complete(Tasks.today.id, accountKey: "").accountKey == nil)
        #expect(
            PhoneWatchBridge(
                transport: FakeTransport(), storage: InMemoryWatchBridgeStorage(),
                port: FakePort().port, accountKey: ""
            ).accountKey == nil)
    }

    @Test("Which account a snapshot names")
    func phoneAccount() {
        #expect(Self.snapshot.phoneAccount == .account("account-a"))
        #expect(TodaySnapshot.signedOut(at: Times.now).phoneAccount == .signedOut)
        #expect(TodaySnapshot(generatedAt: Times.now, items: []).phoneAccount == .unknown)
        #expect(TodaySnapshot.none.phoneAccount == .unknown)
        #expect(!TodaySnapshot.signedOut(at: Times.now).isPlaceholder)
        #expect(WatchPhoneAccount.account("k").key == "k")
        #expect(WatchPhoneAccount.signedOut.key == nil)
        #expect(WatchPhoneAccount.unknown.key == nil)
    }

    @Test("A snapshot of another account or signed out is new content")
    func sameContent() {
        var other = Self.snapshot
        other.accountKey = "account-b"
        #expect(!Self.snapshot.hasSameContent(as: other))
        #expect(
            !TodaySnapshot(generatedAt: Times.now, items: [])
                .hasSameContent(as: .signedOut(at: Times.now)))
    }

    @Test("Commands belong only to their own account")
    func belongs() {
        let tagged = WatchCommand.complete(Tasks.today.id, accountKey: "a")
        #expect(tagged.belongs(toAccount: "a"))
        #expect(!tagged.belongs(toAccount: "b"))
        #expect(!WatchCommand.complete(Tasks.today.id).belongs(toAccount: "b"))
    }

    // MARK: Older Watch, newer iPhone

    @Test("An older Watch reads a new iPhone's snapshot and ignores the account")
    func olderWatchReadsSnapshot() throws {
        let received = try carried(try WatchEnvelope.snapshot(Self.snapshot))
        let legacy = try WatchMessageCoder.decode(SnapshotBefore149.self, from: received.body)
        #expect(legacy.generatedAt == Self.snapshot.generatedAt)
        #expect(legacy.items.map(\.id) == Self.snapshot.items.map(\.id))
        #expect(legacy.totalCount == Self.snapshot.totalCount)
    }

    @Test("An older Watch reads the signed-out snapshot as an empty Today, not the previous account's")
    func olderWatchReadsSignedOut() throws {
        let received = try carried(try WatchEnvelope.snapshot(.signedOut(at: Times.at(60))))
        let legacy = try WatchMessageCoder.decode(SnapshotBefore149.self, from: received.body)
        #expect(legacy.items.isEmpty)
        #expect(legacy.totalCount == 0)
        #expect(legacy.generatedAt == Times.at(60), "Newer than the last snapshot, so an older Watch takes it")
    }

    @Test("An older iPhone reads a new Watch's command and ignores the account")
    func olderPhoneReadsCommand() throws {
        let command = WatchCommand.createFromDictation(title: "Task x", issuedAt: Times.now, accountKey: "a")
        let received = try carried(try WatchEnvelope.commands([command]))
        let batch = try WatchMessageCoder.decode([String: [CommandBefore149]].self, from: received.body)
        let legacy = try #require(batch["commands"]?.first)
        #expect(legacy.id == command.id)
        #expect(legacy.kind == .createFromDictation)
        #expect(legacy.payload == command.payload)
        #expect(legacy.issuedAt == Times.now)
    }

    // MARK: Newer Watch, older iPhone

    @Test("A new Watch reads an older iPhone's snapshot: no account known")
    func newWatchReadsOldSnapshot() throws {
        let legacy = SnapshotBefore149(
            generatedAt: Times.now,
            items: [
                .init(
                    id: Tasks.today.id, title: "Task today", due: Tasks.today.due, deadline: nil, isOverdue: false,
                    isCompleted: false, completedAt: nil, priority: 1, isEvening: false)
            ],
            totalCount: 1, appliedCommandIDs: [], dayStartMinutes: 270)
        let envelope = WatchEnvelope(kind: .snapshot, body: try WatchMessageCoder.encode(legacy))
        guard case let .snapshot(snapshot) = try carried(envelope).decode() else {
            Issue.record("not read as a snapshot")
            return
        }
        #expect(snapshot.accountKey == nil)
        #expect(snapshot.signedOut == nil)
        #expect(snapshot.phoneAccount == .unknown)
        #expect(snapshot.items.map(\.id) == [Tasks.today.id])
        #expect(snapshot.dayStartMinutes == 270)
    }

    @Test("Commands without an account stay unassigned when decoded")
    func newPhoneReadsOldCommand() throws {
        let legacy = CommandBefore149(
            id: "cmd-old", kind: .complete, payload: .task(Tasks.today.id), issuedAt: Times.now)
        let body = try WatchMessageCoder.encode(["commands": [legacy]])
        let envelope = WatchEnvelope(kind: .commands, body: body, commandIDs: ["cmd-old"])
        guard case let .commands(commands) = try carried(envelope).decode() else {
            Issue.record("not read as commands")
            return
        }
        #expect(commands.map(\.id) == ["cmd-old"])
        #expect(commands.first?.accountKey == nil)
        #expect(commands.first?.belongs(toAccount: "account-b") == false)
    }

    // MARK: Capture and delivery (audit 2), across versions

    /// `watch-outbox.json` as builds before audit 2 saved it (dates as seconds since 2001;
    /// `Times.now` is 794916000): a dictated task kept for no account after a switch (it may
    /// have reached A), one on its way to B, and a completion for B.
    static let queueBeforeAudit2 = """
        {"changes":[\
        {"command":{"id":"cmd-moved","issuedAt":794916000,"kind":"createFromDictation",\
        "payload":{"dictation":{"taskID":"task-moved","title":"Buy stamps"}}},\
        "sendCount":0,"state":{"savedOnWatch":{}}},\
        {"command":{"accountKey":"account-b","id":"cmd-sent","issuedAt":794916060,"kind":"createFromDictation",\
        "payload":{"dictation":{"taskID":"task-sent","title":"Call the plumber"}}},\
        "nextAttemptAt":794916660,"sendCount":1,"state":{"sentToPhone":{}}},\
        {"command":{"accountKey":"account-b","id":"cmd-complete","issuedAt":794916120,"kind":"complete",\
        "payload":{"task":{"_0":"task-today"}}},\
        "nextAttemptAt":794916120,"sendCount":0,"state":{"savedOnWatch":{}}}\
        ]}
        """

    /// The iPhone's Watch ledger of account A as builds before audit 2 saved it: it took in
    /// that dictated task, and the server confirmed it.
    static let ledgerBeforeAudit2 = """
        {"entries":[{"commandID":"cmd-moved","issuedAt":794916000,"kind":"createFromDictation",\
        "receivedAt":794916005,"stage":{"synced":{}},"taskID":"task-moved"}]}
        """

    @Test("A queue saved before audit 2 loads; its task for no account goes out under a new ID, whichever account")
    func queueBeforeAudit2() throws {
        #expect(Times.now.timeIntervalSinceReferenceDate == 794_916_000)
        let queue = try WatchMessageCoder.decode(WatchCommandQueue.self, from: Data(Self.queueBeforeAudit2.utf8))
        #expect(queue.changes.map(\.id) == ["cmd-moved", "cmd-sent", "cmd-complete"])
        #expect(queue.changes.map(\.state) == [.savedOnWatch, .sentToPhone, .savedOnWatch])
        #expect(queue.unassigned.map(\.id) == ["cmd-moved"])
        #expect(
            queue.changes.map(\.earlierDeliveries) == [[.init(accountKey: nil, commandID: "cmd-moved")], [], []],
            "Where the task for no account went is unknown")

        for account in ["account-a", "account-b"] {
            var assigned = queue
            let added = assigned.assign(["cmd-moved"], toAccount: account, now: Times.now, newID: { "cmd-new" })
            #expect(added)
            #expect(assigned.changes.first?.id == "cmd-new")
            #expect(assigned.changes.first?.taskID == "task-moved", "The same task")
            let saved = try WatchMessageCoder.encode(assigned)
            let reloaded = try WatchMessageCoder.decode(WatchCommandQueue.self, from: saved)
            #expect(reloaded == assigned, "Saved again, it keeps what it knows")
        }
    }

    @Test("A build before audit 2 reads the queue this one saves, with the delivery IDs")
    func olderBuildReadsQueue() throws {
        var queue = WatchCommandQueue()
        queue.enqueue(
            .createFromDictation(
                title: "Task d", taskID: "task-d", id: "cmd-d", issuedAt: Times.now, accountKey: "account-a"),
            now: Times.now)
        queue.enqueue(.complete(Tasks.today.id, id: "cmd-c", issuedAt: Times.now, accountKey: "account-a"))
        queue.discardChanges(notFor: .account("account-b"), now: Times.now)
        queue.assign(["cmd-d"], toAccount: "account-b", now: Times.now, newID: { "cmd-d-b" })
        let legacy = try WatchMessageCoder.decode(QueueBeforeAudit2.self, from: WatchMessageCoder.encode(queue))
        #expect(legacy.changes.map(\.command.id) == ["cmd-d-b"])
        #expect(legacy.changes.map(\.command.accountKey) == ["account-b"])
        #expect(legacy.changes.map(\.state) == [.savedOnWatch])
    }

    @Test("A task added to another account goes out like any command: no new key, and an older iPhone reads it")
    func reassignedCommandOnTheWire() throws {
        var queue = WatchCommandQueue()
        queue.enqueue(
            .createFromDictation(
                title: "Task d", taskID: "task-d", id: "cmd-d", issuedAt: Times.now, accountKey: "account-a"),
            now: Times.now)
        queue.discardChanges(notFor: .account("account-b"), now: Times.now)
        queue.assign(["cmd-d"], toAccount: "account-b", now: Times.now)
        let next = queue.delivery(now: Times.now, isPhoneReachable: true, force: true, forAccount: "account-b")
        let delivery = try #require(next)
        let envelope = try carried(try WatchEnvelope.commands(delivery.commands))
        #expect(envelope.schemaVersion == WatchSchema.version)
        let body = try #require(try JSONSerialization.jsonObject(with: envelope.body) as? [String: [[String: Any]]])
        #expect(body["commands"]?.map { Set($0.keys) } == [["accountKey", "id", "issuedAt", "kind", "payload"]])
        let legacy = try WatchMessageCoder.decode([String: [CommandBefore149]].self, from: envelope.body)
        let command = try #require(legacy["commands"]?.first)
        #expect(command.id != "cmd-d")
        #expect(command.payload == .dictation(taskID: "task-d", title: "Task d"))
        // Acks are unchanged too: an ID and a stage.
        #expect(Set(try jsonObject(WatchMessageCoder.encode(Ack.synced(command.id))).keys) == ["id", "stage"])
    }

    @Test("Mixed versions: back on the account whose iPhone took it in, an old queue's task is not created again")
    @MainActor
    func oldQueueBackToItsAccount() async throws {
        let (port, transport) = (FakePort(), FakeTransport())
        let phone = PhoneWatchBridge(
            transport: transport, storage: InMemoryWatchBridgeStorage(data: Data(Self.ledgerBeforeAudit2.utf8)),
            port: port.port, accountKey: "account-a", calendar: Times.calendar, timing: .immediate,
            now: { Times.now })
        #expect(await phone.knownCommandIDs == ["cmd-moved"], "The old ledger loads")
        let store = WatchTodayStore(
            outbox: WatchCommandOutbox(
                storage: InMemoryWatchBridgeStorage(data: Data(Self.queueBeforeAudit2.utf8)), now: { Times.now }),
            snapshotStorage: InMemoryWatchBridgeStorage(), calendar: Times.calendar, now: { Times.now })
        store.receive(.snapshot(Self.snapshot))
        let offer = try #require(store.content().assignmentOffer)
        #expect(offer.commandIDs == ["cmd-moved"])
        #expect(store.assign(offer))
        let delivery = try #require(store.delivery(isPhoneReachable: true, force: true))
        let command = try #require(delivery.commands.first)
        #expect(command.id != "cmd-moved", "Where it went before is unknown")
        #expect(command.taskID == "task-moved")

        await phone.receive(try WatchEnvelope.commands(delivery.commands))
        #expect(port.performed.isEmpty, "A's iPhone has it: not performed again")
        #expect(transport.stages(of: command.id) == [.synced], "The progress of the copy it has")
        for sent in transport.drain() { store.receive(sent.envelope.decode()) }
        #expect(store.queue.changes.map(\.state) == [.synced])
    }

    @Test("A Watch queue saved before issue #149 loads, without a notice")
    func oldQueueFileLoads() throws {
        var queue = WatchCommandQueue()
        queue.enqueue(.complete(Tasks.today.id, issuedAt: Times.now), now: Times.now)
        var object = try jsonObject(WatchMessageCoder.encode(queue))
        object["discarded"] = nil
        let data = try JSONSerialization.data(withJSONObject: object)
        let loaded = try WatchMessageCoder.decode(WatchCommandQueue.self, from: data)
        #expect(loaded.changes.count == 1)
        #expect(loaded.discarded == nil)
    }
}
