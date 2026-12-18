import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoWatchBridge

@Suite("Watch command outbox (durable queue)")
@MainActor
struct WatchCommandOutboxTests {
    let clock = TestClock()

    func makeOutbox(_ storage: any WatchBridgeStorage) -> WatchCommandOutbox {
        WatchCommandOutbox(storage: storage, policy: WatchResendPolicy(firstRetry: 30), now: clock.closure)
    }

    @Test("Queued commands survive a restart and are resent at launch")
    func survivesRestart() throws {
        let storage = InMemoryWatchBridgeStorage()
        let command = WatchCommand.complete("task-a", id: "cmd-1", issuedAt: Times.now)
        do {
            let outbox = makeOutbox(storage)
            #expect(outbox.submit(command) == .saved)
            #expect(outbox.submit(command) == .duplicate)
            let delivery = try #require(outbox.delivery(isPhoneReachable: false, force: true))
            #expect(delivery.commands == [command])
        }
        // "Restart": a new outbox on the same storage.
        let restarted = makeOutbox(storage)
        #expect(restarted.queue.changes.map(\.id) == ["cmd-1"])
        #expect(restarted.queue.changes[0].state == .savedOnWatch)
        #expect(restarted.queue.changes[0].sendCount == 1)
        let resend = try #require(restarted.delivery(isPhoneReachable: true, force: true))
        #expect(resend.commands == [command])
        #expect(resend.needsGuaranteedDelivery)
    }

    @Test("Ack states survive a restart")
    func acksPersist() {
        let storage = InMemoryWatchBridgeStorage()
        let outbox = makeOutbox(storage)
        outbox.submit(.complete("task-a", id: "cmd-1", issuedAt: Times.now))
        outbox.submit(.complete("task-b", id: "cmd-2", issuedAt: Times.now))
        #expect(outbox.apply(.received("cmd-1")))
        #expect(!outbox.apply(.received("cmd-1")))
        #expect(outbox.apply(.synced("cmd-2")))
        let restarted = makeOutbox(storage)
        #expect(restarted.queue.changes.map(\.state) == [.sentToPhone, .synced])
        #expect(restarted.queue.unconfirmed.isEmpty)
    }

    @Test("Retries follow the policy's timing")
    func retryTiming() throws {
        let outbox = makeOutbox(InMemoryWatchBridgeStorage())
        outbox.submit(.complete("task-a", id: "cmd-1", issuedAt: Times.now))
        #expect(outbox.delivery(isPhoneReachable: true) != nil)
        #expect(outbox.nextAttemptAt == Times.at(30))
        clock.advance(by: 10)
        #expect(outbox.delivery(isPhoneReachable: true) == nil)
        clock.advance(by: 20)
        #expect(outbox.delivery(isPhoneReachable: true)?.commands.map(\.id) == ["cmd-1"])
    }

    @Test("A damaged file starts an empty queue instead of failing")
    func damagedFile() {
        let storage = InMemoryWatchBridgeStorage(data: Data("{ not a queue".utf8))
        let outbox = makeOutbox(storage)
        #expect(outbox.queue.changes.isEmpty)
        outbox.submit(.complete("task-a", id: "cmd-1", issuedAt: Times.now))
        #expect(makeOutbox(storage).queue.changes.count == 1)
    }

    @Test("A failed save is reported and retried with the next change")
    func saveFailure() {
        let storage = InMemoryWatchBridgeStorage()
        let outbox = makeOutbox(storage)
        storage.setSaveFailure(TestFailure.diskFull)
        #expect(outbox.submit(.complete("task-a", id: "cmd-1", issuedAt: Times.now)) == .memoryOnly)
        #expect(!outbox.isPersisted)
        #expect(outbox.queue.changes.count == 1)
        storage.setSaveFailure(nil)
        outbox.apply(.received("cmd-1"))
        #expect(outbox.isPersisted)
        #expect(makeOutbox(storage).queue.changes.map(\.state) == [.sentToPhone])
    }

    @Test("A file storage writes atomically and reads back")
    func fileStorage() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("watch-bridge-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let storage = FileWatchBridgeStorage(fileURL: folder.appendingPathComponent("nested/outbox.json"))
        #expect(try storage.load() == nil)
        let outbox = makeOutbox(storage)
        outbox.submit(.createFromDictation(title: "Task a", taskID: "task-a", id: "cmd-1", issuedAt: Times.now))
        #expect(makeOutbox(storage).queue.changes.map(\.id) == ["cmd-1"])
    }

    @Test("Pruning keeps the file small")
    func pruning() {
        let storage = InMemoryWatchBridgeStorage()
        let outbox = makeOutbox(storage)
        outbox.submit(.complete("task-a", id: "cmd-1", issuedAt: Times.now))
        outbox.apply(.synced("cmd-1"))
        clock.advance(by: 86_400)
        // Not before a snapshot reflects it.
        outbox.prune(calendar: Times.calendar, snapshot: .none)
        #expect(makeOutbox(storage).queue.changes.map(\.id) == ["cmd-1"])
        outbox.prune(calendar: Times.calendar, snapshot: TodaySnapshot(generatedAt: clock.now, items: []))
        #expect(makeOutbox(storage).queue.changes.isEmpty)
    }
}
