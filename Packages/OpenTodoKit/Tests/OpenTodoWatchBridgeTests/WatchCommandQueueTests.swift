import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoWatchBridge

@Suite("Watch command queue")
struct WatchCommandQueueTests {
    let policy = WatchResendPolicy(firstRetry: 30, maximumRetry: 240, statusQueryInterval: 600, maximumBatchSize: 3)
    let first = WatchCommand.complete("task-a", id: "cmd-1", issuedAt: Times.now)
    let second = WatchCommand.uncomplete("task-a", id: "cmd-2", issuedAt: Times.at(5))
    let third = WatchCommand.createFromDictation(title: "Task c", taskID: "task-c", id: "cmd-3", issuedAt: Times.at(9))

    @Test("Enqueuing the same command ID twice keeps the first")
    func duplicateEnqueue() {
        var queue = WatchCommandQueue()
        let added = queue.enqueue(first, now: Times.now)
        let addedAgain = queue.enqueue(first, now: Times.now)
        #expect(added)
        #expect(!addedAgain)
        #expect(queue.changes.count == 1)
        #expect(queue.changes[0].state == .savedOnWatch)
    }

    @Test(
        "Acks move a change forward only, whatever order they arrive in",
        arguments: [
            [Ack.Stage.received, .synced],
            [.synced, .received],
            [.received, .received, .synced, .synced, .received],
            [.received, .failed, .received, .synced],
            [.failed, .synced, .failed],
        ])
    func ackOrder(stages: [Ack.Stage]) {
        var queue = WatchCommandQueue()
        queue.enqueue(first, now: Times.now)
        var seen: [SyncState] = []
        for stage in stages {
            queue.apply(Ack(id: first.id, stage: stage, failure: .offline), now: Times.now, policy: policy)
            seen.append(queue.changes[0].state)
        }
        #expect(seen.last == .synced)
        // Never back from synced.
        if let firstSynced = seen.firstIndex(of: .synced) {
            #expect(seen[firstSynced...].allSatisfy { $0 == .synced })
        }
        // Never back to "Saved on Watch".
        #expect(!seen.contains(.savedOnWatch))
    }

    @Test("Transitions")
    func transitions() {
        let failed = SyncState.failed(.expired)
        let rejected = SyncState.rejected(reason: "forbidden")
        #expect(WatchCommandQueue.transition(from: .savedOnWatch, on: .received("c")) == .sentToPhone)
        #expect(WatchCommandQueue.transition(from: .sentToPhone, on: .received("c")) == .sentToPhone)
        #expect(WatchCommandQueue.transition(from: failed, on: .received("c")) == failed)
        #expect(WatchCommandQueue.transition(from: .savedOnWatch, on: .synced("c")) == .synced)
        #expect(WatchCommandQueue.transition(from: failed, on: .synced("c")) == .synced)
        #expect(WatchCommandQueue.transition(from: .sentToPhone, on: .failed("c", .expired)) == failed)
        #expect(WatchCommandQueue.transition(from: .synced, on: .failed("c", .expired)) == .synced)
        #expect(WatchCommandQueue.transition(from: .sentToPhone, on: .rejected("c", reason: "forbidden")) == rejected)
        #expect(WatchCommandQueue.transition(from: rejected, on: .synced("c")) == rejected)
        #expect(WatchCommandQueue.transition(from: .synced, on: .rejected("c", reason: "x")) == .synced)
    }

    @Test("Acks for unknown commands are ignored")
    func unknownAck() {
        var queue = WatchCommandQueue()
        queue.enqueue(first, now: Times.now)
        let changed = queue.apply(.synced("cmd-unknown"))
        #expect(!changed)
        #expect(queue.changes[0].state == .savedOnWatch)
    }

