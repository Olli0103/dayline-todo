import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// The background refresh (issue #156): the app's first background sync.
@Suite("Background refresh")
struct BackgroundRefreshTests {
    /// Records the steps; the sync step can be held until the test releases it.
    final class Steps: Sendable {
        private typealias State = (log: [String], gate: CheckedContinuation<Void, Never>?, holds: Bool)
        private let state = Mutex<State>(([], nil, false))

        init(holdSync: Bool = false) {
            state.withLock { $0.holds = holdSync }
        }

        var log: [String] { state.withLock { $0.log } }

        private func record(_ entry: String) { state.withLock { $0.log.append(entry) } }

        /// Lets a held sync step finish.
        func releaseSync() {
            let gate = state.withLock { state in
                defer { state.gate = nil }
                state.holds = false
                return state.gate
            }
            gate?.resume()
        }

        var isSyncWaiting: Bool { state.withLock { $0.gate != nil } }

        var steps: BackgroundRefreshSteps {
            BackgroundRefreshSteps(
                sync: { [self] in
                    record("sync")
                    await withCheckedContinuation { continuation in
                        let holds = state.withLock { state in
                            if state.holds { state.gate = continuation }
                            return state.holds
                        }
                        if !holds { continuation.resume() }
                    }
                    record("sync done")
                },
                cancelSync: { [self] in record("cancelSync") },
                reschedule: { [self] in record("reschedule") },
                scheduleNext: { [self] in record("scheduleNext") })
        }
    }

    @Test("Sync, then the reminders, then the next request; success")
    func order() async {
        let steps = Steps()
        let run = BackgroundRefreshRun(steps: steps.steps)
        #expect(await run.run())
        #expect(steps.log == ["sync", "sync done", "reschedule", "scheduleNext"])
        // Expiring after the end changes nothing.
        run.expire()
        #expect(steps.log == ["sync", "sync done", "reschedule", "scheduleNext"])
        #expect(await run.run())
    }

    @Test("Expiration stops the run: no reminders step, sync cancelled, next request made, failure")
    func expiration() async throws {
        let steps = Steps(holdSync: true)
        let run = BackgroundRefreshRun(steps: steps.steps)
        let result = Task { await run.run() }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while !steps.isSyncWaiting, clock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(steps.isSyncWaiting)

        run.expire()
        #expect(await result.value == false)
        // The held sync ends later; the run never reschedules or reports again.
        steps.releaseSync()
        try await Task.sleep(for: .milliseconds(50))
        #expect(!steps.log.contains("reschedule"))
        #expect(steps.log.filter { $0 == "scheduleNext" }.count == 1)
        #expect(steps.log.contains("cancelSync"))
        run.expire()
        #expect(steps.log.filter { $0 == "cancelSync" }.count == 1)
    }

    @Test("Expiration reports failure immediately while the reminders step is still waiting")
    func expirationDuringReminders() async throws {
        let entered = AsyncStream.makeStream(of: CheckedContinuation<Void, Never>.self)
        let requests = Mutex(0)
        let run = BackgroundRefreshRun(
            steps: BackgroundRefreshSteps(
                sync: {}, cancelSync: {},
                reschedule: {
                    // A shared OS request can remain in flight when the system's time expires.
                    await withCheckedContinuation { entered.continuation.yield($0) }
                }, scheduleNext: { requests.withLock { $0 += 1 } }))
        let result = Task { await run.run() }
        var iterator = entered.stream.makeAsyncIterator()
        let release = try #require(await iterator.next())
        defer { release.resume() }
        let started = ContinuousClock.now
        run.expire()
        #expect(await result.value == false)
        if ProcessInfo.processInfo.environment["DAYLINE_LARGE_ACCOUNT"] == "1" {
            print("PERF expiration to background result: \(started.duration(to: .now))")
        }
        run.expire()
        #expect(requests.withLock { $0 } == 1)
    }

    @Test("Expiration cancels the sync step at once, so its run loses this owner before expire() returns")
    func expirationLeavesSyncAtOnce() async throws {
        let entered = AsyncStream.makeStream(of: Void.self)
        let left = Mutex(false)
        let parked = Mutex<CheckedContinuation<Void, Never>?>(nil)
        let run = BackgroundRefreshRun(
            steps: BackgroundRefreshSteps(
                sync: {
                    // Waits as SyncEngine's callers do: the cancellation handler gives the run up.
                    await withTaskCancellationHandler {
                        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                            let cancelled = parked.withLock { parked -> Bool in
                                if Task.isCancelled { return true }
                                parked = continuation
                                return false
                            }
                            if cancelled { continuation.resume() }
                            entered.continuation.yield()
                        }
                    } onCancel: {
                        left.withLock { $0 = true }
                        parked.withLock { parked in
                            defer { parked = nil }
                            return parked
                        }?.resume()
                    }
                }, cancelSync: {}, reschedule: {}, scheduleNext: {}))
        let result = Task { await run.run() }
        var iterator = entered.stream.makeAsyncIterator()
        try #require(await iterator.next() != nil)

