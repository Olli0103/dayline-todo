import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

/// Quick Add's date chip offers every When choice, This Evening and Someday included
/// (issue #121): the draft carries `evening` and `start`, and the created task has them.
@Suite("Quick Add: When")
@MainActor
struct QuickAddWhenTests {
    let repository = makeRepository()

    /// Wednesday 11 March 2026 (Berlin).
    private var today: CalendarDay { CalendarDay(Fixtures.referenceDate, in: Fixtures.referenceCalendar) }

    private func makeModel() -> (QuickAddModel, TaskLists, Task<Void, Never>) {
        let (lists, run) = makeLists(repository)
        let model = QuickAddModel(
            repository: repository, projects: lists.projects, store: InMemoryQuickAddDraftStore(),
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        return (model, lists, run)
    }

    @Test("This Evening: due today and listed under This Evening in Today")
    func thisEvening() async throws {
        let (model, lists, run) = makeModel()
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "Call mum"
        model.applyWhen(.thisEvening)
        #expect(model.due == .allDay(today))
        #expect(model.evening)
        #expect(model.isEdited)

        #expect(await model.save())
        let created = try #require(model.lastSaved?.task)
        #expect(created.evening)
        #expect(created.due == .allDay(today))
        #expect(await repository.task(created.id)?.evening == true)
        #expect(await eventually { lists.today.buckets.evening.contains { $0.id == created.id } })
    }

    @Test("Someday: no due date, parked, and not in the Inbox")
    func someday() async throws {
        let (model, lists, run) = makeModel()
        defer { run.cancel() }
        model.present(in: .today)
        model.title = "Learn the cello"
        model.applyWhen(.someday)
        #expect(model.due == nil)
        #expect(model.isSomeday)
        #expect(!model.evening)
        #expect(model.isEdited, "Someday is a change from the context")

        #expect(await model.save())
        let created = try #require(model.lastSaved?.task)
        #expect(await repository.task(created.id)?.start == .someday)
        #expect(await repository.task(created.id)?.due == nil)
        #expect(await staysTrue { !lists.inbox.tasks.contains { $0.id == created.id } })
        #expect(!lists.today.tasks.contains { $0.id == created.id })
    }

    @Test("The latest choice is the plan: a day ends This Evening and Someday")
    func latestChoiceWins() {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        model.present(in: .inbox)

        model.applyWhen(.thisEvening)
        model.applyWhen(.tomorrow)
        #expect(model.due == .allDay(today.adding(days: 1)))
        #expect(!model.evening, "A new task has no day part to keep")

        model.applyWhen(.someday)
        #expect(model.isSomeday && model.due == nil)
        model.applyWhen(.date(CalendarDay(year: 2026, month: 3, day: 20)))
        #expect(!model.isSomeday)
        #expect(model.due == .allDay(CalendarDay(year: 2026, month: 3, day: 20)))

        model.applyWhen(.noDate)
        #expect(model.due == nil && !model.isSomeday && !model.evening)
        #expect(!model.isEdited, "Back to how the Inbox started")
    }

    @Test("Removing the date (×) clears This Evening and Someday too")
    func clearRemovesThePlan() {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        model.present(in: .inbox)
        model.applyWhen(.thisEvening)
        model.clear(.due)
        #expect(model.due == nil && !model.evening)

        model.applyWhen(.someday)
        model.clear(.due)
        #expect(!model.isSomeday)
        #expect(!model.isEdited)
    }

    @Test("Setting a due date directly ends Someday; removing it ends This Evening")
    func dueSetter() {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        model.present(in: .inbox)
        model.applyWhen(.someday)
        model.due = .allDay(today)
        #expect(!model.isSomeday)

        model.applyWhen(.thisEvening)
        model.due = nil
        #expect(!model.evening)
    }

    @Test("Next Week and Weekend follow the week start and weekend day passed in")
    func nextWeekAndWeekend() {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        model.present(in: .inbox)
        model.applyWhen(.nextWeek, weekStart: .sunday)
        #expect(model.due == .allDay(CalendarDay(year: 2026, month: 3, day: 15)))
        model.applyWhen(.nextWeek, weekStart: .monday)
        #expect(model.due == .allDay(CalendarDay(year: 2026, month: 3, day: 16)))
        model.applyWhen(.weekend, weekend: .sunday)
        #expect(model.due == .allDay(CalendarDay(year: 2026, month: 3, day: 15)))
    }

    @Test("A time set in the picker is kept on the due date")
    func time() {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        model.present(in: .inbox)
        model.applyWhen(.tomorrow, time: .at(WallTime(hour: 9)))
        #expect(model.due == Due(date: today.adding(days: 1), time: WallTime(hour: 9)))
    }

    @Test("Drafts stored before evening and start existed still load")
    func oldStoredDrafts() throws {
        let draft = QuickAddDraft(context: .inbox, title: "Buy milk")
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(draft)) as? [String: Any])
        json["evening"] = nil
        json["start"] = nil
        let old = try JSONSerialization.data(withJSONObject: json)
        let decoded = try JSONDecoder().decode(QuickAddDraft.self, from: old)
        #expect(decoded == draft)

        let taskDraft = try JSONDecoder().decode(
            TaskDraft.self, from: Data(#"{"title":"Buy milk","priority":4}"#.utf8))
        #expect(taskDraft == TaskDraft(title: "Buy milk"))
    }

    @Test("evening and start round-trip in stored drafts")
    func roundTrip() throws {
        let draft = TaskDraft(title: "Read", evening: true, start: .someday)
        #expect(try JSONDecoder().decode(TaskDraft.self, from: JSONEncoder().encode(draft)) == draft)
        let task = TaskItem(draft: draft, createdAt: Fixtures.referenceDate)
        #expect(task.evening && task.start == .someday)
    }
}
