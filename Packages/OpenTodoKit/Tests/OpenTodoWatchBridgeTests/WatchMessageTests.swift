import Foundation
import Testing
import OpenTodoFixtures
import OpenTodoModel
@testable import OpenTodoWatchBridge

private func roundTrip<T: Codable>(_ value: T) throws -> T {
    try WatchMessageCoder.decode(T.self, from: WatchMessageCoder.encode(value))
}

@Suite("Watch messages")
struct WatchMessageTests {
    let now = Fixtures.referenceDate

    @Test("TodaySnapshot round-trips")
    func todaySnapshot() throws {
        let data = Fixtures.sample(.german)
        let buckets = TodayBucketing.buckets(for: data.tasks, now: now, calendar: Fixtures.referenceCalendar)
        let snapshot = TodaySnapshot(generatedAt: now, buckets: buckets)
        #expect(snapshot.items.count == buckets.count)
        #expect(snapshot.items.prefix(buckets.overdue.count).allSatisfy { $0.isOverdue })
        #expect(!snapshot.isTruncated)
        #expect(try roundTrip(snapshot) == snapshot)
    }

    @Test("TodaySnapshot stays small")
    func todaySnapshotIsCapped() throws {
        let data = Fixtures.largeTaskList()
        let buckets = TodayBucketing.buckets(for: data.tasks, now: now, calendar: Fixtures.referenceCalendar)
        #expect(buckets.count > TodaySnapshot.maximumItemCount)
        let snapshot = TodaySnapshot(generatedAt: now, buckets: buckets)
        #expect(snapshot.items.count == TodaySnapshot.maximumItemCount)
        #expect(snapshot.totalCount == buckets.count)
        #expect(snapshot.isTruncated)
        let encoded = try WatchMessageCoder.encode(snapshot)
        #expect(encoded.count < 16_000)
        #expect(try roundTrip(snapshot) == snapshot)
    }

    @Test("WatchCommand round-trips for every kind", arguments: WatchCommand.Kind.allCases)
    func watchCommand(kind: WatchCommand.Kind) throws {
        let command: WatchCommand = switch kind {
        case .complete: .complete("task-1", id: "cmd-1", issuedAt: now)
        case .uncomplete: .uncomplete("task-1", id: "cmd-2", issuedAt: now)
        case .createFromDictation:
            .createFromDictation(title: "Milch kaufen", taskID: "task-2", id: "cmd-3", issuedAt: now)
        }
        #expect(command.kind == kind)
        let decoded = try roundTrip(command)
        #expect(decoded == command)
        #expect(decoded.id == command.id)
        #expect(decoded.taskID == command.taskID)
    }

    @Test("A WatchCommand whose payload does not match its kind is rejected")
    func mismatchedPayload() throws {
        let valid = WatchCommand.complete("task-1", id: "cmd-1", issuedAt: now)
        let json = String(decoding: try WatchMessageCoder.encode(valid), as: UTF8.self)
            .replacingOccurrences(of: #""kind":"complete""#, with: #""kind":"createFromDictation""#)
        #expect(json.contains("createFromDictation"))
        #expect(throws: DecodingError.self) {
            try WatchMessageCoder.decode(WatchCommand.self, from: Data(json.utf8))
        }
    }

    @Test("Ack round-trips for every stage", arguments: Ack.Stage.allCases)
    func ack(stage: Ack.Stage) throws {
        let ack = Ack(id: "cmd-1", stage: stage, failure: .expired)
        #expect(try roundTrip(ack) == ack)
        #expect(ack.failure == (stage == .failed ? .expired : nil))
    }

    @Test("Ack stages map to the Watch sync states")
    func ackSyncState() {
        #expect(Ack.received("c").syncState == .sentToPhone)
        #expect(Ack.synced("c").syncState == .synced)
        #expect(Ack.failed("c", .accessExpired).syncState == .failed(.accessExpired))
        // An older Watch app cannot decode `certificate`: it is told what that was called before.
        #expect(Ack.failed("c", .certificate).failure == .offline)
        #expect(Ack(id: "c", stage: .failed).syncState == .failed(.contract()))
        #expect(Ack.rejected("c", reason: "forbidden").syncState == .rejected(reason: "forbidden"))
        #expect(Ack(id: "c", stage: .received, failure: .offline, reason: "x") == .received("c"))
    }

