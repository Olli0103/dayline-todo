import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoRepository

/// A repeating task completed twice from the value the user saw (C-3), against the live
/// repository and the fake server, which plans the series' dates. The second tap is a tap
/// queued behind the first (the task detail), a row that takes taps again after a second,
/// or the Mac's Space key pressed twice. It must neither complete the next occurrence nor
/// show an error.
@Suite("Completing the occurrence the user saw, twice", .timeLimit(.minutes(2)))
@MainActor
struct CompletingAnOccurrenceTwiceTests {
    private static let today = CalendarDay(year: 2026, month: 3, day: 11)
    private static let nextWeek = today.adding(days: 7)

    /// A weekly series due today, synced, and the value a row or the detail shows of it.
    private func seriesShown() async throws -> (Harness, TaskItem) {
        let h = try await Harness(.inMemory)
        let series = TaskItem(
            id: "series", title: "Synthetic bins", due: .allDay(Self.today), createdAt: Fixtures.referenceDate)
        h.server.seedSeries(series, next: [Self.nextWeek, Self.nextWeek.adding(days: 7)])
        await h.repository.refresh()
        let seen = try #require(try await h.task("series"))
        #expect(seen.isRecurring)
        return (h, seen)
    }

    private func coordinator(_ h: Harness) -> UndoCoordinator {
        UndoCoordinator(repository: h.repository, toastDuration: .seconds(60), now: { h.clock.now })
    }

    @Test("A second completion of the occurrence the user saw does not complete the next one")
    func secondCompletionAfterTheFirst() async throws {
        let (h, seen) = try await seriesShown()
        let undo = coordinator(h)

        #expect(await undo.toggleCompletion(of: seen, playsFeedback: true))
        // The second tap, with the same task value: queued behind the first, or the row
        // taking taps again after a second.
        #expect(await !undo.toggleCompletion(of: seen, playsFeedback: true))

        let completions = h.server.requests.filter { $0.hasSuffix("/complete") }
        #expect(completions.count == 1, "occurrence completions sent: \(completions)")
        let stored = try await h.task("series")
        #expect(stored?.due == .allDay(Self.nextWeek), "series due after two taps: \(String(describing: stored?.due))")
        #expect(undo.failure == nil, "No error for a tap whose change was already made")
        #expect(undo.completionFeedbackCount == 1)
        #expect(
            undo.toast?.action
                == .completedOccurrence(RepeatCompletion(title: seen.title, date: Self.today, next: Self.nextWeek)))
    }

    @Test("A double tap while the first completion is still being sent completes once and shows no error")
    func doubleTapWhileSending() async throws {
        let (h, seen) = try await seriesShown()
        let undo = coordinator(h)

        async let first = undo.toggleCompletion(of: seen, playsFeedback: true)
        async let second = undo.toggleCompletion(of: seen, playsFeedback: true)
        let stored = await [first, second]

        #expect(stored.filter { $0 }.count == 1, "stored: \(stored)")
        let completions = h.server.requests.filter { $0.hasSuffix("/complete") }
        #expect(completions.count == 1, "occurrence completions sent: \(completions)")
        #expect(try await h.task("series")?.due == .allDay(Self.nextWeek))
        #expect(undo.failure == nil, "No error banner for the second tap (the Mac's Space key, the row)")
    }

    @Test("Two windows completing the occurrence at once complete it once and show no error")
    func twoWindowsAtOnce() async throws {
        let (h, seen) = try await seriesShown()
        // Each window has its own undo coordinator, so neither knows of the other's tap:
        // the repository drops the second completion (C-3b).
        let left = coordinator(h)
        let right = coordinator(h)

        async let first = left.toggleCompletion(of: seen, playsFeedback: true)
        async let second = right.toggleCompletion(of: seen, playsFeedback: true)
        let stored = await [first, second]

        #expect(stored.filter { $0 }.count == 1, "stored: \(stored)")
        let completions = h.server.requests.filter { $0.hasSuffix("/complete") }
        #expect(completions.count == 1, "occurrence completions sent: \(completions)")
        #expect(try await h.task("series")?.due == .allDay(Self.nextWeek))
        #expect(left.failure == nil && right.failure == nil, "No error banner in either window")
        #expect(left.completionFeedbackCount + right.completionFeedbackCount == 1)
    }
}
