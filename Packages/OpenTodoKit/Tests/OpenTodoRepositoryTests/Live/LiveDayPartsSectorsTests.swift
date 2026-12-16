import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// WP-27c (issue #100): day parts and time sectors on the live repository, on both stores,
/// in parity with ``FixtureRepository``; and the upstream `user_prefs.day_parts` setting
/// that turns on the Today grouping.
@Suite("LiveRepository: day parts and time sectors")
struct LiveDayPartsSectorsTests {
    private typealias T = Fixtures.SampleTask
    private static let today = CalendarDay(year: 2026, month: 3, day: 11)

    /// Today, Upcoming, the Inbox, the counts and the day-part grouping agree.
    private func expectSame(
        _ h: Harness, _ fixture: FixtureRepository, _ label: String,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        let expectedToday = await fixture.todaySnapshot()
        let ids: @Sendable (TodayBuckets) -> [[TaskID]] = { buckets in
            [buckets.overdue, buckets.today, buckets.evening].map { $0.map(\.id) }
        }
        let liveToday = await firstValue(from: h.repository.today()) { ids($0) == ids(expectedToday) }
        #expect(liveToday != nil, "\(label) Today", sourceLocation: sourceLocation)
        let calendar = Fixtures.referenceCalendar
        let grouped: @Sendable (TodayBuckets) -> [[TaskID]] = { buckets in
            let parts = buckets.groupedByDayPart(calendar: calendar)
            return [parts.anyTime, parts.morning, parts.afternoon, parts.evening].map { $0.map(\.id) }
        }
        if let liveToday {
            #expect(grouped(liveToday) == grouped(expectedToday), "\(label) grouping", sourceLocation: sourceLocation)
        }
        let expectedCounts = await fixture.openTaskCountsSnapshot().withoutCompleted
        let liveCounts = await firstValue(from: h.repository.openTaskCounts()) { $0 == expectedCounts }
        #expect(liveCounts != nil, "\(label) counts", sourceLocation: sourceLocation)
        let expectedInbox = await fixture.inboxSnapshot().map(\.id)
        let liveInbox = await firstValue(from: h.repository.inbox()) { $0.map(\.id) == expectedInbox }
        #expect(liveInbox != nil, "\(label) Inbox", sourceLocation: sourceLocation)
        let expectedDays = await fixture.upcomingSnapshot().map { ($0.day, $0.tasks.map(\.id)) }
        let liveDays = await firstValue(from: h.repository.upcoming()) { days in
            days.map(\.day) == expectedDays.map(\.0) && days.map { $0.tasks.map(\.id) } == expectedDays.map(\.1)
        }
        #expect(liveDays != nil, "\(label) Upcoming", sourceLocation: sourceLocation)
    }

    @Test(
        "The sample with day parts and sectors: Live and Fixture agree, before and after other devices change them",
        arguments: StoreKind.allCases)
    func fixtureParity(kind: StoreKind) async throws {
        for language in FixtureLanguage.allCases {
            let data = Fixtures.sample(language)
            let h = try await Harness(kind, projects: data.projects, labels: data.labels)
            for task in data.tasks { h.server.seed(task) }
            await h.repository.refresh()
            #expect(try await h.repository.statusSnapshot().lastError == nil)
            for task in data.tasks {
                let stored = try await h.task(task.id)
                #expect(stored?.dayPart == task.dayPart && stored?.sector == task.sector, "\(task.id)")
            }
            await expectSame(
                h,
                FixtureRepository(
                    projects: data.projects, tasks: data.tasks, calendar: Fixtures.referenceCalendar,
                    now: { Fixtures.referenceDate }),
                "\(language) pulled")

            // Other devices plan tasks: a part on a task in Today, a sector on Inbox
            // tasks (one this client cannot read), a cleared sector, Evening over a part.
            let milk = T.buyMilk.id(language)
            let garage = T.clearGarage.id(language)
            let inbox = await FixtureRepository(
                projects: data.projects, tasks: data.tasks, calendar: Fixtures.referenceCalendar,
                now: { Fixtures.referenceDate }
            ).inboxSnapshot()
            let inboxTask = try #require(inbox.first { $0.id != milk })
            let todayTasks = await FixtureRepository(
                projects: data.projects, tasks: data.tasks, calendar: Fixtures.referenceCalendar,
                now: { Fixtures.referenceDate }
            ).todaySnapshot()
            let inToday = try #require(todayTasks.today.first)
            let inEvening = try #require(todayTasks.evening.first)
            h.server.write(milk, "sector", .string("2026-W11"), ts: 10)
            h.server.write(inboxTask.id, "sector", .string("2027-H1"), ts: 10)
            h.server.write(garage, "sector", .string(""), ts: 10)
            h.server.write(inToday.id, "day_part", .string("afternoon"), ts: 10)
            h.server.write(inEvening.id, "day_part", .string("morning"), ts: 10)
            await h.repository.refresh()

            let edited = data.tasks.map { task -> TaskItem in
                var task = task
                switch task.id {
                case milk: task.sector = TimeSector(wireValue: "2026-W11")
                case inboxTask.id: task.sector = TimeSector(wireValue: "2027-H1")
                case garage: task.sector = nil
                case inToday.id: task.dayPart = .afternoon
                case inEvening.id: task.dayPart = .morning
                default: break
                }
                return task
            }
            let fixture = FixtureRepository(
                projects: data.projects, tasks: edited, calendar: Fixtures.referenceCalendar,
                now: { Fixtures.referenceDate })
            await expectSame(h, fixture, "\(language) edited")

            let expectedInbox = await fixture.inboxSnapshot().map(\.id)
            #expect(!expectedInbox.contains(milk) && !expectedInbox.contains(inboxTask.id))
            #expect(expectedInbox.contains(garage), "A cleared sector puts the task back in the Inbox")
            let parts = await fixture.todaySnapshot().groupedByDayPart(calendar: Fixtures.referenceCalendar)
            #expect(parts.afternoon.map(\.id).contains(inToday.id))
            #expect(parts.evening.map(\.id).contains(inEvening.id), "Evening wins over the part")
            #expect(h.server.sentOps.isEmpty, "Reading never writes")
        }
    }

