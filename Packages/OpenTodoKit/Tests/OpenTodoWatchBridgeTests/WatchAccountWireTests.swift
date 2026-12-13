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
