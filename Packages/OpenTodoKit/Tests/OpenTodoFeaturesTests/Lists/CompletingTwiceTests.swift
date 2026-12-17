import Foundation
import Testing
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

/// A double tap on a task's completion (C-3, issue #36): a second tap while the first
/// completion is being stored, or one queued behind it, or made with the value a row still
/// shows. It completes the occurrence on screen once, never the next one, and shows no
/// error banner. English sample data at the reference date, with the fixtures' weekly series
/// "Take out the bins", due today.
@Suite("Completing a task twice")
@MainActor
struct CompletingTwiceTests {
    let today = CalendarDay(year: 2026, month: 3, day: 11)
    let nextWeek = CalendarDay(year: 2026, month: 3, day: 18)

    /// The sample data with the weekly series. Every write waits `latency` first, so a second
    /// tap comes while the first one is being stored.
    private func repository(latency: Duration = .zero) async -> (FixtureRepository, TaskItem) {
        let data = Fixtures.sample(.english)
        let (series, dates) = Fixtures.repeatingSeries(.english)
        let repository = FixtureRepository(
            projects: data.projects, tasks: data.tasks + [series], latency: latency,
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        await repository.setOccurrenceDates(dates, of: series.id)
        return (repository, series)
    }

    /// The completed record the fixture server writes for the series' occurrence on `day`.
    private func record(of series: TaskItem, on day: CalendarDay) -> TaskID {
        TaskID("\(series.id.rawValue):\(day)")
    }

    private func completedToday(_ series: TaskItem) -> UndoAction {
        .completedOccurrence(RepeatCompletion(title: series.title, date: today, next: nextWeek))
    }

    /// Where the second tap comes from. Each one ends in
    /// ``UndoCoordinator/toggleCompletion(of:playsFeedback:onCompleted:)``.
    enum SecondTap: String, CaseIterable, CustomTestStringConvertible, Sendable {
        /// The row's circle, or VoiceOver's Complete on the row.
        case circle
        /// The leading swipe or the context menu.
        case rowAction
        /// The Mac's Space key.
        case spaceKey

        var testDescription: String { rawValue }

        @MainActor
        func tap(_ task: TaskItem, in lists: TaskLists) async {
            switch self {
            case .circle: await lists.today.toggleCompletion(of: task)
            case .rowAction: await lists.toggleCompletionFromRow(task)
            case .spaceKey: await lists.undo.toggleCompletion(of: task, playsFeedback: true)
            }
        }
    }

    // MARK: - From a list

    @Test(
        "A second tap while the first completion is stored completes today's occurrence once, without an error banner",
        arguments: SecondTap.allCases)
    func secondTapWhileStoring(_ second: SecondTap) async throws {
        let (repository, series) = await repository(latency: .milliseconds(50))
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }

        async let first: Void = lists.today.toggleCompletion(of: series)
        async let again: Void = second.tap(series, in: lists)
        _ = await (first, again)

        #expect(await repository.task(series.id)?.due == .allDay(nextWeek))
        #expect(await repository.task(record(of: series, on: today))?.isCompleted == true)
        #expect(await repository.task(record(of: series, on: nextWeek)) == nil, "The next occurrence stays open")
        #expect(lists.undo.failure == nil, "No error banner")
        #expect(lists.undo.completionFeedbackCount == 1, "One success haptic")
        #expect(lists.undo.toast?.action == completedToday(series))
    }

    @Test("The Mac's Space key pressed twice on a repeating task shows no error banner")
    func spaceKeyTwiceShowsNoBanner() async throws {
        let (repository, series) = await repository(latency: .milliseconds(50))
        let undo = UndoCoordinator(repository: repository, toastDuration: .seconds(60), now: { Fixtures.referenceDate })

        async let first = undo.toggleCompletion(of: series, playsFeedback: true)
        async let second = undo.toggleCompletion(of: series, playsFeedback: true)
        let stored = await [first, second]

        #expect(stored.filter { $0 }.count == 1, "stored: \(stored)")
        #expect(undo.failure == nil, "The second press changes nothing and reports nothing")
        #expect(await repository.task(series.id)?.due == .allDay(nextWeek))
    }

    @Test("A second tap with the value the row still showed does not complete the next occurrence")
    func secondTapWithTheShownValue() async throws {
        let (repository, series) = await repository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }

