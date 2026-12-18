import Foundation
import Synchronization
import Testing
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

/// A clock the tests move forward: the completions in a row are told apart by time.
private final class StepClock: Sendable {
    private let date = Mutex(Fixtures.referenceDate)
    var now: Date { date.withLock { $0 } }
    func advance(by seconds: TimeInterval) { date.withLock { $0 = $0.addingTimeInterval(seconds) } }
}

/// The steps ``UndoCoordinator/onPerform`` reported, in order.
@MainActor
private final class Offered {
    var steps: [UndoToast] = []
}

/// The status timers of an ``UndoCoordinator``, in the order they started. Each runs out
/// only when the test says so, also after it was cancelled.
private final class StatusTimers: Sendable {
    private let waiting = Mutex<[CheckedContinuation<Void, Never>?]>([])

    /// How many timers have started.
    var count: Int { waiting.withLock { $0.count } }

    func sleep() async {
        await withCheckedContinuation { continuation in
            waiting.withLock { $0.append(continuation) }
        }
    }

    /// Lets the timer that started `index`th (from 0) run out.
    func runOut(_ index: Int) {
        let continuation = waiting.withLock { waiting -> CheckedContinuation<Void, Never>? in
            defer { waiting[index] = nil }
            return waiting[index]
        }
        continuation?.resume()
    }
}

/// Completion feedback as one sequence (issue #410): completions in a row share one undo
/// step, and a repeating task's toast names the occurrence and the next one. English
/// sample data at the reference date.
@Suite("Completion feedback")
@MainActor
struct CompletionFeedbackTests {
    private let repository = makeRepository()
    private let clock = StepClock()

    private func makeCoordinator(_ repository: FixtureRepository) -> (UndoCoordinator, Offered) {
        let clock = clock
        let undo = UndoCoordinator(repository: repository, toastDuration: .seconds(60), now: { clock.now })
        let offered = Offered()
        undo.onPerform = { [offered] in offered.steps.append($0) }
        return (undo, offered)
    }

    private func task(_ sample: T) async throws -> TaskItem {
        try #require(await repository.task(sample.en))
    }

    // MARK: - Completions in a row

