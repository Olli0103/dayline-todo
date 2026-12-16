import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// `"YYYY-MM-DD: id id …"` per day.
private func outline(_ days: [UpcomingDay]) -> [String] {
    days.map { "\($0.day): " + $0.tasks.map(\.id.rawValue).joined(separator: " ") }
}

private func fixtureRepository(_ data: FixtureDataset = Fixtures.sample(.english)) -> FixtureRepository {
    FixtureRepository(
        projects: data.projects, tasks: data.tasks, calendar: Fixtures.referenceCalendar,
        now: { Fixtures.referenceDate })
}

private let work = Fixtures.SampleProject.work.id(.english)

/// Upcoming and open-task counts (WP-26) in both repositories.
@Suite("Repository: Upcoming and counts")
struct UpcomingAndCountsTests {
    let now = Fixtures.referenceDate

    @Test("FixtureRepository: Upcoming and counts on the sample data")
    func fixtureSample() async {
        let repository = fixtureRepository()
        let days = await firstValue(from: repository.upcoming())
        #expect(
            days.map(outline) == [
                "2026-03-12: \(T.prepareSlides.id(.english))",
                "2026-03-13: \(T.bookTable.id(.english)) \(T.cancelMembership.id(.english))",
                "2026-03-14: \(T.teamOffsite.id(.english)) \(T.dentist.id(.english))",
                "2026-03-15: \(T.printPhotos.id(.english))",
                "2026-03-17: \(T.newYorkReview.id(.english)) \(T.sortReceipts.id(.english))",
                "2026-03-18: \(T.morningRun.id(.english)) \(T.libraryBooks.id(.english))",
                "2026-03-21: \(T.quarterPlan.id(.english)) \(T.collectParcel.id(.english))",
                "2026-03-25: \(T.carInsurance.id(.english)) \(T.taxReturn.id(.english))",
            ])
        let counts = await firstValue(from: repository.openTaskCounts())
        #expect(
            counts
                == OpenTaskCounts(
                    // Home: 6 open tasks, the deferred shed included (issue #152).
                    inbox: 3, today: 12, overdue: 4,
                    projects: [Fixtures.SampleProject.home.id(.english): 6, work: 10]))
        #expect(
            await firstValue(from: repository.completedTaskCounts())
                == OpenTaskCounts.completedByProject(Fixtures.sample(.english).tasks))
        let projects = await firstValue(from: repository.projects())
        #expect(projects?.first { $0.id == work }?.color == "#1c7ed6")
    }

    @Test("FixtureRepository: completing, undoing and rescheduling update Upcoming and the counts")
    func fixtureChanges() async throws {
        let repository = fixtureRepository()
        let upcoming = repository.upcoming()
        let counts = repository.openTaskCounts()
        let offsite = T.teamOffsite.id(.english)
        #expect(await firstValue(from: counts)?.count(for: work) == 10)

        try await repository.perform(.complete(id: "c1", taskID: offsite, completedAt: now))
        let afterComplete = await firstValue(from: upcoming) { !$0.contains { $0.tasks.contains { $0.id == offsite } } }
        #expect(afterComplete != nil)
        #expect(await firstValue(from: counts) { $0.count(for: work) == 9 } != nil)

        try await repository.undo("c1")
        let afterUndo = await firstValue(from: upcoming) { $0.contains { $0.tasks.first?.id == offsite } }
        #expect(afterUndo != nil)
        #expect(await firstValue(from: counts) { $0.count(for: work) == 10 } != nil)

        // Moving an Upcoming task to today moves it into the Today count.
        let slides = try #require(await repository.task(T.prepareSlides.id(.english)))
        var rescheduled = slides
        rescheduled.due = .allDay(CalendarDay(now, in: Fixtures.referenceCalendar))
        try await repository.perform(try #require(Command.update(slides, to: rescheduled, id: "c2")))
        let recounted = await firstValue(from: counts) { $0.today == 13 }
        #expect(recounted?.overdue == 4)
        #expect(await firstValue(from: upcoming) { $0.first?.day == CalendarDay(year: 2026, month: 3, day: 13) } != nil)
    }

    @Test("FixtureRepository: the 2,000-task list gives the pure grouping and counts")
    func fixtureLargeList() async {
        let data = Fixtures.largeTaskList()
        let repository = fixtureRepository(data)
        let calendar = Fixtures.referenceCalendar
        #expect(
            await firstValue(from: repository.upcoming())
                == UpcomingGrouping.days(
                    for: data.tasks, now: now, calendar: calendar))
        #expect(
            await firstValue(from: repository.openTaskCounts())
                == OpenTaskCounts.counting(
                    data.tasks, now: now, calendar: calendar
                ).withoutCompleted)
    }

    @Test("LiveRepository gives the same Upcoming and counts as FixtureRepository", arguments: StoreKind.allCases)
    func liveParity(kind: StoreKind) async throws {
        for language in FixtureLanguage.allCases {
            let data = Fixtures.sample(language)
            let h = try await Harness(kind, tasks: data.tasks, projects: data.projects)
            let fixture = fixtureRepository(data)

            let expectedDays = await fixture.upcomingSnapshot()
            let expectedCounts = await fixture.openTaskCountsSnapshot().withoutCompleted
            #expect(await firstValue(from: h.repository.upcoming()) == expectedDays)
            #expect(await firstValue(from: h.repository.openTaskCounts()) == expectedCounts)
            #expect(await firstValue(from: h.repository.projects()) == data.projects.sortedForList())

            // After the same command, both still agree.
            let offsite = T.teamOffsite.id(language)
            let command = Command.complete(id: "c1", taskID: offsite, completedAt: now)
            try await h.repository.perform(command)
            try await fixture.perform(command)
            let liveDays = await firstValue(from: h.repository.upcoming()) { days in
                !days.contains { $0.tasks.contains { $0.id == offsite } }
            }
            let fixtureDays = await fixture.upcomingSnapshot()
            // Sync states differ by design (Live has the op in its outbox); compare the rest.
            #expect(liveDays.map(outline) == outline(fixtureDays))
            let liveCounts = await firstValue(from: h.repository.openTaskCounts()) { $0 != expectedCounts }
            let fixtureCounts = await fixture.openTaskCountsSnapshot()
            #expect(liveCounts == fixtureCounts.withoutCompleted)
            let liveCompleted = await firstValue(from: h.repository.completedTaskCounts()) {
                $0 == fixtureCounts.completedProjects
            }
            #expect(liveCompleted != nil)
            #expect(fixtureCounts.count(for: Fixtures.SampleProject.work.id(language)) == 9)
        }
    }

    @Test("LiveRepository re-evaluates Upcoming and the counts when the day changes", arguments: StoreKind.allCases)
    func liveMidnight(kind: StoreKind) async throws {
        let days = ManualDayChanges()
        let h = try await Harness(kind, dayChanges: days.signal)
        let tomorrow = CalendarDay(now, in: Fixtures.referenceCalendar).adding(days: 1)
        let (id, _) = try await h.create("Tomorrow", due: .allDay(tomorrow))
        let upcoming = h.repository.upcoming()
        let counts = h.repository.openTaskCounts()
        #expect(await firstValue(from: upcoming).map(outline) == ["\(tomorrow): \(id)"])
        #expect(await firstValue(from: counts)?.today == 0)

        // Wait until both streams listen for day changes, then cross midnight.
        while days.subscriberCount < 2 { await Task.yield() }
        h.clock.advance(by: 24 * 60 * 60)
        days.fire()

        #expect(await firstValue(from: upcoming) { $0.isEmpty } != nil)
        #expect(await firstValue(from: counts) { $0.today == 1 }?.overdue == 0)
    }

    @Test("A refresh stores the server's project colour as sent", arguments: StoreKind.allCases)
    func liveColour(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        // Since WP-30 projects arrive as sync ops (docs/sync.md "Schema (v1)": project
        // `name`, `color` strings).
        let wireProjects: [(String, Double, JSONValue?)] = [
            ("a", 1, .string("#e8590c")), ("b", 2, .string("berry_red")), ("c", 3, nil),
            // Not a string: the project is kept, without a colour.
            ("d", 4, .number(7)),
        ]
        for (id, position, color) in wireProjects {
            h.server.write("project", id, "name", .string(id.uppercased()), ts: 1)
            h.server.write("project", id, "position", .number(position), ts: 1)
            if let color { h.server.write("project", id, "color", color, ts: 1) }
        }
        await h.repository.refresh()
        let projects = await firstValue(from: h.repository.projects()) { $0.count == 4 }
        #expect(projects?.map(\.color) == ["#e8590c", "berry_red", nil, nil])
    }
}
