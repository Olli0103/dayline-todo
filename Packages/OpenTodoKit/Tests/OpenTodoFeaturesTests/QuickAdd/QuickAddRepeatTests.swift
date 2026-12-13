import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

/// Quick Add's Repeat chip (issue #312): a preset or a custom rule, the first date for an
/// undated draft, the rule saved in the form older devices read, and no rule without a date.
@Suite("Quick Add: Repeat")
@MainActor
struct QuickAddRepeatTests {
    let repository = makeRepository()

    /// Wednesday 11 March 2026 (Berlin).
    private var today: CalendarDay { CalendarDay(Fixtures.referenceDate, in: Fixtures.referenceCalendar) }

    private func makeModel() -> (QuickAddModel, Task<Void, Never>) {
        let (lists, run) = makeLists(repository)
        let model = QuickAddModel(
            repository: repository, projects: lists.projects, store: InMemoryQuickAddDraftStore(),
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        return (model, run)
    }

    @Test("A preset on an undated draft gives it the rule's first date and saves both")
    func preset() async throws {
        let (model, run) = makeModel()
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "Water the plants"
        let choices = model.repeatChoices
        #expect(choices.choices.map(\.rule.canonical)[2] == "every wednesday", "the weekly preset is today's weekday")
        model.setRepeat(RepeatRule.parse("every friday"))
        #expect(model.recurrence == "every friday")
        #expect(model.due == .allDay(today.adding(days: 2)))
        #expect(model.isEdited)

        #expect(await model.save())
        let created = try #require(model.lastSaved?.task)
        #expect(created.serverFacts.recurrence == "every friday")
        #expect(await repository.task(created.id)?.serverFacts.recurrence == "every friday")
    }

    @Test("A dated draft keeps its date; the rule is saved in the form a 1.0 client reads")
    func olderDevices() async throws {
        let (model, run) = makeModel()
        defer { run.cancel() }
        model.present(in: .today)
        model.title = "Sprint review"
        model.setRepeat(RepeatRule.parse("every 2 weeks on wednesday"))
        #expect(model.due == .allDay(today))
        #expect(model.recurrence == "every 2 weeks on wednesday")
        #expect(await model.save())
        #expect(model.lastSaved?.task.serverFacts.recurrence == "every 2 weeks")
    }

    @Test("No Date, Someday or × on the date chip stop the repetition; × on the Repeat chip keeps the date")
    func stops() {
        let (model, run) = makeModel()
        defer { run.cancel() }
        model.present(in: .today)
        model.title = "Stretch"
        model.setRepeat(RepeatRule.parse("every day"))
        model.applyWhen(.noDate)
        #expect(model.recurrence == nil)

        model.setRepeat(RepeatRule.parse("every day"))
        model.applyWhen(.someday)
        #expect(model.recurrence == nil)
        #expect(model.isSomeday)

        model.setRepeat(RepeatRule.parse("every day"))
        #expect(model.isSomeday == false, "a rule needs a date, so Someday ends")
        model.clear(.due)
        #expect(model.recurrence == nil)

        model.setRepeat(RepeatRule.parse("every day"))
        let due = model.due
        model.clear(.recurrence)
        #expect(model.recurrence == nil)
        #expect(model.due == due)
        model.setRepeat(nil)
        #expect(model.recurrence == nil)
    }

    @Test("A rule without a due date is never saved")
    func noRuleWithoutDate() {
        var draft = QuickAddDraft.new(for: .inbox, today: today)
        draft.title = "Read"
        draft.recurrence = "every day"
        #expect(draft.taskDraft.recurrence == nil)
        draft.due = .allDay(today)
        #expect(draft.taskDraft.recurrence == "every day")
        #expect(draft.hasChangedOptions)
    }
}