    @Test("Three completions in a row are one step: one message, and Undo reopens all three")
    func coalesces() async throws {
        let (undo, offered) = makeCoordinator(repository)
        let tasks = [try await task(.buyMilk), try await task(.callPlumber), try await task(.renewPassport)]

        #expect(await undo.toggleCompletion(of: tasks[0], playsFeedback: false))
        let first = try #require(undo.toast)
        #expect(first.action == .completed(title: tasks[0].title))
        #expect(!first.mergesPrevious)

        clock.advance(by: 1.5)
        #expect(await undo.toggleCompletion(of: tasks[1], playsFeedback: false))
        #expect(undo.toast == UndoToast(id: first.id, action: .completedTasks(count: 2), mergesPrevious: true))

        clock.advance(by: 3.9)
        #expect(await undo.toggleCompletion(of: tasks[2], playsFeedback: false))
        let merged = UndoToast(id: first.id, action: .completedTasks(count: 3), mergesPrevious: true)
        #expect(undo.toast == merged)
        #expect(undo.latestUndo == merged)
        #expect(offered.steps.map(\.action) == [
            .completed(title: tasks[0].title), .completedTasks(count: 2), .completedTasks(count: 3),
        ])
        #expect(offered.steps.map(\.id) == [first.id, first.id, first.id])

        await undo.undo()
        #expect(undo.toast == nil)
        #expect(undo.failure == nil)
        for task in tasks {
            #expect(await repository.task(task.id)?.isCompleted == false, "\(task.title) is open again")
        }
    }

    @Test("Redo of the step completes all of them again, and its undo reopens them")
    func redoesTheWholeStep() async throws {
        let (undo, _) = makeCoordinator(repository)
        let tasks = [try await task(.buyMilk), try await task(.callPlumber)]
        for task in tasks { await undo.toggleCompletion(of: task, playsFeedback: false) }
        let step = try #require(undo.toast)
        #expect(step.action == .completedTasks(count: 2))

        let inverse = try #require(await undo.revert(step.id, action: step.action))
        for task in tasks { #expect(await repository.task(task.id)?.isCompleted == false) }

        let redone = try #require(await undo.revert(inverse, action: step.action, isRedo: true))
        for task in tasks { #expect(await repository.task(task.id)?.isCompleted == true) }

        #expect(await undo.revert(redone, action: step.action) != nil)
        for task in tasks { #expect(await repository.task(task.id)?.isCompleted == false) }
    }

    @Test("A completion after a pause is a step of its own: Undo reopens only that task")
    func pauseEndsTheRun() async throws {
        let (undo, offered) = makeCoordinator(repository)
        let milk = try await task(.buyMilk)
        let plumber = try await task(.callPlumber)

        await undo.toggleCompletion(of: milk, playsFeedback: false)
        clock.advance(by: 4.5)
        await undo.toggleCompletion(of: plumber, playsFeedback: false)

        #expect(undo.toast?.action == .completed(title: plumber.title))
        #expect(offered.steps.allSatisfy { !$0.mergesPrevious })
        await undo.undo()
        #expect(await repository.task(plumber.id)?.isCompleted == false)
        #expect(await repository.task(milk.id)?.isCompleted == true)
    }

    @Test("Another change between two completions ends the run")
    func otherChangeEndsTheRun() async throws {
        let (undo, _) = makeCoordinator(repository)
        let milk = try await task(.buyMilk)
        let plumber = try await task(.callPlumber)
        let passport = try await task(.renewPassport)

        await undo.toggleCompletion(of: milk, playsFeedback: false)
        var urgent = passport
        urgent.priority = 1
        let command = try #require(Command.update(passport, to: urgent))
        #expect(await undo.perform(command, action: .priorityChanged(priority: 1)))
        await undo.toggleCompletion(of: plumber, playsFeedback: false)

        #expect(undo.toast?.action == .completed(title: plumber.title))
        await undo.undo()
        #expect(await repository.task(milk.id)?.isCompleted == true)
        #expect(await repository.task(plumber.id)?.isCompleted == false)
    }

    @Test("After Undo, the next completion starts a new step")
    func undoEndsTheRun() async throws {
        let (undo, _) = makeCoordinator(repository)
        let milk = try await task(.buyMilk)
        let plumber = try await task(.callPlumber)

        await undo.toggleCompletion(of: milk, playsFeedback: false)
        await undo.undo()
        await undo.toggleCompletion(of: plumber, playsFeedback: false)

        #expect(undo.toast?.action == .completed(title: plumber.title))
        #expect(undo.toast?.mergesPrevious == false)
        #expect(await repository.task(milk.id)?.isCompleted == false)
    }

    @Test("A dismissed toast is not joined")
    func dismissedToastEndsTheRun() async throws {
        let (undo, _) = makeCoordinator(repository)
        await undo.toggleCompletion(of: try await task(.buyMilk), playsFeedback: false)
        undo.dismissToast()
        let plumber = try await task(.callPlumber)
        await undo.toggleCompletion(of: plumber, playsFeedback: false)
        #expect(undo.toast?.action == .completed(title: plumber.title))
    }

    @Test("Reopening is never joined to a completion")
    func reopeningStandsAlone() async throws {
        let (undo, _) = makeCoordinator(repository)
        let milk = try await task(.buyMilk)
        await undo.toggleCompletion(of: milk, playsFeedback: false)
        let done = try #require(await repository.task(milk.id))
        await undo.toggleCompletion(of: done, playsFeedback: false)
        #expect(undo.toast?.action == .reopened(title: milk.title))
    }

    @Test("A task completed with its subtasks counts as one task of the run")
    func subtreeCountsOnce() async throws {
        let (undo, _) = makeCoordinator(repository)
        let parent = try await task(.longTitle)
        let subtask = try await task(.labelBoxes)
        let milk = try await task(.buyMilk)

        await undo.toggleCompletion(of: milk, playsFeedback: false)
        await undo.toggleCompletion(of: parent, playsFeedback: false)
        #expect(undo.toast?.action == .completedTasks(count: 2))
        #expect(await repository.task(subtask.id)?.isCompleted == true)

        await undo.undo()
        for id in [milk.id, parent.id, subtask.id] {
            #expect(await repository.task(id)?.isCompleted == false)
        }
    }

    @Test("With the window off, every completion is its own step")
    func windowOff() async throws {
        let undo = UndoCoordinator(
            repository: repository, toastDuration: .seconds(60), coalescingWindow: .zero,
            now: { Fixtures.referenceDate })
        await undo.toggleCompletion(of: try await task(.buyMilk), playsFeedback: false)
        let plumber = try await task(.callPlumber)
        await undo.toggleCompletion(of: plumber, playsFeedback: false)
        #expect(undo.toast?.action == .completed(title: plumber.title))
    }

    // MARK: - A repeating task

    private func repeating(dates: [CalendarDay]? = nil) async -> (FixtureRepository, TaskItem) {
        let data = Fixtures.sample(.english)
        let (series, planned) = Fixtures.repeatingSeries(.english)
        let repository = FixtureRepository(
            projects: data.projects, tasks: data.tasks + [series], calendar: Fixtures.referenceCalendar,
            now: { Fixtures.referenceDate })
        await repository.setOccurrenceDates(dates ?? planned, of: series.id)
        return (repository, series)
    }

    @Test("Completing an occurrence names it and the next one; Undo brings it back")
    func namesTheNextOccurrence() async throws {
        let (repository, series) = await repeating()
        let (undo, _) = makeCoordinator(repository)
        let today = CalendarDay(year: 2026, month: 3, day: 11)
        let nextWeek = CalendarDay(year: 2026, month: 3, day: 18)

        #expect(await undo.toggleCompletion(of: series, playsFeedback: false))
        #expect(undo.toast?.action == .completedOccurrence(
            RepeatCompletion(title: "Take out the bins", date: today, next: nextWeek)))

        await undo.undo()
        #expect(await repository.task(series.id)?.due == .allDay(today))
    }

    @Test("Completing the last occurrence says so")
    func namesTheLastOccurrence() async throws {
        let (repository, series) = await repeating(dates: [])
        let (undo, _) = makeCoordinator(repository)

        #expect(await undo.toggleCompletion(of: series, playsFeedback: false))
        #expect(await repository.task(series.id)?.isCompleted == true)
        #expect(undo.toast?.action == .completedOccurrence(
            RepeatCompletion(
                title: "Take out the bins", date: CalendarDay(year: 2026, month: 3, day: 11), next: nil)))
    }

    @Test("A repeating task joins a run of completions like any other")
    func occurrenceJoinsTheRun() async throws {
        let (repository, series) = await repeating()
        let (undo, _) = makeCoordinator(repository)
        let milk = try #require(await repository.task(T.buyMilk.en))

        await undo.toggleCompletion(of: milk, playsFeedback: false)
        await undo.toggleCompletion(of: series, playsFeedback: false)
        #expect(undo.toast?.action == .completedTasks(count: 2))

        await undo.undo()
        #expect(await repository.task(milk.id)?.isCompleted == false)
        #expect(await repository.task(series.id)?.due == series.due)
    }

    @Test("A completion that needs Retry names its occurrence once it is stored")
    func retryNamesTheOccurrence() async throws {
        let (repository, series) = await repeating()
        let (undo, _) = makeCoordinator(repository)
        await repository.setOffline(true)
        #expect(await undo.toggleCompletion(of: series, playsFeedback: false) == false)
        #expect(undo.toast == nil)
        #expect(undo.failure != nil)

        await repository.setOffline(false)
        await undo.retry()
        guard case let .completedOccurrence(completion)? = undo.toast?.action else {
            Issue.record("The toast names the occurrence: \(String(describing: undo.toast?.action))")
            return
        }
        #expect(completion.next == CalendarDay(year: 2026, month: 3, day: 18))
    }

    // MARK: - Statuses in a row (plan U2)

    /// The coordinator's side of the audit's case for a row that stays in its list:
    /// complete, reopen and complete again while the second write is still being stored.
    /// Each status's timer runs out only when the test says so, also after it was replaced
    /// (the worst case of a stale timer).
    @Test("Complete, reopen, complete again while the write waits: an older timeout leaves the newer status")
    func olderTimeoutLeavesNewerStatus() async throws {
        let timers = StatusTimers()
        let gate = WriteGate()
        let holdsWrites = Mutex(false)
        let gated = FailingWritesRepository(
            base: repository,
            beforeWrite: { _ in if holdsWrites.withLock({ $0 }) { await gate.pass() } },
            fails: { _ in false })
        let clock = clock
        let undo = UndoCoordinator(
            repository: gated, toastDuration: .seconds(5), now: { clock.now }, sleep: { _ in await timers.sleep() })
        let offered = Offered()
        undo.onPerform = { [offered] in offered.steps.append($0) }
        let milk = try await task(.buyMilk)

        #expect(await undo.toggleCompletion(of: milk, playsFeedback: false))
        #expect(await eventually { timers.count == 1 })
        let done = try #require(await repository.task(milk.id))
        #expect(await undo.toggleCompletion(of: done, playsFeedback: false))
        #expect(undo.toast?.action == .reopened(title: milk.title))
        #expect(await eventually { timers.count == 2 })

        holdsWrites.withLock { $0 = true }
        let reopened = try #require(await repository.task(milk.id))
        let completing = Task { await undo.toggleCompletion(of: reopened, playsFeedback: false) }
        await gate.reached()
        #expect(undo.toast?.action == .reopened(title: milk.title), "Nothing is said before the completion is stored")
        #expect(offered.steps.count == 2)

        timers.runOut(0)
        #expect(undo.toast?.action == .reopened(title: milk.title), "The first status's timer is not the reopening's")

        await gate.open()
        #expect(await completing.value)
        #expect(undo.toast?.action == .completed(title: milk.title))
        #expect(await eventually { timers.count == 3 })

        timers.runOut(1)
        #expect(undo.toast?.action == .completed(title: milk.title), "The reopening's timer leaves the newer status")

        timers.runOut(2)
        #expect(await eventually { undo.toast == nil }, "The status times out in its own time")
        #expect(undo.latestUndo?.action == .completed(title: milk.title), "Undo stays reachable")
        #expect(
            offered.steps.map(\.action) == [
                .completed(title: milk.title), .reopened(title: milk.title), .completed(title: milk.title),
            ], "Each stored change is offered, and announced, once")
    }

    @Test("A completion that fails is not offered as done; its Retry is, once")
    func failedCompletionIsOfferedOnceRetried() async throws {
        let (undo, offered) = makeCoordinator(repository)
        let milk = try await task(.buyMilk)
        await repository.setFailure(.throwingOnce(.offline))
        #expect(await undo.toggleCompletion(of: milk, playsFeedback: false) == false)
        #expect(offered.steps.isEmpty, "No success is announced")
        #expect(undo.toast == nil)
        #expect(undo.latestUndo == nil)
        #expect(undo.failure != nil)

        await undo.retry()
        #expect(offered.steps.map(\.action) == [.completed(title: milk.title)])
        #expect(undo.latestUndo?.action == .completed(title: milk.title))
        #expect(undo.failure == nil)
    }

    // MARK: - One haptic

    @Test("Which actions the Mac shows a status with Undo for")
    func isCompletion() {
        let occurrence = RepeatCompletion(
            title: "Water the plants", date: CalendarDay(year: 2026, month: 12, day: 8), next: nil)
        #expect(UndoAction.completed(title: "Buy milk").isCompletion)
        #expect(UndoAction.completedOccurrence(occurrence).isCompletion)
        #expect(UndoAction.completedTasks(count: 3).isCompletion)
        #expect(!UndoAction.reopened(title: "Buy milk").isCompletion)
        #expect(!UndoAction.deleted(title: "Buy milk").isCompletion)
        #expect(!UndoAction.skipped(title: "Water the plants").isCompletion)
    }

    @Test("The Assigned list plays the completion haptic once, after the completion is stored (#36)")
    func assignedListPlaysHapticOnceStored() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        await lists.assigned.toggleCompletion(of: try await task(.buyMilk))
        #expect(lists.undo.toast?.action == .completed(title: "Buy milk"))
        #expect(lists.undo.completionFeedbackCount == 1)
    }
}

