import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

@testable import OpenTodoFeatures

/// A task saved with Quick Add comes in with a motion only in the window or scene that saved
/// it; every other window of the account lists it without one (audit U3). Until then one
/// arrival served the whole process, so a save in one window moved the row in every window,
/// and replaced another window's motion. Invented data only; no test sleeps for the motion.
@Suite("New task arrival per window")
@MainActor
struct NewTaskArrivalTests {
    let repository = makeRepository()
    let store = InMemoryQuickAddDraftStore()

    /// A window's Quick Add, wired as `QuickAddModel.forApp(lists:)` wires it.
    private func quickAdd(in lists: TaskLists, arrival: NewTaskArrival? = nil) -> QuickAddModel {
        let model = QuickAddModel(
            repository: lists.repository, projects: lists.projects, store: store,
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        model.arrival = arrival ?? lists.undo.feedback.arrival
        return model
    }

    private func save(_ title: String, with model: QuickAddModel) async throws -> TaskID {
        model.present(in: .inbox)
        model.title = title
        try #require(await model.save())
        return try #require(model.lastSaved).task.id
    }

    // MARK: - Windows

    @Test("Only the window that saved moves the row, and both windows list the task")
    func onlyTheSavingWindow() async throws {
        let (first, runFirst) = makeLists(repository)
        let (second, runSecond) = makeLists(repository)
        defer {
            runFirst.cancel()
            runSecond.cancel()
        }
        #expect(first.undo.feedback.arrival !== second.undo.feedback.arrival)
        let milk = try await save("Buy milk", with: quickAdd(in: first))

        #expect(first.undo.feedback.arrival.id == milk)
        #expect(second.undo.feedback.arrival.id == nil)
        #expect(
            await eventually {
                first.inbox.tasks.contains { $0.id == milk } && second.inbox.tasks.contains { $0.id == milk }
            })
    }

    @Test("A save in another window neither moves nor cuts short this window's row")
    func overlappingWindows() async throws {
        let (first, runFirst) = makeLists(repository)
        let (second, runSecond) = makeLists(repository)
        defer {
            runFirst.cancel()
            runSecond.cancel()
        }
        let clock = ManualWait()
        let firstArrival = NewTaskArrival(wait: clock.wait)
        let secondArrival = NewTaskArrival(wait: clock.wait)
        let milk = try await save("Buy milk", with: quickAdd(in: first, arrival: firstArrival))
        let plumber = try await save("Call the plumber", with: quickAdd(in: second, arrival: secondArrival))

        #expect(firstArrival.id == milk)
        #expect(secondArrival.id == plumber)
        try #require(await settle { clock.count == 2 })
        clock.endOldest()
        #expect(await settle { firstArrival.id == nil })
        #expect(secondArrival.id == plumber, "The first window's time ends only its own motion")
        clock.endOldest()
        #expect(await settle { secondArrival.id == nil })
    }

    @Test("The Quick Entry panel's own Quick Add moves no window's row")
    func panelMovesNoRow() async throws {
        let (window, run) = makeLists(repository)
        defer { run.cancel() }
        let panel = QuickAddModel(
            repository: repository, projects: window.projects, store: store,
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        let eggs = try await save("Buy eggs", with: panel)

        #expect(window.undo.feedback.arrival.id == nil)
        #expect(await eventually { window.inbox.tasks.contains { $0.id == eggs } })
    }

    // MARK: - Expiry and overlap

    @Test("A row's motion ends on its own after its time")
    func expires() async throws {
        let clock = ManualWait()
        let arrival = NewTaskArrival(wait: clock.wait)
        arrival.show(TaskID("milk"))
        #expect(arrival.id == TaskID("milk"))
        try #require(await settle { clock.count == 1 })
        #expect(clock.durations == [NewTaskArrival.duration])
        #expect(arrival.id == TaskID("milk"))
        clock.endOldest()
        #expect(await settle { arrival.id == nil })
    }

    @Test("A newer task takes over at once, and the earlier one's end never clears it")
    func newerTakesOver() async throws {
        let clock = ManualWait()
        let arrival = NewTaskArrival(wait: clock.wait)
        arrival.show(TaskID("milk"))
        try #require(await settle { clock.count == 1 })
        arrival.show(TaskID("bread"))
        #expect(arrival.id == TaskID("bread"))
        try #require(await settle { clock.count == 2 })

        clock.endOldest()
        await settleQuietly()
        #expect(arrival.id == TaskID("bread"))
        clock.endOldest()
        #expect(await settle { arrival.id == nil })
    }

    @Test("The same task shown again gets its full time again")
    func sameTaskAgain() async throws {
        let clock = ManualWait()
        let arrival = NewTaskArrival(wait: clock.wait)
        arrival.show(TaskID("milk"))
        try #require(await settle { clock.count == 1 })
        arrival.show(TaskID("milk"))
        try #require(await settle { clock.count == 2 })

        clock.endOldest()
        await settleQuietly()
        #expect(arrival.id == TaskID("milk"), "The first time no longer counts")
        clock.endOldest()
        #expect(await settle { arrival.id == nil })
    }

    // MARK: - Sign-out

    @Test("After sign-out the next account's window moves nothing of the last account's")
    func signOut() async throws {
        let (old, runOld) = makeLists(repository)
        let milk = try await save("Buy milk", with: quickAdd(in: old))
        #expect(old.undo.feedback.arrival.id == milk)
        runOld.cancel()

        // The sign-in flow replaces the windows, on the next account's repository.
        let other = FixtureRepository(
            projects: [], tasks: [], calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        let (next, runNext) = makeLists(other)
        defer { runNext.cancel() }
        #expect(next.undo.feedback.arrival.id == nil)
    }

    @Test("A closed window's arrival goes with it while its motion's time still runs")
    func closedWhileRunning() async throws {
        let clock = ManualWait()
        weak var closed: NewTaskArrival?
        do {
            let arrival = NewTaskArrival(wait: clock.wait)
            closed = arrival
            arrival.show(TaskID("milk"))
            try #require(await settle { clock.count == 1 })
        }
        #expect(closed == nil, "The running time keeps nothing of the window")
        clock.endOldest()
        await settleQuietly()
    }

    @Test("Quick Add whose window has closed still saves, and moves no row")
    func closedWindow() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let model = quickAdd(in: lists)
        do {
            let gone = NewTaskArrival()
            model.arrival = gone
        }
        #expect(model.arrival == nil)
        let eggs = try await save("Buy eggs", with: model)
        #expect(lists.undo.feedback.arrival.id == nil)
        #expect(await repository.taskSnapshot(eggs)?.title == "Buy eggs")
    }
}

/// Waits that end only when the test ends them, oldest first, so no test sleeps for them.
@MainActor
private final class ManualWait {
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private(set) var durations: [Duration] = []

    var count: Int { waiting.count }

    func wait(_ duration: Duration) async throws {
        durations.append(duration)
        await withCheckedContinuation { waiting.append($0) }
    }

    func endOldest() {
        waiting.removeFirst().resume()
    }
}

/// Lets the main actor's waiting work run, without a clock, until `condition` holds.
@MainActor
private func settle(_ condition: @MainActor () -> Bool) async -> Bool {
    for _ in 0..<1_000 {
        if condition() { return true }
        await Task.yield()
    }
    return condition()
}

/// Lets the main actor's waiting work run, for a check that nothing changes.
@MainActor
private func settleQuietly() async {
    for _ in 0..<50 { await Task.yield() }
}
