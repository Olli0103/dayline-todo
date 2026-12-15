import Foundation
import Observation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

private let now = Fixtures.referenceDate
private let today = CalendarDay(now, in: Fixtures.referenceCalendar)
private let tomorrow = today.adding(days: 1)
private let thursday = today.adding(days: 2)

/// Overdue, the day and This Evening, then two days of Upcoming: untimed and timed tasks,
/// stored parts, subtasks (one on its parent's day, one on another), tasks of a viewer's
/// project and tasks assigned to someone else.
private func dataset() -> [TaskItem] {
    var position = 0.0
    func task(
        _ id: TaskID, _ due: Due, part: DayPart? = nil, evening: Bool = false, assignee: UserID? = nil,
        parent: TaskID? = nil
    ) -> TaskItem {
        position += 1_000
        var task = TaskItem(id: id, title: id.rawValue, due: due, createdAt: now, position: position)
        task.dayPart = part
        task.evening = evening
        task.assigneeID = assignee
        task.parentID = parent
        if id.rawValue.hasSuffix("-viewed") { task.projectID = "viewed" }
        return task
    }
    var tasks = [
        task("late1", .allDay(today.adding(days: -2))), task("late2", .allDay(today.adding(days: -1))),
        task("night1", .allDay(today), evening: true), task("night2", .floating(today, hour: 20), evening: true),
    ]
    for (name, day) in [("t", today), ("w", tomorrow), ("h", thursday)] {
        tasks += [
            task(TaskID(rawValue: "\(name)-any1"), .allDay(day)),
            task(TaskID(rawValue: "\(name)-any2-viewed"), .allDay(day)),
            task(TaskID(rawValue: "\(name)-any3"), .allDay(day), assignee: "other"),
            task(TaskID(rawValue: "\(name)-sub"), .allDay(day), parent: TaskID(rawValue: "\(name)-any1")),
            task(TaskID(rawValue: "\(name)-08"), .floating(day, hour: 8)),
            task(TaskID(rawValue: "\(name)-09"), .floating(day, hour: 9), assignee: "other"),
            task(TaskID(rawValue: "\(name)-morning"), .allDay(day), part: .morning),
            task(TaskID(rawValue: "\(name)-14"), .floating(day, hour: 14)),
            task(TaskID(rawValue: "\(name)-15-viewed"), .floating(day, hour: 15)),
        ]
    }
    tasks.append(task("elsewhere", .allDay(thursday), parent: "w-any1"))
    return tasks
}

/// Move Up and Move Down of every row come from one index per list state (issue #5). It
/// answers what walking the shown rows answers, and never for an earlier state.
@Suite("The day order's index")
@MainActor
struct DayOrderIndexTests {
    private let repository = FixtureRepository(
        tasks: dataset(), calendar: Fixtures.referenceCalendar, now: { now })

    private func lists(calendar: Calendar = Fixtures.referenceCalendar) async -> (TaskLists, Task<Void, Never>) {
        await repository.setTeam(
            Team(me: "me", memberships: [ProjectMembership(projectID: "viewed", role: .viewer)]))
        let lists = TaskLists(repository: repository, toastDuration: .seconds(60), now: { now }, calendar: calendar)
        let run = Task { await lists.run() }
        #expect(await eventually { lists.today.hasLoaded && lists.upcoming.hasLoaded && lists.team.team.me == "me" })
        return (lists, run)
    }

    /// The rows `task` moves among, found by walking the rows as shown, as the lists did
    /// before the index.
    private func walkedGroup(
        of task: TaskItem, in lists: TaskLists, page: DayOrderPage, parts: Bool, calendar: Calendar
    ) -> [TaskItem]? {
        let groups =
            page == .today
            ? [lists.today.buckets.today, lists.today.buckets.evening] : lists.upcoming.days.map(\.tasks)
        guard let rows = groups.first(where: { $0.contains { $0.id == task.id } }) else { return nil }
        guard parts else { return rows }
        var runs: [[TaskItem]] = []
        for row in rows {
            if let last = runs.last?.last,
                last.placedPartOfDay(calendar: calendar) == row.placedPartOfDay(calendar: calendar)
            {
                runs[runs.count - 1].append(row)
            } else {
                runs.append([row])
            }
        }
        return runs.first { $0.contains { $0.id == task.id } }
    }

