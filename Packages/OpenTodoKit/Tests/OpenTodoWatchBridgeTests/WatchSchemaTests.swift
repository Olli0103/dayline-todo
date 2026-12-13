import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoWatchBridge

@Suite("Watch schema and envelope")
struct WatchSchemaTests {
    let snapshot = TodaySnapshot(generatedAt: Times.now, buckets: Tasks.buckets)

    @Test("Every message round-trips through the property-list dictionary")
    func dictionaryRoundTrip() throws {
        let command = WatchCommand.complete("task-today", id: "cmd-1", issuedAt: Times.now)
        let envelopes: [(WatchEnvelope, WatchInbound)] = [
            (try .snapshot(snapshot), .snapshot(snapshot)),
            (try .commands([command]), .commands([command])),
            (try .ack(.synced("cmd-1")), .ack(.synced("cmd-1"))),
        ]
        for (envelope, expected) in envelopes {
            let dictionary = envelope.dictionary
            // Only property-list types.
            #expect(dictionary.values.allSatisfy { $0 is Int || $0 is String || $0 is Data || $0 is [String] })
            let decoded = try #require(WatchEnvelope(dictionary: dictionary))
            #expect(decoded == envelope)
            #expect(decoded.schemaVersion == WatchSchema.version)
            #expect(decoded.decode() == expected)
            #expect(WatchEnvelope.decode(dictionary) == expected)
        }
    }

    @Test("Command and ack envelopes name their command IDs without decoding the body")
    func commandIDs() throws {
        let commands: [WatchCommand] = [
            .complete("task-a", id: "cmd-1", issuedAt: Times.now),
            .createFromDictation(title: "Task b", taskID: "task-b", id: "cmd-2", issuedAt: Times.now),
        ]
        #expect(try WatchEnvelope.commands(commands).commandIDs == ["cmd-1", "cmd-2"])
        #expect(try WatchEnvelope.ack(.received("cmd-3")).commandIDs == ["cmd-3"])
        #expect(try WatchEnvelope.snapshot(snapshot).commandIDs.isEmpty)
    }

    @Test("A message from another schema version is reported, never used", arguments: [0, 1, 17])
    func versionMismatch(version: Int) throws {
        var envelope = try WatchEnvelope.commands([.complete("task-a", id: "cmd-1", issuedAt: Times.now)])
        envelope.schemaVersion = version
        #expect(envelope.decode() == .incompatible(peerVersion: version))
        // Even when the body would not decode at all.
        let garbage = WatchEnvelope(schemaVersion: version, kind: .snapshot, body: Data("{".utf8))
        #expect(garbage.decode() == .incompatible(peerVersion: version))
    }

    @Test("The version is read from the dictionary in any integer form")
    func versionAsNumber() throws {
        var dictionary = try WatchEnvelope.ack(.received("cmd-1")).dictionary
        dictionary[WatchEnvelope.Key.schemaVersion] = NSNumber(value: WatchSchema.version)
        #expect(WatchEnvelope.decode(dictionary) == .ack(.received("cmd-1")))
        dictionary[WatchEnvelope.Key.schemaVersion] = Int64(WatchSchema.version - 1)
        #expect(WatchEnvelope.decode(dictionary) == .incompatible(peerVersion: WatchSchema.version - 1))
    }

    @Test("Foreign dictionaries, unknown kinds and broken bodies are malformed")
    func malformed() throws {
        #expect(WatchEnvelope.decode([:]) == .malformed)
        #expect(WatchEnvelope.decode(["hello": "world"]) == .malformed)
        var unknownKind = try WatchEnvelope.ack(.received("cmd-1"))
        unknownKind.kind = "telemetry"
        #expect(unknownKind.knownKind == nil)
        #expect(unknownKind.decode() == .malformed)
        let broken = WatchEnvelope(kind: .commands, body: Data("not json".utf8))
        #expect(broken.decode() == .malformed)
        // A body of the wrong kind.
        let mismatched = WatchEnvelope(kind: .ack, body: try WatchMessageCoder.encode(snapshot))
        #expect(mismatched.decode() == .malformed)
    }

