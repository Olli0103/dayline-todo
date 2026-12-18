import Testing
@testable import OpenTodoDesignSystem

/// A task row's own "done" look from the tap until the list answers, one attempt at a
/// time (``RowCompletionAttempts``, plan U2). The row's 1 s timer is played by a gate the
/// test opens, so no test waits for real time.
@Suite("Row completion attempts")
struct RowCompletionAttemptsTests {
    @Test("A tap starts an attempt; a second tap meanwhile does nothing")
    func secondTapWhilePending() throws {
        var attempts = RowCompletionAttempts()
        #expect(!attempts.isPending)
        let began = attempts.begin()
        #expect(began)
        let first = try #require(attempts.pending)
        let beganAgain = attempts.begin()
        #expect(!beganAgain, "The circle is already filled")
        #expect(attempts.pending == first)
    }

    @Test("The list's answer ends the attempt, and the row takes the next tap")
    func answerEndsTheAttempt() throws {
        var attempts = RowCompletionAttempts()
        _ = attempts.begin()
        let first = try #require(attempts.pending)
        let answered = attempts.end()
        #expect(answered)
        #expect(!attempts.isPending)
        let changedAgain = attempts.end()
        #expect(!changedAgain, "Another change of the task changes nothing")
        let staleTimeout = attempts.timeOut(first)
        #expect(!staleTimeout, "The answered attempt's timer ends nothing")
        let next = attempts.begin()
        #expect(next)
        #expect(attempts.pending != first, "The next tap is an attempt of its own")
    }

    @Test("An unanswered attempt times out, and the task can be completed again")
    func unansweredAttemptTimesOut() throws {
        var attempts = RowCompletionAttempts()
        _ = attempts.begin()
        let first = try #require(attempts.pending)
        let timedOut = attempts.timeOut(first)
        #expect(timedOut)
        #expect(!attempts.isPending)
        let again = attempts.begin()
        #expect(again)
    }

    /// The audit's case: the row stays in its list (a list with done tasks) through
    /// complete, reopen and complete again, and the second write is still being stored
    /// when the first attempt's timer runs out.
    @Test("Complete, reopen, complete again: the first timeout leaves the second attempt's look")
    func staleTimeoutKeepsTheNewerAttempt() throws {
        var attempts = RowCompletionAttempts()
        _ = attempts.begin()
        let first = try #require(attempts.pending)
        let stored = attempts.end()
        #expect(stored, "The list stored the completion and kept the row")
        let reopened = attempts.end()
        #expect(!reopened, "Reopening ends nothing more")
        let completedAgain = attempts.begin()
        #expect(completedAgain)
        let second = try #require(attempts.pending)
        #expect(second != first)

        let firstTimeout = attempts.timeOut(first)
        #expect(!firstTimeout, "The first timer runs out while the second write waits")
        #expect(attempts.pending == second, "The circle stays filled for the second attempt")

        let secondTimeout = attempts.timeOut(second)
        #expect(secondTimeout, "Unanswered, the second attempt times out in its own time")
        #expect(!attempts.isPending)
    }

    // MARK: - The timer

    @Test("A timer that is not cancelled runs out")
    func timerRunsOut() async {
        let gate = SleepGate()
        let timer = Task { await RowCompletionAttempts.timeoutRunsOut { await gate.sleep() } }
        await gate.reached()
        await gate.open()
        #expect(await timer.value)
    }

    /// SwiftUI cancels a `.task(id:)` when its ID changes: a newer attempt or the list's
    /// answer. Even when the cancelled sleep still returns, the timer ends nothing.
    @Test("A cancelled timer ends nothing, even when its sleep returns anyway")
    func cancelledTimerEndsNothing() async throws {
        let gate = SleepGate()
        var attempts = RowCompletionAttempts()
        _ = attempts.begin()
        let first = try #require(attempts.pending)
        let timer = Task { await RowCompletionAttempts.timeoutRunsOut { await gate.sleep() } }
        await gate.reached()

        _ = attempts.end()
        _ = attempts.begin()
        timer.cancel()
        await gate.open()

        let ranOut = await timer.value
        #expect(!ranOut)
        if ranOut { _ = attempts.timeOut(first) }
        #expect(attempts.isPending, "The newer attempt keeps its look")
    }

    @Test("The row's own sleep returns at once when cancelled, long before its timeout")
    func realSleepCancels() async {
        let timer = Task {
            await RowCompletionAttempts.timeoutRunsOut { try await Task.sleep(for: .seconds(600)) }
        }
        timer.cancel()
        #expect(await timer.value == false)
    }

    @Test("A sleep that fails ends nothing")
    func failingSleep() async {
        #expect(await RowCompletionAttempts.timeoutRunsOut { throw CancellationError() } == false)
    }
}

/// A sleep that returns only once the test opens the gate, and tells the test when it has
/// started: a deterministic stand-in for the row's timer.
private actor SleepGate {
    private var isOpen = false
    private var hasStarted = false
    private var sleeper: CheckedContinuation<Void, Never>?
    private var watchers: [CheckedContinuation<Void, Never>] = []

    /// Waits here until ``open()``, whether or not the task is cancelled meanwhile.
    func sleep() async {
        hasStarted = true
        for watcher in watchers { watcher.resume() }
        watchers.removeAll()
        guard !isOpen else { return }
        await withCheckedContinuation { sleeper = $0 }
    }

    /// Returns once a sleep has started.
    func reached() async {
        guard !hasStarted else { return }
        await withCheckedContinuation { watchers.append($0) }
    }

    func open() {
        isOpen = true
        sleeper?.resume()
        sleeper = nil
    }
}