        run.expire()
        #expect(left.withLock { $0 }, "the step was cancelled synchronously")
        #expect(await result.value == false)
    }

    @Test("Expiration as the last step ends: one result, one next request, one cancel")
    func expirationAsLastStepEnds() async {
        let log = Mutex<[String]>([])
        let slot = Mutex<BackgroundRefreshRun?>(nil)
        let run = BackgroundRefreshRun(
            steps: BackgroundRefreshSteps(
                sync: {}, cancelSync: { log.withLock { $0.append("cancelSync") } }, reschedule: {},
                publish: {
                    // The system's expiration handler runs while the last step returns.
                    slot.withLock { $0 }?.expire()
                    log.withLock { $0.append("publish") }
                }, scheduleNext: { log.withLock { $0.append("scheduleNext") } }))
        slot.withLock { $0 = run }

        #expect(await run.run() == false)
        run.expire()
        #expect(await run.run() == false)
        // The cancel runs in a task of its own; it is the only thing left to come.
        for _ in 0..<10_000 where !log.withLock({ $0.contains("cancelSync") }) { await Task.yield() }
        #expect(log.withLock { $0.filter { $0 == "scheduleNext" }.count } == 1)
        #expect(log.withLock { $0.filter { $0 == "cancelSync" }.count } == 1)
    }

    @Test("Expired before it ran: it reports failure without running")
    func expiredBeforeRun() async {
        let steps = Steps()
        let run = BackgroundRefreshRun(steps: steps.steps)
        run.expire()
        #expect(await run.run() == false)
        #expect(!steps.log.contains("sync"))
        #expect(steps.log.filter { $0 == "scheduleNext" }.count == 1)
    }

    @Test("Sync only while signed in and no new sign-in is pending")
    func gate() {
        #expect(BackgroundSyncGate.mayRun(isAttached: true, status: .active))
        #expect(!BackgroundSyncGate.mayRun(isAttached: false, status: .active))
        #expect(!BackgroundSyncGate.mayRun(isAttached: false, status: nil))
        #expect(!BackgroundSyncGate.mayRun(isAttached: true, status: .accessExpired))
        #expect(!BackgroundSyncGate.mayRun(isAttached: true, status: .tokenRejected))
    }
}

/// Reading the account’s sparse scheduling data.
@Suite("Repository reminder source")
struct RepositoryReminderSourceTests {
    @Test("Reads tasks with live reminders, including a parked task without a project")
    func collects() async throws {
        let calendar = Fixtures.referenceCalendar
        let now = Fixtures.referenceDate
        let project = Project(id: "p", name: "Project")
        let today = CalendarDay(now, in: calendar)
        let tasks = [
            TaskItem(id: "inbox", title: "Inbox", createdAt: now),
            TaskItem(id: "dated", title: "Dated", due: Due(date: today), createdAt: now),
            TaskItem(id: "inProject", title: "In project", projectID: "p", createdAt: now),
            TaskItem(id: "parked", title: "Parked", start: .someday, createdAt: now),
            TaskItem(id: "unrelated", title: "Unrelated", createdAt: now),
            TaskItem(id: "done", title: "Done", completedAt: now, createdAt: now),
        ]
        let reminders = [
            timeReminder("r-inbox", task: "inbox", fireAt: now.adding(minutes: 5)),
            timeReminder("r-dated", task: "dated", kind: .relative, fireAt: now.adding(minutes: 6), offset: 0),
            timeReminder("r-project", task: "inProject", fireAt: now.adding(minutes: 7)),
            timeReminder("r-parked", task: "parked", fireAt: now.adding(minutes: 8)),
            timeReminder("r-done", task: "done", fireAt: now.adding(minutes: 8)),
            timeReminder("r-deleted", task: "inbox", fireAt: now.adding(minutes: 9), deleted: true),
        ]
        let repository = FixtureRepository(
            projects: [project], tasks: tasks, reminders: reminders, calendar: calendar, now: { now })
        let snapshot = try await RepositoryReminderSource(repository: repository).reminderSnapshot()
        #expect(Set(snapshot.tasks.map(\.id)) == ["inbox", "dated", "inProject", "parked"])
        #expect(snapshot.reminders.map(\.id) == ["r-dated", "r-inbox", "r-parked", "r-project"])
        #expect(snapshot.projects.map(\.id) == ["p"])
        #expect(
            ReminderSelection.select(snapshot, now: now).map(\.reminderID) == [
                "r-inbox", "r-dated", "r-project", "r-parked",
            ])
    }
}