    @Test("Every send carries all unconfirmed commands, oldest first")
    func batchesKeepOrder() throws {
        var queue = WatchCommandQueue()
        queue.enqueue(first, now: Times.now)
        let one = queue.delivery(now: Times.now, isPhoneReachable: false, force: true, policy: policy)
        #expect(one?.commands == [first])
        #expect(one?.needsGuaranteedDelivery == true)
        queue.enqueue(second, now: Times.at(5))
        let two = queue.delivery(now: Times.at(5), isPhoneReachable: true, force: true, policy: policy)
        #expect(two?.commands == [first, second])
        // Once the first is confirmed, it is no longer sent (the iPhone has it).
        queue.apply(.received(first.id), now: Times.at(6), policy: policy)
        queue.enqueue(third, now: Times.at(9))
        let three = queue.delivery(now: Times.at(9), isPhoneReachable: true, force: true, policy: policy)
        #expect(three?.commands == [second, third])
    }

    @Test("A batch is capped at the oldest commands")
    func batchCap() {
        var queue = WatchCommandQueue()
        for index in 0..<5 {
            queue.enqueue(.complete(TaskID("task-\(index)"), id: CommandID("cmd-\(index)"), issuedAt: Times.now))
        }
        let delivery = queue.delivery(now: Times.now, isPhoneReachable: true, force: true, policy: policy)
        #expect(delivery?.commands.map(\.id) == ["cmd-0", "cmd-1", "cmd-2"])
    }

    @Test("Unconfirmed commands are resent with growing delays")
    func resendBackoff() {
        #expect(policy.retryDelay(afterSend: 1) == 30)
        #expect(policy.retryDelay(afterSend: 2) == 60)
        #expect(policy.retryDelay(afterSend: 3) == 120)
        #expect(policy.retryDelay(afterSend: 4) == 240)
        #expect(policy.retryDelay(afterSend: 9) == 240)

        var queue = WatchCommandQueue()
        queue.enqueue(first, now: Times.now)
        // Due at once.
        let initial = queue.delivery(now: Times.now, isPhoneReachable: false, policy: policy)
        #expect(initial != nil)
        #expect(queue.nextAttemptAt == Times.at(30))
        let early = queue.delivery(now: Times.at(29), isPhoneReachable: false, policy: policy)
        #expect(early == nil)
        let retry = queue.delivery(now: Times.at(30), isPhoneReachable: false, policy: policy)
        #expect(retry?.commands == [first])
        #expect(retry?.needsGuaranteedDelivery == true)
        #expect(queue.nextAttemptAt == Times.at(90))
        // Forced sends (launch, iPhone reachable again) do not wait.
        let forced = queue.delivery(now: Times.at(31), isPhoneReachable: true, force: true, policy: policy)
        #expect(forced != nil)
        #expect(queue.changes[0].sendCount == 3)
    }

    @Test("Confirmed commands are only asked about again, by immediate message, while reachable")
    func statusQueries() {
        var queue = WatchCommandQueue()
        queue.enqueue(first, now: Times.now)
        _ = queue.delivery(now: Times.now, isPhoneReachable: true, force: true, policy: policy)
        queue.apply(.received(first.id), now: Times.at(1), policy: policy)
        #expect(queue.nextAttemptAt == Times.at(601))
        let early = queue.delivery(now: Times.at(600), isPhoneReachable: true, policy: policy)
        #expect(early == nil)
        // Not reachable: nothing (a status query never goes through the queued channel).
        let unreachable = queue.delivery(now: Times.at(601), isPhoneReachable: false, policy: policy)
        #expect(unreachable == nil)
        let query = queue.delivery(now: Times.at(601), isPhoneReachable: true, policy: policy)
        #expect(query?.commands == [first])
        #expect(query?.needsGuaranteedDelivery == false)
        // Final changes are never sent again.
        queue.apply(.synced(first.id), now: Times.at(700), policy: policy)
        #expect(queue.nextAttemptAt == nil)
        let late = queue.delivery(now: Times.at(99_999), isPhoneReachable: true, force: true, policy: policy)
        #expect(late == nil)
    }

    /// A snapshot built at `generatedAt` that lists `applied` as applied.
    func snapshot(at generatedAt: Date, applied: [CommandID] = []) -> TodaySnapshot {
        TodaySnapshot(generatedAt: generatedAt, items: [], appliedCommandIDs: applied)
    }