/// Which undo stack the Mac's Edit › Undo acts on (issue #403).
@Suite("Undo stack choice")
struct UndoStackChoiceTests {
    private typealias Stack = UndoStackChoice.Stack

    @Test("A task change made after typing is undone first: Undo Skip, not Undo Typing")
    func newerWindowEntryWins() {
        let window = Stack(canAct: true, latest: 2)
        let typing = Stack(canAct: true, latest: 1)
        #expect(UndoStackChoice.index(in: [window, typing]) == 0)
    }

    @Test("Typing after a task change is undone first")
    func newerTypingWins() {
        let window = Stack(canAct: true, latest: 1)
        let typing = Stack(canAct: true, latest: 2)
        #expect(UndoStackChoice.index(in: [window, typing]) == 1)
    }

    @Test("A stack with nothing to undo is never chosen, however new")
    func emptyStackIsSkipped() {
        #expect(UndoStackChoice.index(in: [Stack(canAct: false, latest: 9), Stack(canAct: true, latest: 1)]) == 1)
        #expect(UndoStackChoice.index(in: [Stack(canAct: true, latest: 0), Stack(canAct: false, latest: 5)]) == 0)
    }

    @Test("Equally new, the window's stack comes first; nothing to undo chooses none")
    func tiesAndNone() {
        #expect(UndoStackChoice.index(in: [Stack(canAct: true, latest: 0), Stack(canAct: true, latest: 0)]) == 0)
        #expect(UndoStackChoice.index(in: [Stack(canAct: false, latest: 3), Stack(canAct: false, latest: 4)]) == nil)
        #expect(UndoStackChoice.index(in: []) == nil)
        #expect(UndoStackChoice.index(in: [Stack(canAct: true, latest: 7)]) == 0)
    }
}
