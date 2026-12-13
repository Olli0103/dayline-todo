import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Synchronization
import Testing
@testable import OpenTodoRepository

/// Per-command sync state and "completed today" on FixtureRepository (issue #75), from its
/// scripted mode.
@Suite("FixtureRepository: command sync state")
struct FixtureCommandSyncStateTests {
    let task = TaskItem(
        id: "task-a", title: "Task A", due: .allDay(CalendarDay(year: 2026, month: 3, day: 11)),
        createdAt: Fixtures.referenceDate.addingTimeInterval(-86_400))
    let other = TaskItem(id: "task-b", title: "Task B", createdAt: Fixtures.referenceDate.addingTimeInterval(-86_400))

    func repository() -> FixtureRepository {
        FixtureRepository(
            tasks: [task, other], calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
    }

    @Test("Unknown until performed; online it is confirmed at once")
    func online() async throws {
        let repository = repository()
        #expect(await repository.commandSyncStateSnapshot("cmd-1") == .unknown)
        try await repository.perform(.complete(task, at: Fixtures.referenceDate, id: "cmd-1"))
        #expect(await repository.commandSyncStateSnapshot("cmd-1") == .confirmed)
    }

    @Test("Offline: pending until the repository is back online")
    func offline() async throws {
        let repository = repository()
        await repository.setOffline(true)
        try await repository.perform(.complete(task, at: Fixtures.referenceDate, id: "cmd-1"))
        #expect(await repository.commandSyncStateSnapshot("cmd-1") == .pending)
        await repository.setOffline(false)
        #expect(await repository.commandSyncStateSnapshot("cmd-1") == .confirmed)
    }

    @Test("Failing sync: failed; Retry while it still fails keeps it failed; Retry after the fix confirms it")
    func failedThenRetried() async throws {
        let repository = repository()
        await repository.setFailure(.failingSync(.expired))
        try await repository.perform(.complete(task, at: Fixtures.referenceDate, id: "cmd-1"))
        #expect(await repository.commandSyncStateSnapshot("cmd-1") == .failed(.expired))
        await repository.retryFailed()
        #expect(await repository.commandSyncStateSnapshot("cmd-1") == .failed(.expired))
        await repository.setFailure(nil)
        await repository.retryFailed()
        #expect(await repository.commandSyncStateSnapshot("cmd-1") == .confirmed)
    }

    @Test("Refused by the server: rejected, and it stays rejected")
    func rejected() async throws {
        let repository = repository()
        await repository.setFailure(.rejecting(reason: "forbidden"))
        try await repository.perform(.complete(task, at: Fixtures.referenceDate, id: "cmd-1"))
        #expect(await repository.commandSyncStateSnapshot("cmd-1") == .rejected(reason: "forbidden"))
        await repository.setFailure(nil)
        try await repository.perform(.complete(other, at: Fixtures.referenceDate, id: "cmd-2"))
        #expect(await repository.commandSyncStateSnapshot("cmd-1") == .rejected(reason: "forbidden"))
        #expect(await repository.commandSyncStateSnapshot("cmd-2") == .confirmed)
    }

    @Test("Undone while queued: cancelled; the undo has nothing to send")
    func cancelled() async throws {
        let repository = repository()
        await repository.setOffline(true)
        try await repository.perform(.complete(task, at: Fixtures.referenceDate, id: "cmd-1"))
        let undo = try await repository.undo("cmd-1")
        #expect(await repository.commandSyncStateSnapshot("cmd-1") == .cancelled)
        #expect(await repository.commandSyncStateSnapshot(undo) == .confirmed)
        // Undone after it was synced: the inverse is queued like any command.
        try await repository.perform(.complete(other, at: Fixtures.referenceDate, id: "cmd-2"))
        await repository.setOffline(false)
        await repository.setOffline(true)
        let inverse = try await repository.undo("cmd-2")
        #expect(await repository.commandSyncStateSnapshot("cmd-2") == .confirmed)
        #expect(await repository.commandSyncStateSnapshot(inverse) == .pending)
    }

    @Test("The stream yields the current state, then each change once")
    func stream() async throws {
        let repository = repository()
        await repository.setOffline(true)
        var states = repository.commandSyncState("cmd-1").makeAsyncIterator()
        #expect(await states.next() == .unknown)
        try await repository.perform(.complete(task, at: Fixtures.referenceDate, id: "cmd-1"))
        #expect(await states.next() == .pending)
        // Unrelated changes do not repeat it.
        try await repository.perform(.complete(other, at: Fixtures.referenceDate, id: "cmd-2"))
        await repository.setOffline(false)
        #expect(await states.next() == .confirmed)
    }
}

@Suite("FixtureRepository: completed today")
struct FixtureCompletedTodayTests {
    @Test("Completions of today, most recent first; reopened tasks drop out")
    func completedToday() async throws {
        let clock = MovingClock()
        let tasks = [
            TaskItem(id: "a", title: "A", createdAt: Fixtures.referenceDate.addingTimeInterval(-86_400)),
            TaskItem(id: "b", title: "B", createdAt: Fixtures.referenceDate.addingTimeInterval(-86_400)),
            TaskItem(
                id: "yesterday", title: "Yesterday", completedAt: Fixtures.referenceDate.addingTimeInterval(-86_400),
                createdAt: Fixtures.referenceDate.addingTimeInterval(-2 * 86_400)),
        ]
        let repository = FixtureRepository(tasks: tasks, calendar: Fixtures.referenceCalendar, now: clock.closure)
        let stream = repository.completedToday()
        try await repository.perform(.complete(tasks[0], at: clock.now))
        clock.advance(by: 60)
        try await repository.perform(.complete(tasks[1], at: clock.now, id: "complete-b"))
        #expect(await repository.completedTodaySnapshot().map(\.id) == ["b", "a"])
        #expect(await firstValue(from: stream) { $0.count == 2 }?.map(\.id) == ["b", "a"])

        try await repository.undo("complete-b")
        #expect(await repository.completedTodaySnapshot().map(\.id) == ["a"])

        clock.advance(by: 86_400)
        #expect(await repository.completedTodaySnapshot().isEmpty)
    }
}

/// A clock the test moves by hand.
final class MovingClock: Sendable {
    private let date = Mutex(Fixtures.referenceDate)

    var now: Date { date.withLock { $0 } }

    func advance(by seconds: TimeInterval) {
        date.withLock { $0 = $0.addingTimeInterval(seconds) }
    }

    var closure: @Sendable () -> Date { { self.now } }
}
