import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

@Suite("Local task sounds and celebrations")
@MainActor
struct TaskFeedbackTests {
    private func sample(_ id: String, due: Bool = true) -> TaskItem {
        var task = TaskItem(id: TaskID(id), title: id, createdAt: Fixtures.referenceDate)
        if due { task.due = .allDay(CalendarDay(Fixtures.referenceDate, in: Fixtures.referenceCalendar)) }
        return task
    }

    private func window(_ tasks: [TaskItem]) -> (TaskLists, Task<Void, Never>) {
        makeLists(
            FixtureRepository(
                projects: Fixtures.sample(.english).projects, tasks: tasks,
                calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate }))
    }

    @Test("The final action replaces Iris, even when Undo groups both taps")
    func day() async throws {
        let a = sample("a")
        let b = sample("b")
        let (lists, run) = window([a, b])
        defer { run.cancel() }
        var events: [TaskFeedback.Cue] = []
        lists.undo.feedback.play = { events.append($0) }
        try #require(await eventually { lists.today.tasks.count == 2 })
        await lists.today.toggleCompletion(of: a)
        try #require(await eventually { lists.today.tasks.count == 1 })
        #expect(events == [.completed])
        await lists.today.toggleCompletion(of: b)
        #expect(await eventually { events == [.completed, .dayFinished] })
        await lists.undo.undo()
        #expect(events == [.completed, .dayFinished, .reopened])
    }

    @Test("Batch completion gives one finale, and a failed write gives none")
    func batch() async throws {
        let tasks = [sample("a"), sample("b")]
        let (lists, run) = window(tasks)
        defer { run.cancel() }
        var events: [TaskFeedback.Cue] = []
        lists.undo.feedback.play = { events.append($0) }
        try #require(await eventually { lists.today.tasks.count == 2 })
        await lists.undo.perform(
            .complete(sample("missing"), at: Fixtures.referenceDate), action: .completed(title: "x"))
        #expect(events.isEmpty)
        let commands = tasks.map { Command.complete($0, at: Fixtures.referenceDate) }
        await lists.undo.perform(commands, action: .completedTasks(count: 2))
        #expect(await eventually { events == [.dayFinished] })
    }

    @Test("An external completion and a launch into an empty list are silent")
    func external() async throws {
        let task = sample("external")
        let (lists, run) = window([task])
        defer { run.cancel() }
        var events: [TaskFeedback.Cue] = []
        lists.undo.feedback.play = { events.append($0) }
        try #require(await eventually { lists.today.tasks.count == 1 })
        _ = try await lists.repository.perform(.complete(task, at: Fixtures.referenceDate))
        try #require(await eventually { lists.today.phase == .empty })
        #expect(events.isEmpty)
    }

    @Test("Tomorrow clears Today without celebrating and an empty Inbox gets its own visual cue")
    func schedule() async throws {
        let task = sample("scheduled")
        let other = sample("inbox", due: false)
        let (lists, run) = window([task, other])
        defer { run.cancel() }
        var events: [TaskFeedback.Cue] = []
        lists.undo.feedback.play = { events.append($0) }
        try #require(await eventually { lists.today.tasks.count == 1 && lists.inbox.tasks.count == 1 })
        await lists.applyWhen(.tomorrow, to: [task], calendar: Fixtures.referenceCalendar)
        try #require(await eventually { lists.today.tasks.isEmpty })
        #expect(events == [.tomorrow])
        await lists.inbox.toggleCompletion(of: other)
        #expect(await eventually { events.contains(.inboxZero) && events.contains(.completed) })
        #expect(events.count == 3)
    }

    @Test("The Mac schedule command also uses the calendar cue, once for a real change")
    func macSchedule() async throws {
        let task = sample("menu")
        let (lists, run) = window([task])
        defer { run.cancel() }
        var events: [TaskFeedback.Cue] = []
        lists.undo.feedback.play = { events.append($0) }
        try #require(await eventually { lists.today.tasks.count == 1 })
        await lists.schedule(task, .tomorrow, calendar: Fixtures.referenceCalendar)
        #expect(events == [.tomorrow])
    }

    @Test("The open project's last task gets a single star celebration")
    func project() async throws {
        var task = sample("project", due: false)
        let id = try #require(Fixtures.sample(.english).projects.first?.id)
        task.projectID = id
        let (lists, run) = window([task])
        let project = lists.projectModel(id)
        let observation = Task { await project.run() }
        defer {
            run.cancel()
            observation.cancel()
        }
        lists.undo.feedback.project = project
        var events: [TaskFeedback.Cue] = []
        lists.undo.feedback.play = { events.append($0) }
        try #require(await eventually { project.tasks.count == 1 })
        await project.toggleCompletion(of: task)
        #expect(await eventually { events == [.projectFinished(id)] })
    }
}
