import Foundation
import Testing
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

private let now = Fixtures.referenceDate
private let calendar = Fixtures.referenceCalendar
private let today = CalendarDay(now, in: calendar)
private let tomorrow = today.adding(days: 1)
private let thursday = today.adding(days: 2)

/// "t1" and "t2" are due today; "w1", "w2" and "w3" tomorrow (in that due order, by
/// position); "g" on the day after at 07:00 and "h" all-day that day; "late" is overdue.
private func dataset() -> [TaskItem] {
    func task(_ id: TaskID, due: Due, at position: Double) -> TaskItem {
        TaskItem(id: id, title: id.rawValue, due: due, createdAt: now, position: position)
    }
    return [
        task("late", due: .allDay(today.adding(days: -2)), at: 100),
        task("t1", due: .allDay(today), at: 200), task("t2", due: .allDay(today), at: 300),
        task("w1", due: .allDay(tomorrow), at: 1_000), task("w2", due: .allDay(tomorrow), at: 2_000),
        task("w3", due: .allDay(tomorrow), at: 3_000),
        task("h", due: .allDay(thursday), at: 4_000),
        task("g", due: .floating(thursday, hour: 7), at: 5_000),
    ]
}

/// Upcoming's order by hand (issue #390): Upcoming shares Today's day order
/// (`today_manual_order`) under its own sort (`upcoming_sort_by`, `upcoming_sort_dir`). A
/// task moves within its day; a drop at a line in another day writes the date and the
/// place as one undo step (upstream docs/arrange-built-in-views.md v1.15.0, "Arrange your
/// day by hand").
@Suite("Upcoming's order by hand")
@MainActor
struct UpcomingOrderingTests {
    private let repository = FixtureRepository(tasks: dataset(), calendar: calendar, now: { now })