    /// Every row of both pages, asked on both pages, answers as the walk does.
    private func expectWalked(
        _ lists: TaskLists, parts: Bool, calendar: Calendar = Fixtures.referenceCalendar, _ state: Comment
    ) {
        for page in DayOrderPage.allCases {
            for task in lists.today.tasks + lists.upcoming.tasks {
                let group = walkedGroup(of: task, in: lists, page: page, parts: parts, calendar: calendar)
                let indexed =
                    page == .today ? lists.today.dayOrderGroup(of: task) : lists.upcoming.dayOrderGroup(of: task)
                #expect(indexed == group, state)
                for step in [ManualOrder.Step.up, .down, .top, .bottom, .index(0)] {
                    let placement = group.flatMap {
                        DayOrder.placement(of: task.id.rawValue, in: $0.map(\.id.rawValue), step)
                    }
                    #expect(lists.canReorderInDay(task, step, page: page) == (placement != nil), state)
                    let place =
                        page == .today
                        ? lists.today.dayOrderPlacement(of: task, step)
                        : lists.upcoming.dayOrderPlacement(of: task, step)
                    #expect(place == placement, state)
                }
            }
        }
    }

    private func task(_ id: TaskID, in lists: TaskLists) throws -> TaskItem {
        try #require((lists.today.tasks + lists.upcoming.tasks).first { $0.id == id })
    }

    private func ids(_ tasks: [TaskItem]?) -> [TaskID] { (tasks ?? []).map(\.id) }

    @Test("Every list state has its own answers: others' tasks, day parts, the sort, a new date, completion")
    func states() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        expectWalked(lists, parts: false, "Others' tasks hidden")
        #expect(!ids(lists.today.dayOrderGroup(of: try task("t-any1", in: lists))).contains("t-any3"))

        // The switch applies at once, before the repository sends the lists again.
        let shows = lists.team.setShowsOthersTasks(true)
        expectWalked(lists, parts: false, "Others' tasks shown")
        #expect(ids(lists.today.dayOrderGroup(of: try task("t-any1", in: lists))).contains("t-any3"))
        #expect(ids(lists.upcoming.dayOrderGroup(of: try task("w-any1", in: lists))).contains("w-any3"))
        await shows.value

