import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// Issue #188: ``Repository/planned()`` on the live repository, on both stores, in parity
/// with ``FixtureRepository``: the open tasks with a time sector and no due date, however
/// other devices or this one plan them.
@Suite("LiveRepository: planned tasks")
struct LivePlannedTests {
    private typealias T = Fixtures.SampleTask
    private static let today = CalendarDay(year: 2026, month: 3, day: 11)

    private func fixture(_ data: FixtureDataset, tasks: [TaskItem]? = nil) -> FixtureRepository {
        FixtureRepository(
            projects: data.projects, tasks: tasks ?? data.tasks, calendar: Fixtures.referenceCalendar,
            now: { Fixtures.referenceDate })
    }

    /// Waits until the live stream lists `expected`, in that order.
    private func expectPlanned(
        _ h: Harness, _ expected: [TaskID], _ label: String, sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        let live = await firstValue(from: h.repository.planned()) { $0.map(\.id) == expected }
        #expect(live != nil, "\(label): \(expected)", sourceLocation: sourceLocation)
    }

    @Test("The sample: Live and Fixture list the same planned tasks, before and after other devices plan",
          arguments: StoreKind.allCases)
    func fixtureParity(kind: StoreKind) async throws {
        for language in FixtureLanguage.allCases {
            let data = Fixtures.sample(language)
            let h = try await Harness(kind, projects: data.projects, labels: data.labels)
            for task in data.tasks { h.server.seed(task) }
            await h.repository.refresh()
            let expected = await fixture(data).plannedSnapshot().map(\.id)
            #expect(expected == [T.clearGarage, .chooseWallpaper, .taxReturn].map { $0.id(language) })
            await expectPlanned(h, expected, "\(language) pulled")

            // Other devices: a sector on an Inbox task, one this client cannot read on a
            // project task, a cleared sector, and a date on a planned task (the date wins).
            let milk = T.buyMilk.id(language)
            let inProject = try #require(data.tasks.first { $0.projectID != nil && $0.due == nil && !$0.isCompleted })
            let garage = T.clearGarage.id(language)
            let wallpaper = T.chooseWallpaper.id(language)
            h.server.write(milk, "sector", .string("2026-W12"), ts: 10)
            h.server.write(inProject.id, "sector", .string("2027-H1"), ts: 10)
            h.server.write(garage, "sector", .string(""), ts: 10)
            h.server.write(wallpaper, "due", .object(["date": .string("2026-03-20")]), ts: 10)
            await h.repository.refresh()

            let edited = data.tasks.map { task -> TaskItem in
                var task = task
                switch task.id {
                case milk: task.sector = TimeSector(wireValue: "2026-W12")
                case inProject.id: task.sector = TimeSector(wireValue: "2027-H1")
                case garage: task.sector = nil
                case wallpaper: task.due = .allDay(CalendarDay(year: 2026, month: 3, day: 20))
                default: break
                }
                return task
            }
            let expectedEdited = await fixture(data, tasks: edited).plannedSnapshot().map(\.id)
            #expect(Set(expectedEdited) == Set([milk, inProject.id, T.taxReturn.id(language)]))
            await expectPlanned(h, expectedEdited, "\(language) edited")
            #expect(h.server.sentOps.isEmpty, "Reading never writes")
        }
    }

    @Test("Dating a planned task takes it out, undo brings it back with its sector", arguments: StoreKind.allCases)
    func datingAndUndo(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let planned = TaskItem(
            id: "t", title: "Plan the garden", sector: TimeSector(wireValue: "2026-W11"),
            createdAt: Fixtures.referenceDate, position: 0)
        let other = TaskItem(
            id: "o", title: "Repaint the fence", sector: TimeSector(wireValue: "2026-04"),
            createdAt: Fixtures.referenceDate, position: 1)
        h.server.seed(planned)
        h.server.seed(other)
        await h.repository.refresh()
        await expectPlanned(h, ["t", "o"], "pulled")

        // Do today: the due date; the repository clears the sector in the same batch.
        let stored = try #require(try await h.task("t"))
        var edited = stored
        edited.due = .allDay(Self.today)
        let dated = try #require(Command.update(stored, to: edited))
        try await h.repository.perform(dated)
        await expectPlanned(h, ["o"], "dated")
        #expect(try await h.task("t")?.sector == nil)
        let today = await firstValue(from: h.repository.today()) { $0.today.contains { $0.id == "t" } }
        #expect(today != nil, "In Today now")

        try await h.repository.undo(dated.id)
        await expectPlanned(h, ["t", "o"], "undone")
        #expect(try await h.task("t")?.sector?.wireValue == "2026-W11")

        let fixture = FixtureRepository(
            projects: [], tasks: [planned, other], calendar: Fixtures.referenceCalendar,
            now: { Fixtures.referenceDate })
        try await fixture.perform(dated)
        #expect(await fixture.plannedSnapshot().map(\.id) == ["o"])
        try await fixture.undo(dated.id)
        #expect(await fixture.plannedSnapshot().map(\.id) == ["t", "o"])
    }
}
