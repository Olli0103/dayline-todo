import Foundation
import Testing
@testable import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

private let now = Fixtures.referenceDate
private let calendar = Fixtures.referenceCalendar
private let today = CalendarDay(now, in: calendar)
private let tomorrow = today.adding(days: 1)

/// A completion names the occurrence of a repeating task that the screen showed, and the
/// repository drops it when the task as stored has moved on since (C-3b). A selection
/// shown before another window completed the occurrence completes the rest and leaves the
/// repeating task alone, without a failure banner.
@Suite("A completion of an occurrence that moved on is dropped without a failure")
@MainActor
struct DroppedCompletionTests {
    /// "plain", an open task, and "series", a daily series due today, both in the Inbox.
    private func repository() async -> FixtureRepository {
        var series = TaskItem(id: "series", title: "Water the plants", due: .allDay(today), createdAt: now)
        series.serverFacts.recurrence = "every day"
        let plain = TaskItem(id: "plain", title: "Plain", createdAt: now, position: 1)
        let repository = FixtureRepository(tasks: [plain, series], calendar: calendar, now: { now })
        await repository.setOccurrenceDates([tomorrow, tomorrow.adding(days: 1)], of: "series")
        return repository
    }

    /// The tasks as a selection showed them, and then another window completes today's
    /// occurrence of the series.
    private func selectionShownBeforeAnotherWindow(_ ids: [TaskID], in repository: FixtureRepository)
        async throws -> [TaskItem]
    {
        var shown: [TaskItem] = []
        for id in ids { shown.append(try #require(await repository.task(id))) }
        let series = try #require(shown.first { $0.id == "series" })
        try await repository.perform(.complete(series, at: now))
        #expect(await repository.task("series")?.due == .allDay(tomorrow))
        return shown
    }

    private func lists(_ repository: FixtureRepository) -> TaskLists {
        TaskLists(repository: repository, toastDuration: .seconds(60), now: { now }, calendar: calendar)
    }

    @Test("Complete on a selection with it completes the rest and leaves tomorrow's occurrence open")
    func selectionWithOthers() async throws {
        let repository = await repository()
        let lists = lists(repository)
        let shown = try await selectionShownBeforeAnotherWindow(["plain", "series"], in: repository)

        let outcome = await lists.completeAll(shown)

        #expect(outcome.succeeded)
        #expect(outcome.changed == 1)
        #expect(lists.undo.failure == nil)
        #expect(await repository.task("plain")?.isCompleted == true)
        #expect(await repository.task("series")?.due == .allDay(tomorrow), "tomorrow's occurrence stays open")
        #expect(lists.undo.toast?.action == .completed(title: "Plain"), "the step names what it completed")
    }

    @Test("Complete on the repeating task alone writes nothing and shows no failure")
    func repeatingTaskAlone() async throws {
        let repository = await repository()
        let lists = lists(repository)
        let shown = try await selectionShownBeforeAnotherWindow(["series"], in: repository)

        let outcome = await lists.completeAll(shown)

        #expect(outcome.succeeded)
        #expect(outcome.changed == 0)
        #expect(lists.undo.failure == nil)
        #expect(lists.undo.toast == nil)
        #expect(await repository.task("series")?.due == .allDay(tomorrow), "tomorrow's occurrence stays open")
    }
}