    @Test("Today: a carried-over sector is never overdue; a passed deadline still is", arguments: StoreKind.allCases)
    func carriedOver(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let tasks = [
            TaskItem(
                id: "carried", title: "Carried", sector: TimeSector(wireValue: "2025-Q4"),
                createdAt: Fixtures.referenceDate),
            TaskItem(
                id: "deadline", title: "Deadline", deadline: Self.today.adding(days: -1),
                sector: TimeSector(wireValue: "2025-Q4"), createdAt: Fixtures.referenceDate, position: 1),
        ]
        for task in tasks { h.server.seed(task) }
        await h.repository.refresh()
        let fixture = FixtureRepository(
            projects: [], tasks: tasks, calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        await expectSame(h, fixture, "carried over")
        let today = await fixture.todaySnapshot()
        #expect(today.overdue.map(\.id) == ["deadline"])
        #expect(today.all.map(\.id) == ["deadline"])
        #expect(await fixture.inboxSnapshot().isEmpty)
        #expect(try #require(tasks[0].sector).isCarriedOver(today: Self.today))
    }

    @Test("Live: the Today grouping is on only while user_prefs.day_parts is \"on\"", arguments: StoreKind.allCases)
    func liveSetting(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let stream = h.repository.groupsTodayByDayPart()
        #expect(await firstValue(from: stream) == false, "No value synced: off")

        h.server.write("user_prefs", "me", "day_parts", .string("on"), ts: 5)
        await h.repository.refresh()
        #expect(await firstValue(from: stream) { $0 } != nil)

        h.server.write("user_prefs", "me", "day_parts", .string("off"), ts: 6)
        await h.repository.refresh()
        #expect(await firstValue(from: stream) { !$0 } != nil)

        // Anything but "on" is off: another spelling, another type, empty.
        for (ts, value) in [(7, JSONValue.string("On")), (9, .bool(true)), (11, .string("")), (13, .null)] {
            h.server.write("user_prefs", "me", "day_parts", .string("on"), ts: Int64(ts))
            await h.repository.refresh()
            #expect(await firstValue(from: stream) { $0 } != nil)
            h.server.write("user_prefs", "me", "day_parts", value, ts: Int64(ts + 1))
            await h.repository.refresh()
            #expect(await firstValue(from: stream) { !$0 } != nil, "\(value)")
        }
        #expect(h.server.sentOps.isEmpty, "Reading the setting never writes it")
    }

    @Test("Fixture: the Today grouping is off until set and follows changes")
    func fixtureSetting() async {
        let data = Fixtures.sample(.german)
        let repository = FixtureRepository(
            projects: data.projects, tasks: data.tasks, calendar: Fixtures.referenceCalendar,
            now: { Fixtures.referenceDate })
        let stream = repository.groupsTodayByDayPart()
        #expect(await firstValue(from: stream) == false)
        await repository.setGroupsTodayByDayPart(true)
        #expect(await firstValue(from: stream) { $0 } != nil)
        await repository.setGroupsTodayByDayPart(false)
        #expect(await firstValue(from: stream) { !$0 } != nil)
    }
}
