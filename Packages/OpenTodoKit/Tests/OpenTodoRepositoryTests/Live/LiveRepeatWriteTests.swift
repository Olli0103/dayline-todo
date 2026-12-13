import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// Issue #312: the repeat rule is written as upstream's web app writes it
/// (web/src/lib/ops.ts v1.15.0, `planTask` and `planRecurrence`): a new task carries
/// `recurrence` in its creating batch; setting a rule on a task writes `recurrence`, and
/// `due` when the task had none; stopping writes `recurrence: null` and nothing else.
@Suite("LiveRepository: writing repeat rules")
struct LiveRepeatWriteTests {
    private static let today = CalendarDay(year: 2026, month: 3, day: 11)

    @Test("A new task with a rule sends the rule with its fields", arguments: StoreKind.allCases)
    func create(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let draft = TaskDraft(title: "Water the plants", due: .allDay(Self.today), recurrence: "every wednesday")
        let task = TaskItem(draft: draft, id: TaskID("plants"), createdAt: Fixtures.referenceDate)
        try await h.repository.perform(.create(id: .generate(), task: task))

        let ops = try await h.outbox()
        #expect(ops.first { $0.field == "recurrence" }.flatMap { jsonValue($0.value) } == .string("every wednesday"))
        await h.repository.flush()
        #expect(h.server.task("plants")?["recurrence"] == .string("every wednesday"))
        #expect(try await h.task("plants")?.serverFacts.recurrence == "every wednesday")
    }

    @Test("A task without a rule sends no recurrence field", arguments: StoreKind.allCases)
    func plainCreate(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let task = TaskItem(draft: TaskDraft(title: "Buy milk"), id: TaskID("milk"), createdAt: Fixtures.referenceDate)
        try await h.repository.perform(.create(id: .generate(), task: task))
        #expect(try await h.outbox().allSatisfy { $0.field != "recurrence" })
    }

    @Test("Setting a rule on an undated task writes the rule and its first date; stopping writes null", arguments: StoreKind.allCases)
    func setAndStop(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        h.server.seed(TaskItem(id: TaskID("review"), title: "Review", createdAt: Fixtures.referenceDate))
        await h.repository.refresh()
        let task = try #require(try await h.task("review"))

        let rule = try #require(RepeatRule.parse("every 2 weeks on friday"))
        let set = try #require(Command.setRepeat(task, to: rule, today: Self.today))
        try await h.repository.perform(set)
        let ops = try await h.outbox()
        #expect(Set(ops.map(\.field)) == ["recurrence", "due"])
        await h.repository.flush()
        // The first Friday from today on; on a task due that Friday the 1.0 form is stored.
        #expect(h.server.task("review")?["recurrence"] == .string("every 2 weeks"))
        #expect(try await h.task("review")?.due == .allDay(CalendarDay(year: 2026, month: 3, day: 13)))

        let series = try #require(try await h.task("review"))
        let stop = try #require(Command.setRepeat(series, to: nil, today: Self.today))
        try await h.repository.perform(stop)
        let stopOps = try await h.outbox()
        #expect(stopOps.map(\.field) == ["recurrence"])
        #expect(stopOps.first.flatMap { jsonValue($0.value) } == .null)
        await h.repository.flush()
        #expect(h.server.task("review")?["recurrence"] == .null)
        #expect(try await h.task("review")?.due == .allDay(CalendarDay(year: 2026, month: 3, day: 13)))
    }
}
