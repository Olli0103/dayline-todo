import Foundation
import Testing
import OpenTodoAPI
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoRepository

/// Completing and skipping the current occurrence of a repeating task from a window
/// (issue #221): the row's checkmark and Skip, the task detail, the undo toast and the
/// write-failure alert. English sample data at the reference date, with the fixtures'
/// weekly series "Take out the bins", due today.
@Suite("Repeating tasks: complete and skip")
@MainActor
struct OccurrenceActionsTests {
    let repository: FixtureRepository
    let series: TaskItem
    let today = CalendarDay(year: 2026, month: 3, day: 11)
    let nextWeek = CalendarDay(year: 2026, month: 3, day: 18)

    init() async {
        let data = Fixtures.sample(.english)
        let (series, dates) = Fixtures.repeatingSeries(.english)
        repository = FixtureRepository(
            projects: data.projects, tasks: data.tasks + [series], calendar: Fixtures.referenceCalendar,
            now: { Fixtures.referenceDate })
        await repository.setOccurrenceDates(dates, of: series.id)
        self.series = series
    }

    @Test("The checkmark completes today's occurrence: the task moves on a week; Undo brings it back")
    func complete() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(series.due == .allDay(today))
        #expect(await eventually { lists.today.buckets.today.contains { $0.id == series.id } })

        #expect(await lists.toggleCompletionFromRow(series))
        #expect(await repository.task(series.id)?.isCompleted == false)
        #expect(await repository.task(series.id)?.due == .allDay(nextWeek))
        let record = try #require(await repository.task(TaskID("\(series.id.rawValue):\(today)")))
        #expect(record.completedAt == Fixtures.referenceDate)
        // The undo step is registered when the action returns, not after the lists update.
        // It names the occurrence and the next one (issue #410).
        let completed = UndoAction.completedOccurrence(
            RepeatCompletion(title: "Take out the bins", date: today, next: nextWeek))
        #expect(lists.undo.toast?.action == completed)
        #expect(lists.undo.failure == nil)

        // The task leaves Today; the lists' observation of the change keeps the toast.
        #expect(await eventually { !lists.today.buckets.all.contains { $0.id == series.id } })
        #expect(await staysTrue { lists.undo.toast?.action == completed })

        await lists.undo.undo()
        #expect(lists.undo.toast == nil)
        #expect(await repository.task(series.id)?.due == .allDay(today))
        #expect(await repository.task(record.id)?.isDeleted == true)
        #expect(await eventually { lists.today.buckets.today.contains { $0.id == series.id } })
    }

    @Test("Skip moves the task on without a completed record; the toast says Skipped and undoes it")
    func skip() async {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(TaskRowAction.skip.applies(to: series))

        #expect(await lists.skipFromRow(series))
        #expect(await repository.task(series.id)?.due == .allDay(nextWeek))
        #expect(await repository.task(TaskID("\(series.id.rawValue):\(today)")) == nil)
        #expect(lists.undo.toast?.action == .skipped(title: "Take out the bins"))
        #expect(lists.undo.failure == nil)

        await lists.undo.undo()
        #expect(await repository.task(series.id)?.due == .allDay(today))
    }

    @Test("Skip is offered only for a repeating task with a date")
    func skipOffered() async throws {
        let milk = try #require(await repository.task(T.buyMilk.en))
        #expect(!TaskRowAction.skip.applies(to: milk))
        var undated = series
        undated.due = nil
        #expect(!TaskRowAction.skip.applies(to: undated))
        for action in TaskRowAction.allCases where action != .skip {
            #expect(action.applies(to: milk))
        }

        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await lists.skipFromRow(milk) == false)
        #expect(lists.undo.toast == nil)
    }

    @Test("Offline, the skip is not stored: the alert offers Retry, which sends it once back online")
    func skipOffline() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        await repository.setOffline(true)

        #expect(await lists.skipFromRow(series) == false)
        let failure = try #require(lists.undo.failure)
        #expect(failure.reason == .needsConnection(.offline))
        #expect(failure.canRetry)
        #expect(await repository.task(series.id)?.due == .allDay(today))

        await repository.setOffline(false)
        await lists.undo.retry()
        #expect(lists.undo.failure == nil)
        #expect(await repository.task(series.id)?.due == .allDay(nextWeek))
        #expect(lists.undo.toast?.action == .skipped(title: "Take out the bins"))
    }

    @Test("A write this client refuses is reported as such, not as a conflict")
    func refusedWrite() async throws {
        var undated = series
        undated.id = "undated-series"
        undated.due = nil
        try await repository.perform(.create(id: "add-undated", task: undated))
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }

        #expect(await lists.toggleCompletionFromRow(undated) == false)
        #expect(lists.undo.failure?.reason == .unsupported(.recurringCompletion))
        #expect(lists.undo.failure?.canRetry == false)
    }

    @Test("A viewer's refusal and a missing connection have their own reasons, not a conflict (issue #223)")
    func failureReasons() {
        let forbidden = OpenTodoRefusal(statusCode: 403, code: .forbidden, message: "m")
        #expect(WriteFailure.Reason(forbidden) == .readOnly)
        #expect(WriteFailure.Reason(OpenTodoRefusal(statusCode: 400, code: .notAnOccurrence)) == .conflict)
        #expect(WriteFailure.Reason(AppError.offline) == .needsConnection(.offline))
        #expect(WriteFailure.Reason(AppError.certificate) == .needsConnection(.certificate))
        #expect(WriteFailure.Reason(AppError.timeout()) == .needsConnection(.timeout()))
        #expect(WriteFailure.Reason(AppError.tunnelUnavailable()) == .needsConnection(.tunnelUnavailable()))
        #expect(WriteFailure.Reason(AppError.server(statusCode: 503)) == .error(.server(statusCode: 503)))
        let taken = CommandError.unsupported(series.id, .seriesDateTaken)
        #expect(WriteFailure.Reason(taken) == .unsupported(.seriesDateTaken))
        // The device's own database: the change still fits the task, so Retry may help.
        #expect(WriteFailure.Reason(LocalStoreError.corruptValue("due")) == .storage)
        #expect(WriteFailure.Reason(LocalStoreError.duplicateOpID("op")) == .conflict)
        #expect(WriteFailure.Reason(CommandError.taskNotFound(series.id)) == .conflict)
        let skip = OccurrenceAction(kind: .skip, seriesID: series.id, date: today, at: Fixtures.referenceDate)
        let operation = WriteFailure.Operation.occurrence(skip, .skipped(title: series.title))
        #expect(WriteFailure(reason: .needsConnection(.offline), operation: operation).canRetry)
        #expect(!WriteFailure(reason: .readOnly, operation: operation).canRetry)
        #expect(WriteFailure(reason: .storage, operation: operation).canRetry)
    }

    @Test("The task detail skips the occurrence it shows")
    func detailSkip() async {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let detail = lists.detailModel(series.id)
        let detailRun = Task { await detail.run() }
        defer { detailRun.cancel() }
        #expect(await eventually { detail.task?.due == .allDay(today) })

        await detail.skipOccurrence()
        #expect(await repository.task(series.id)?.due == .allDay(nextWeek))
        #expect(lists.undo.toast?.action == .skipped(title: "Take out the bins"))
        #expect(await eventually { detail.task?.due == .allDay(nextWeek) })
    }
}