    @Test("Additive optional fields keep the schema version: older bodies still decode")
    func additiveFields() throws {
        // A snapshot body without `appliedCommandIDs` and items without `completedAt`.
        let json = """
            {"generatedAt":0,"totalCount":1,"items":[{"id":"task-a","title":"Task a","isOverdue":false,\
            "isCompleted":false}]}
            """
        let decoded = try WatchMessageCoder.decode(TodaySnapshot.self, from: Data(json.utf8))
        #expect(decoded.appliedCommandIDs.isEmpty)
        #expect(decoded.items.first?.completedAt == nil)
        // Unknown keys from a newer peer of the same version are ignored.
        let newer = """
            {"generatedAt":0,"totalCount":0,"items":[],"appliedCommandIDs":[],"futureField":true}
            """
        #expect(try WatchMessageCoder.decode(TodaySnapshot.self, from: Data(newer.utf8)).items.isEmpty)
    }

    @Test("Peer compatibility follows the latest message")
    func compatibility() {
        var compatibility = WatchPeerCompatibility.unknown
        compatibility = compatibility.updated(by: .malformed)
        #expect(compatibility == .unknown)
        compatibility = compatibility.updated(by: .incompatible(peerVersion: WatchSchema.version + 1))
        #expect(compatibility == .incompatible(peerVersion: WatchSchema.version + 1))
        #expect(compatibility.thisAppNeedsUpdate)
        #expect(!WatchPeerCompatibility.incompatible(peerVersion: WatchSchema.version - 1).thisAppNeedsUpdate)
        compatibility = compatibility.updated(by: .ack(.received("cmd-1")))
        #expect(compatibility == .compatible)
        #expect(!compatibility.thisAppNeedsUpdate)
    }
}

@Suite("Bounded Watch deliveries")
@MainActor
struct WatchDeliveryBudgetTests {
    @Test("Offline dictation drains in order through bounded batches")
    func drainsInOrder() throws {
        let snapshot = TodaySnapshot(generatedAt: Times.now, items: [], accountKey: fixtureAccountKey)
        let store = WatchTodayStore.inMemory(snapshot: snapshot, calendar: Times.calendar, now: { Times.now })
        for number in 0..<(WatchSchema.maximumCommandCount * 2 + 1) {
            #expect(store.addFromDictation("Synthetic task \(number)"))
        }
        let expected = store.queue.changes.map(\.id)
        var delivered: [CommandID] = []
        for _ in 0..<3 {
            let batch = try #require(store.delivery(isPhoneReachable: false, force: false))
            let envelope = try WatchEnvelope.commands(batch.commands)
            #expect(envelope.body.count <= WatchSchema.maximumCommandBodyBytes)
            #expect(batch.commands.count <= WatchSchema.maximumCommandCount)
            #expect(batch.needsGuaranteedDelivery)
            #expect(envelope.decode() == .commands(batch.commands))
            for command in batch.commands {
                delivered.append(command.id)
                store.receive(.ack(.received(command.id)))
            }
        }
        #expect(delivered == expected)
        #expect(store.delivery(isPhoneReachable: false, force: true) == nil)
    }

    @Test("The title budget counts UTF-8 bytes")
    func titleBudget() {
        let title = String(repeating: "ä", count: WatchSchema.maximumTitleBytes / 2)
        let snapshot = TodaySnapshot(generatedAt: Times.now, items: [], accountKey: fixtureAccountKey)
        let store = WatchTodayStore.inMemory(snapshot: snapshot, calendar: Times.calendar, now: { Times.now })
        #expect(store.addFromDictation(title))
        #expect(!store.addFromDictation(title + "a"))
        #expect(store.queue.changes.count == 1)
    }
}