    @Test("Pruning: final changes stay for their day; unfinished ones never leave; the number is capped")
    func pruning() {
        var queue = WatchCommandQueue()
        let yesterday = Times.at(-86_400)
        let oldSynced = WatchCommand.complete("task-old", id: "cmd-old", issuedAt: yesterday)
        let oldPending = WatchCommand.complete("task-pending", id: "cmd-pending", issuedAt: yesterday)
        let oldFailed = WatchCommand.complete("task-failed", id: "cmd-failed", issuedAt: yesterday)
        queue.enqueue(oldSynced, now: yesterday)
        queue.enqueue(oldPending, now: yesterday)
        queue.enqueue(oldFailed, now: yesterday)
        queue.enqueue(first, now: Times.now)
        queue.apply(.synced(oldSynced.id), now: yesterday)
        queue.apply(.received(oldPending.id), now: yesterday)
        queue.apply(.failed(oldFailed.id, .offline), now: yesterday)
        queue.apply(.synced(first.id), now: Times.now)
        // The snapshot shows yesterday's change: it leaves; today's synced change stays for
        // the day ("Synced" on the row), unfinished ones stay whatever their age.
        let pruned = queue.prune(now: Times.now, calendar: Times.calendar, snapshot: snapshot(at: Times.now))
        #expect(pruned)
        #expect(queue.changes.map(\.id) == ["cmd-pending", "cmd-failed", "cmd-1"])

        for index in 0..<4 {
            let command = WatchCommand.complete("task-x", id: CommandID("cmd-x\(index)"), issuedAt: Times.now)
            queue.enqueue(command, now: Times.now)
            queue.apply(.synced(command.id), now: Times.now)
        }
        queue.prune(now: Times.now, calendar: Times.calendar, snapshot: .none, maximumFinalChanges: 2)
        #expect(queue.changes.map(\.id) == ["cmd-pending", "cmd-failed", "cmd-x2", "cmd-x3"])
    }

    @Test("After its day, a synced change leaves only once a snapshot reflects it")
    func syncedLeavesWhenReflected() {
        var queue = WatchCommandQueue()
        let lateEvening = Times.at(-12 * 3_600)  // 10 March, 23:00
        let syncedAt = lateEvening.addingTimeInterval(60)
        let command = WatchCommand.complete("task-a", id: "cmd-1", issuedAt: lateEvening)
        queue.enqueue(command, now: lateEvening)
        queue.apply(.received(command.id), now: lateEvening)
        queue.apply(.synced(command.id), now: syncedAt)
        #expect(queue.changes[0].settledAt == syncedAt)

        // The newest snapshot is from before the change became final and does not list it:
        // the Watch still needs the change to show the completion.
        let stale = snapshot(at: lateEvening.addingTimeInterval(-600))
        let droppedForStale = queue.prune(now: Times.now, calendar: Times.calendar, snapshot: stale)
        #expect(!droppedForStale)
        #expect(queue.changes.map(\.id) == ["cmd-1"])
        // Listed as applied: it leaves.
        let listing = snapshot(at: lateEvening.addingTimeInterval(-600), applied: ["cmd-1"])
        var listed = queue
        let droppedForListing = listed.prune(now: Times.now, calendar: Times.calendar, snapshot: listing)
        #expect(droppedForListing)
        #expect(listed.changes.isEmpty)
        // Built after it became final: it leaves too.
        let newer = snapshot(at: syncedAt.addingTimeInterval(60))
        var later = queue
        let droppedForNewer = later.prune(now: Times.now, calendar: Times.calendar, snapshot: newer)
        #expect(droppedForNewer)
        #expect(later.changes.isEmpty)
    }

    @Test("A change made before midnight and synced after it stays for the day it was synced")
    func settledAfterMidnight() {
        var queue = WatchCommandQueue()
        let beforeMidnight = Times.at(-11 * 3_600 - 60)  // 10 March, 23:59
        let afterMidnight = Times.at(-11 * 3_600 + 60)  // 11 March, 00:01
        let command = WatchCommand.complete("task-a", id: "cmd-1", issuedAt: beforeMidnight)
        queue.enqueue(command, now: beforeMidnight)
        queue.apply(.synced(command.id), now: afterMidnight)
        let reflecting = snapshot(at: Times.now, applied: ["cmd-1"])
        let droppedToday = queue.prune(now: Times.now, calendar: Times.calendar, snapshot: reflecting)
        #expect(!droppedToday)
        let droppedTomorrow = queue.prune(now: Times.at(86_400), calendar: Times.calendar, snapshot: reflecting)
        #expect(droppedTomorrow)
    }