    @Test("WatchCommandBatch round-trips in order")
    func batch() throws {
        let batch = WatchCommandBatch([
            .complete("task-1", id: "cmd-1", issuedAt: now),
            .createFromDictation(title: "Task x", taskID: "task-2", id: "cmd-2", issuedAt: now),
            .uncomplete("task-1", id: "cmd-3", issuedAt: now),
        ])
        #expect(try roundTrip(batch).commands.map(\.id) == ["cmd-1", "cmd-2", "cmd-3"])
    }

    @Test("Completed items and applied command IDs round-trip")
    func completedItems() throws {
        let completed = TodaySnapshot.Item(
            id: "task-x", title: "Task x", due: .allDay(Times.today), isOverdue: false, isCompleted: true,
            completedAt: now)
        let snapshot = TodaySnapshot(
            generatedAt: now, buckets: Tasks.buckets, completed: [completed], appliedCommandIDs: ["cmd-1"])
        #expect(snapshot.items.last == completed)
        #expect(snapshot.openItemCount == 3)
        #expect(snapshot.totalCount == 3)
        #expect(try roundTrip(snapshot) == snapshot)
        // An open item never carries a completion time.
        let open = TodaySnapshot.Item(id: "t", title: "T", due: nil, isOverdue: false, completedAt: now)
        #expect(open.completedAt == nil)
    }

    @Test("Completed rows are capped and never push open rows below the cap")
    func completedCap() {
        let completed = (0..<15).map {
            TodaySnapshot.Item(id: TaskID("done-\($0)"), title: "Done", due: nil, isOverdue: false, isCompleted: true)
        }
        let snapshot = TodaySnapshot(generatedAt: now, buckets: Tasks.buckets, completed: completed)
        #expect(snapshot.items.count { $0.isCompleted } == TodaySnapshot.maximumCompletedItemCount)
        #expect(snapshot.openItemCount == 3)
    }

    @Test("The placeholder snapshot is recognisable")
    func placeholder() {
        #expect(TodaySnapshot.none.isPlaceholder)
        #expect(!TodaySnapshot(generatedAt: now, items: []).isPlaceholder)
    }
}

@Suite("Watch re-bucketing")
struct RebucketingTests {
    /// Built by the iPhone on 11 March at 11:00 (Berlin).
    var snapshot: TodaySnapshot {
        let completedToday = TodaySnapshot.Item(
            id: "task-done", title: "Task done", due: .allDay(Times.today), isOverdue: false, isCompleted: true,
            completedAt: Times.now)
        return TodaySnapshot(generatedAt: Times.now, buckets: Tasks.buckets, completed: [completedToday])
    }

    @Test("The same day: nothing changes")
    func sameDay() {
        #expect(snapshot.rebucketed(now: Times.at(3_600), calendar: Times.calendar) == snapshot)
    }

    @Test("After midnight: today's tasks become overdue, yesterday's completions drop out")
    func afterMidnight() {
        let nextMorning = Times.at(20 * 3_600)  // 12 March, 07:00
        let shown = snapshot.rebucketed(now: nextMorning, calendar: Times.calendar)
        #expect(shown.items.map(\.id) == [Tasks.overdue.id, Tasks.today.id, Tasks.timed.id])
        #expect(shown.items.allSatisfy { $0.isOverdue })
        #expect(shown.generatedAt == snapshot.generatedAt)
        #expect(shown.totalCount == snapshot.totalCount)
    }

    @Test("In an earlier time zone, a task not due yet is dropped")
    func earlierZone() {
        // A zoned due at 00:30 on 12 March in Berlin is still 11 March in New York.
        let early = Due.zoned(
            Times.today.adding(days: 1), hour: 0, minute: 30, timeZone: TimeZone(identifier: "Europe/Berlin")!)
        let item = TodaySnapshot.Item(id: "task-z", title: "Task z", due: early, isOverdue: false)
        var newYork = Calendar(identifier: .gregorian)
        newYork.timeZone = TimeZone(identifier: "America/New_York")!
        let snapshot = TodaySnapshot(generatedAt: Times.now, items: [item])
        #expect(snapshot.rebucketed(now: Times.now, calendar: newYork).items.map(\.id) == ["task-z"])
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        // In Tokyo it is already the 11th evening; 00:30 Berlin on the 12th is 08:30 on the 12th: upcoming.
        #expect(snapshot.rebucketed(now: Times.now, calendar: tokyo).items.isEmpty)
    }
}