        await repository.setGroupsTodayByDayPart(true)
        let untimed = try task("w-any1", in: lists)
        #expect(
            await eventually {
                lists.today.usesDayParts && !ids(lists.upcoming.dayOrderGroup(of: untimed)).contains("w-14")
            })
        expectWalked(lists, parts: true, "Day parts on")
        #expect(
            ids(lists.upcoming.dayOrderGroup(of: try task("w-14", in: lists))) == ["w-14", "w-15-viewed"])

        let hides = lists.team.setShowsOthersTasks(false)
        expectWalked(lists, parts: true, "Day parts on, others' tasks hidden again")
        await hides.value

        let order = DayOrderSettings(
            sortBy: "position", sortDirection: "asc", order: ["t-sub", "w-sub", "h-15-viewed"],
            upcomingSortBy: "position", upcomingSortDirection: "desc")
        await repository.setDayOrder(order)
        #expect(
            await eventually { lists.today.dayOrder == order && lists.upcoming.dayOrder == order.page(.upcoming) })
        expectWalked(lists, parts: true, "Ordered by hand")

        let moved = try task("w-14", in: lists)
        #expect(await lists.drop(moved, onDay: thursday))
        #expect(await eventually { lists.upcoming.day(listing: moved) == thursday })
        expectWalked(lists, parts: true, "Another day")

        let done = try task("t-any1", in: lists)
        await lists.today.toggleCompletion(of: done)
        #expect(await eventually { !lists.today.tasks.contains { $0.id == "t-any1" } })
        expectWalked(lists, parts: true, "Completed")
        #expect(!lists.canReorderInDay(done, .down), "No longer listed")
    }

    @Test("Steps stop at the day, the part and This Evening; Overdue has none, and a viewer's task keeps its own")
    func edges() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        let last = try #require(lists.upcoming.days.first { $0.day == tomorrow }?.tasks.last)
        let first = try #require(lists.upcoming.days.first { $0.day == thursday }?.tasks.first)
        #expect(!lists.canReorderInDay(last, .down, page: .upcoming))
        #expect(lists.canReorderInDay(last, .up, page: .upcoming))
        #expect(!lists.canReorderInDay(first, .up, page: .upcoming))
        #expect(lists.canReorderInDay(first, .down, page: .upcoming))
        #expect(!lists.canReorderInDay(try task("night1", in: lists), .up))
        #expect(!lists.canReorderInDay(try task("late2", in: lists), .up))
        let viewed = try task("w-any2-viewed", in: lists)
        #expect(await eventually { !lists.canMove(viewed) })
        #expect(lists.canReorderInDay(viewed, .up, page: .upcoming), "The order is the user's own")
        // The row's copy decides whether it is open, not the list's.
        var done = try task("t-any1", in: lists)
        done.completedAt = now
        #expect(!lists.canReorderInDay(done, .down))
        var deleted = try task("t-any1", in: lists)
        deleted.deletedAt = now
        #expect(!lists.canReorderInDay(deleted, .down))
    }

    @Test("Moves follow each other: each is made from the list as it is then, subtasks and a viewer's task included")
    func moves() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        for page in DayOrderPage.allCases {
            func rows() -> [TaskID] {
                page == .today
                    ? ids(lists.today.buckets.today)
                    : ids(lists.upcoming.days.first { $0.day == tomorrow }?.tasks)
            }
            for suffix in ["-sub", "-any2-viewed"] {
                let id = TaskID(rawValue: (page == .today ? "t" : "w") + suffix)
                while let from = rows().firstIndex(of: id), from > 0 {
                    var expected = rows()
                    expected.swapAt(from, from - 1)
                    let row = try task(id, in: lists)
                    #expect(lists.canReorderInDay(row, .up, page: page))
                    #expect(await lists.reorderInDay(row, .up, page: page))
                    try #require(await eventually { rows() == expected })
                }
                #expect(!lists.canReorderInDay(try task(id, in: lists), .up, page: page))
            }
        }
        expectWalked(lists, parts: false, "After the moves")
    }

    @Test("A due time is in the part of the day it has in the viewer's zone")
    func timeZone() async throws {
        let berlin = try #require(TimeZone(identifier: "Europe/Berlin"))
        let start = try #require(thursday.start(in: Fixtures.referenceCalendar))
        // 10:00 in Berlin is the morning there and 13:00, the afternoon, in Dubai.
        let due = Due.zoned(thursday, hour: 10, timeZone: berlin)
        let zoned = TaskItem(id: "zoned", title: "zoned", due: due, createdAt: start, position: 1)
        _ = try await repository.perform(.create(id: .generate(), task: zoned))
        await repository.setGroupsTodayByDayPart(true)
        var groups: [[TaskID]] = []
        for identifier in ["Europe/Berlin", "Asia/Dubai"] {
            var calendar = Fixtures.referenceCalendar
            calendar.timeZone = try #require(TimeZone(identifier: identifier))
            let (lists, run) = await lists(calendar: calendar)
            defer { run.cancel() }
            #expect(
                await eventually {
                    lists.today.usesDayParts && !ids(lists.upcoming.dayOrderGroup(of: zoned)).contains("h-any1")
                })
            expectWalked(lists, parts: true, calendar: calendar, "\(identifier)")
            groups.append(ids(lists.upcoming.dayOrderGroup(of: zoned)))
        }
        #expect(groups[0].contains("h-08") && !groups[0].contains("h-14"))
        #expect(groups[1].contains("h-14") && !groups[1].contains("h-08"))
    }

    @Test("A row that reads a ready index still follows the list, the switch and day parts")
    func observation() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        func changes(
            _ page: DayOrderPage, _ id: TaskID, after change: () async throws -> Void
        ) async throws -> Bool {
            let row = try task(id, in: lists)
            _ = lists.canReorderInDay(row, .up, page: page)
            let changed = Flag()
            withObservationTracking {
                _ = lists.canReorderInDay(row, .up, page: page)
            } onChange: {
                changed.set()
            }
            try await change()
            return await eventually { changed.isSet }
        }
        for (page, id) in [(DayOrderPage.today, TaskID("t-any1")), (.upcoming, "w-any1")] {
            #expect(
                try await changes(page, id) {
                    var new = try task(id, in: lists)
                    new.id = TaskID(rawValue: "\(id.rawValue)-new")
                    _ = try await repository.perform(.create(id: .generate(), task: new))
                })
            let shows = lists.team.showsOthersTasks
            #expect(try await changes(page, id) { await lists.team.setShowsOthersTasks(!shows).value })
        }
        #expect(try await changes(.today, "t-any1") { await repository.setGroupsTodayByDayPart(true) })
    }

    @Test("A task listed twice counts at its first place")
    func duplicates() {
        let rows = dataset()
        let index = DayOrderIndex(
            runs: [[rows[0], rows[1], rows[0]], [rows[1], rows[2]]], conditions: DayOrderIndex.Conditions())
        #expect(index.group(of: rows[1].id)?.map(\.id) == [rows[0].id, rows[1].id, rows[0].id])
        #expect(index.placement(of: rows[0].id, .up) == nil)
        #expect(index.placement(of: rows[0].id, .down) == .after(rows[1].id.rawValue))
        #expect(index.placement(of: rows[2].id, .up) == .before(rows[1].id.rawValue))
        #expect(index.placement(of: "gone", .up) == nil && index.group(of: "gone") == nil)
    }
}

/// Set from an observation's `onChange`, which is not on the main actor.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