    @Test("After its day a rejected change leaves; any final change leaves after a week")
    func rejectedAndMaximumAge() {
        var queue = WatchCommandQueue()
        let yesterday = Times.at(-86_400)
        let rejected = WatchCommand.complete("task-r", id: "cmd-r", issuedAt: yesterday)
        let synced = WatchCommand.complete("task-s", id: "cmd-s", issuedAt: yesterday)
        queue.enqueue(rejected, now: yesterday)
        queue.enqueue(synced, now: yesterday)
        queue.apply(.rejected(rejected.id, reason: "not_found"), now: yesterday)
        queue.apply(.synced(synced.id), now: yesterday)
        // No snapshot since: the synced change stays, the rejected one leaves.
        queue.prune(now: Times.now, calendar: Times.calendar, snapshot: .none)
        #expect(queue.changes.map(\.id) == ["cmd-s"])
        // The iPhone never sends a snapshot again: it leaves after a week.
        let droppedAfterFiveDays = queue.prune(now: Times.at(5 * 86_400), calendar: Times.calendar, snapshot: .none)
        #expect(!droppedAfterFiveDays)
        let droppedAfterWeek = queue.prune(now: Times.at(7 * 86_400), calendar: Times.calendar, snapshot: .none)
        #expect(droppedAfterWeek)
        #expect(queue.changes.isEmpty)
    }

    @Test("A queue saved before WP-33 (no settledAt) still loads and prunes")
    func olderQueueFormat() throws {
        var queue = WatchCommandQueue()
        let yesterday = Times.at(-86_400)
        queue.enqueue(.complete("task-a", id: "cmd-1", issuedAt: yesterday), now: yesterday)
        queue.apply(.synced("cmd-1"), now: yesterday)
        let encoded = try JSONSerialization.jsonObject(with: WatchMessageCoder.encode(queue))
        var json = try #require(encoded as? [String: Any])
        var changes = try #require(json["changes"] as? [[String: Any]])
        changes[0]["settledAt"] = nil
        json["changes"] = changes
        var decoded = try WatchMessageCoder.decode(
            WatchCommandQueue.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.changes[0].settledAt == nil)
        #expect(decoded.changes[0].state == .synced)
        // Without settledAt only the applied list tells that a snapshot reflects it.
        let unlisted = snapshot(at: Times.now)
        let droppedUnlisted = decoded.prune(now: Times.now, calendar: Times.calendar, snapshot: unlisted)
        #expect(!droppedUnlisted)
        let listing = snapshot(at: Times.now, applied: ["cmd-1"])
        let droppedListed = decoded.prune(now: Times.now, calendar: Times.calendar, snapshot: listing)
        #expect(droppedListed)
    }

    @Test("The completion overlay skips changes the snapshot reflects, and rejected ones")
    func completionOverlay() {
        var queue = WatchCommandQueue()
        queue.enqueue(first, now: Times.now)  // complete task-a
        #expect(queue.isCompleted("task-a", base: false))
        // The snapshot already shows the effect of cmd-1 (and maybe a later reopen on the iPhone).
        #expect(!queue.isCompleted("task-a", base: false, applied: ["cmd-1"]))
        queue.enqueue(second, now: Times.at(5))  // uncomplete task-a
        #expect(!queue.isCompleted("task-a", base: true))
        queue.apply(.rejected(second.id, reason: "forbidden"))
        #expect(queue.isCompleted("task-a", base: false))
    }

    @Test("The queue round-trips through JSON")
    func codable() throws {
        var queue = WatchCommandQueue()
        queue.enqueue(first, now: Times.now)
        queue.enqueue(third, now: Times.now)
        _ = queue.delivery(now: Times.now, isPhoneReachable: true, force: true, policy: policy)
        queue.apply(.failed(first.id, .accessExpired), now: Times.now, policy: policy)
        let decoded = try WatchMessageCoder.decode(WatchCommandQueue.self, from: WatchMessageCoder.encode(queue))
        #expect(decoded == queue)
    }
}