    private func lists(_ order: DayOrderSettings = .none) async -> (TaskLists, Task<Void, Never>) {
        await repository.setDayOrder(order)
        let lists = TaskLists(repository: repository, toastDuration: .seconds(60), now: { now }, calendar: calendar)
        let run = Task { await lists.run() }
        #expect(
            await eventually {
                lists.upcoming.hasLoaded && lists.today.hasLoaded && lists.upcoming.dayOrder == order.page(.upcoming)
                    && lists.today.dayOrder == order
            })
        return (lists, run)
    }

    private func ids(_ day: CalendarDay, in lists: TaskLists) -> [TaskID] {
        lists.upcoming.days.first { $0.day == day }?.tasks.map(\.id) ?? []
    }

    private func task(_ id: TaskID, in lists: TaskLists) throws -> TaskItem {
        try #require(lists.upcoming.tasks.first { $0.id == id })
    }

    private func rows(_ day: CalendarDay, in lists: TaskLists) -> [TaskItem] {
        lists.upcoming.days.first { $0.day == day }?.tasks ?? []
    }

    @Test("Upcoming follows its own sort, not Today's, and applies the shared list within each day")
    func order() async throws {
        let (lists, run) = await lists(DayOrderSettings(sortBy: "position", order: ["w3", "t2", "g"]))
        defer { run.cancel() }
        #expect(ids(tomorrow, in: lists) == ["w1", "w2", "w3"], "Upcoming is in its due order")
        #expect(lists.today.buckets.today.map(\.id) == ["t2", "t1"], "Today is in the day order")

        let updated = DayOrderSettings(order: ["w3", "t2", "g"], upcomingSortBy: "position", upcomingSortDirection: "asc")
        await repository.setDayOrder(updated)
        // Each list observes the settings independently.
        try #require(await eventually { lists.today.dayOrder == updated && lists.upcoming.dayOrder == updated.page(.upcoming) })
        #expect(await eventually { ids(tomorrow, in: lists) == ["w3", "w1", "w2"] }, "Placed first, the others in the due order")
        #expect(ids(thursday, in: lists) == ["g", "h"])
        #expect(lists.today.buckets.today.map(\.id) == ["t1", "t2"], "Today keeps its own sort")
        #expect(lists.today.buckets.overdue.map(\.id) == ["late"])

        await repository.setDayOrder(DayOrderSettings(order: ["w3"], upcomingSortBy: "position", upcomingSortDirection: "desc"))
        #expect(await eventually { ids(tomorrow, in: lists) == ["w2", "w1", "w3"] }, "The day order reversed")
        await repository.setDayOrder(DayOrderSettings(order: ["w3"], upcomingSortBy: "title", upcomingSortDirection: "desc"))
        #expect(await eventually { ids(tomorrow, in: lists) == ["w3", "w2", "w1"] })
    }

    @Test("A task created later is listed after the placed ones, in the due order")
    func newTask() async throws {
        let (lists, run) = await lists(
            DayOrderSettings(order: ["w3", "w1"], upcomingSortBy: "position", upcomingSortDirection: "asc"))
        defer { run.cancel() }
        #expect(ids(tomorrow, in: lists) == ["w3", "w1", "w2"])
        let new = TaskItem(id: "w0", title: "w0", due: .allDay(tomorrow), createdAt: now, position: 500)
        _ = try await repository.perform(.create(id: .generate(), task: new))
        #expect(await eventually { ids(tomorrow, in: lists) == ["w3", "w1", "w0", "w2"] })
        #expect(await repository.dayOrderSnapshot().order == ["w3", "w1"], "Nothing is written for it")
    }

    @Test("Move Up in Upcoming stays within the day, switches only Upcoming to the day order, and undo restores it")
    func moveUp() async throws {
        let (lists, run) = await lists(DayOrderSettings(sortBy: "title", order: ["t2"]))
        defer { run.cancel() }
        let w1 = try task("w1", in: lists)
        #expect(!lists.canReorderInDay(w1, .up, page: .upcoming), "First of its day")
        #expect(lists.canReorderInDay(w1, .down, page: .upcoming))
        #expect(!lists.canReorderInDay(try task("w3", in: lists), .down, page: .upcoming), "A step stops at the day's edge")
        #expect(!lists.canReorderInDay(w1, .down), "Not a row of Today")
        #expect(lists.upcoming.dayOrderGroup(of: try task("h", in: lists))?.map(\.id) == ["h", "g"])

        #expect(await lists.reorderInDay(try task("w3", in: lists), .up, page: .upcoming))
        // Seeded with the rows as shown through the moved task; Today's placement stays.
        #expect(
            await repository.dayOrderSnapshot()
                == DayOrderSettings(
                    sortBy: "title", order: ["w1", "w3", "w2", "t2"], upcomingSortBy: "position",
                    upcomingSortDirection: "asc"))
        #expect(await eventually { ids(tomorrow, in: lists) == ["w1", "w3", "w2"] })
        #expect(ids(thursday, in: lists) == ["h", "g"])
        #expect(await repository.task("w3")?.position == 3_000, "No task is written")
        #expect(lists.undo.toast?.action == .reordered)

        await lists.undo.undo()
        #expect(await repository.dayOrderSnapshot() == DayOrderSettings(sortBy: "title", order: ["t2"]))
        #expect(await eventually { ids(tomorrow, in: lists) == ["w1", "w2", "w3"] })
    }

    @Test("A place made in Upcoming is the place in Today on that day's list, and the other way round")
    func shared() async throws {
        let (lists, run) = await lists(
            DayOrderSettings(sortBy: "position", upcomingSortBy: "position", upcomingSortDirection: "asc"))
        defer { run.cancel() }
        #expect(await lists.reorderInDay(try task("w3", in: lists), .up, page: .upcoming))
        #expect(await repository.dayOrderSnapshot().order == ["w1", "w3"])
        // A move in Today keeps Upcoming's placements: their tasks are open.
        let t2 = try #require(lists.today.tasks.first { $0.id == "t2" })
        #expect(await lists.reorderInDay(t2, .up))
        #expect(await repository.dayOrderSnapshot().order == ["w1", "w3", "t2"])
        #expect(await eventually { lists.today.buckets.today.map(\.id) == ["t2", "t1"] })
        #expect(await eventually { ids(tomorrow, in: lists) == ["w1", "w3", "w2"] })
    }

    @Test("A drop among its day's rows lands where it was dropped")
    func dropInDay() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        #expect(await lists.dropInUpcoming(try task("w3", in: lists), at: 0, in: rows(tomorrow, in: lists), day: tomorrow))
        #expect(await eventually { ids(tomorrow, in: lists) == ["w3", "w1", "w2"] })
        #expect(lists.undo.toast?.action == .reordered)
        #expect(await repository.task("w3")?.due == .allDay(tomorrow))
        lists.undo.dismissToast()
        #expect(await lists.dropInUpcoming(try task("w3", in: lists), at: 1, in: rows(tomorrow, in: lists), day: tomorrow))
        #expect(lists.undo.toast == nil, "Already there")
    }

    @Test("A drop at a line in another day writes the date and the place; one undo restores the date, the place and the sort")
    func acrossDays() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        #expect(ids(thursday, in: lists) == ["h", "g"])
        // Between "h" and "g" on Thursday.
        #expect(await lists.dropInUpcoming(try task("w2", in: lists), at: 1, in: rows(thursday, in: lists), day: thursday))
        #expect(await repository.task("w2")?.due == .allDay(thursday))
        #expect(await eventually { ids(thursday, in: lists) == ["h", "w2", "g"] && ids(tomorrow, in: lists) == ["w1", "w3"] })
        let stored = await repository.dayOrderSnapshot()
        #expect(stored.page(.upcoming).isManual && !stored.isManual, "Upcoming switched; Today did not")
        // The first move seeds the rows as shown through the moved task and the row at the line.
        #expect(stored.order == ["w1", "w3", "h", "w2", "g"])
        #expect(lists.undo.toast?.action == .scheduled(.date(thursday)))

        await lists.undo.undo()
        #expect(await repository.task("w2")?.due == .allDay(tomorrow))
        #expect(await repository.dayOrderSnapshot() == .none)
        #expect(await eventually { ids(tomorrow, in: lists) == ["w1", "w2", "w3"] && ids(thursday, in: lists) == ["h", "g"] })
    }

    @Test("A timed task dropped into another day keeps its time; a drop after the last row goes last")
    func keepsTime() async throws {
        let (lists, run) = await lists(DayOrderSettings(upcomingSortBy: "position", upcomingSortDirection: "asc"))
        defer { run.cancel() }
        let g = try task("g", in: lists)
        #expect(await lists.dropInUpcoming(g, at: 3, in: rows(tomorrow, in: lists), day: tomorrow))
        let moved = try #require(await repository.task("g"))
        #expect(moved.due == .floating(tomorrow, hour: 7))
        #expect(await eventually { ids(tomorrow, in: lists) == ["w1", "w2", "w3", "g"] }, "Not first by its time: placed at the line")
        #expect(await repository.dayOrderSnapshot().order == ["w1", "w2", "w3", "g"])

        await lists.undo.undo()
        #expect(await eventually { ids(thursday, in: lists) == ["h", "g"] })
        #expect(await repository.dayOrderSnapshot().order == [])
    }

    @Test("A completed task takes no drop, and the day's own rows never change its date")
    func refused() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        var done = try task("w1", in: lists)
        done.completedAt = now
        #expect(await lists.dropInUpcoming(done, at: 0, in: rows(thursday, in: lists), day: thursday) == false)
        #expect(await repository.dayOrderSnapshot() == .none)
        #expect(await repository.task("w1")?.due == .allDay(tomorrow))
    }
}