        #expect(await lists.toggleCompletionFromRow(series))
        // The row takes taps again after a second, still with the task it showed.
        #expect(await !lists.toggleCompletionFromRow(series))

        #expect(await repository.task(series.id)?.due == .allDay(nextWeek))
        #expect(await repository.task(record(of: series, on: nextWeek)) == nil)
        #expect(lists.undo.failure == nil)
        #expect(lists.undo.completionFeedbackCount == 1)
        #expect(lists.undo.toast?.action == completedToday(series), "Not \"Completed 2 tasks\"")
    }

    @Test("A task tapped twice while the first completion is stored is completed once")
    func plainTaskTwice() async throws {
        let (repository, _) = await repository(latency: .milliseconds(50))
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let milk = try #require(await repository.task(T.buyMilk.en))

        async let first: Void = lists.today.toggleCompletion(of: milk)
        async let second: Void = lists.today.toggleCompletion(of: milk)
        _ = await (first, second)

        #expect(await repository.task(milk.id)?.completedAt == Fixtures.referenceDate)
        #expect(lists.undo.toast?.action == .completed(title: milk.title), "Not \"Completed 2 tasks\"")
        #expect(lists.undo.completionFeedbackCount == 1)
        #expect(lists.undo.failure == nil)
    }

    @Test("A repeating task that moved on elsewhere is not completed from the occurrence the row showed")
    func movedOnElsewhere() async throws {
        let (repository, series) = await repository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        // Another device completes today's occurrence before the row hears of it.
        let other = UndoCoordinator(
            repository: repository, toastDuration: .seconds(60), now: { Fixtures.referenceDate })
        #expect(await other.toggleCompletion(of: series, playsFeedback: false))

        #expect(await !lists.toggleCompletionFromRow(series))
        #expect(await repository.task(series.id)?.due == .allDay(nextWeek))
        #expect(lists.undo.failure == nil)
        #expect(lists.undo.toast == nil)
    }

    // MARK: - From the task detail

    /// The detail of `series`, loaded.
    private func detail(_ series: TaskItem, in lists: TaskLists) async -> (TaskDetailModel, Task<Void, Never>) {
        let detail = lists.detailModel(series.id)
        let run = Task { await detail.run() }
        #expect(await eventually { detail.task?.due == .allDay(today) })
        return (detail, run)
    }

    @Test("Two taps on the detail's checkmark complete the occurrence it showed once")
    func detailDoubleTap() async throws {
        let (repository, series) = await repository(latency: .milliseconds(20))
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = await detail(series, in: lists)
        defer { detailRun.cancel() }

        // The second tap waits for the first, and then finds the task on its next occurrence.
        async let first: Void = detail.toggleCompletion()
        async let second: Void = detail.toggleCompletion()
        _ = await (first, second)

        #expect(await repository.task(series.id)?.due == .allDay(nextWeek))
        #expect(await repository.task(record(of: series, on: nextWeek)) == nil, "The next occurrence stays open")
        #expect(lists.undo.failure == nil)
        #expect(lists.undo.toast?.action == completedToday(series))
    }

    @Test("Once the detail shows the next occurrence, a tap completes that one")
    func detailNextOccurrence() async throws {
        let (repository, series) = await repository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = await detail(series, in: lists)
        defer { detailRun.cancel() }

        await detail.toggleCompletion()
        #expect(await eventually { detail.task?.due == .allDay(nextWeek) })
        await detail.toggleCompletion()

        #expect(await repository.task(series.id)?.due == .allDay(nextWeek.adding(days: 7)))
        #expect(await repository.task(record(of: series, on: nextWeek))?.isCompleted == true)
        #expect(lists.undo.failure == nil)
    }

    @Test("Two taps on the detail's Skip skip the occurrence it showed once")
    func detailSkipTwice() async throws {
        let (repository, series) = await repository(latency: .milliseconds(20))
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = await detail(series, in: lists)
        defer { detailRun.cancel() }

        async let first: Void = detail.skipOccurrence()
        async let second: Void = detail.skipOccurrence()
        _ = await (first, second)

        #expect(await repository.task(series.id)?.due == .allDay(nextWeek))
        #expect(lists.undo.failure == nil)
        #expect(lists.undo.toast?.action == .skipped(title: series.title))
    }
}
