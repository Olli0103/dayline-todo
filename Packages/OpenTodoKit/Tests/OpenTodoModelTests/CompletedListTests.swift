import Foundation
import Testing
import OpenTodoModel

/// The Completed list rule (issue #89): every completed task, newest first, by day.
@Suite("Completed list")
struct CompletedListTests {
    static func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    let berlin = Self.calendar("Europe/Berlin")
    /// Wednesday 11 March 2026, 11:00 in Berlin.
    let now = Date(timeIntervalSince1970: 1_773_223_200)

    func task(
        _ id: TaskID, completedAt: Date?, deletedAt: Date? = nil, projectID: ProjectID? = nil
    ) -> TaskItem {
        TaskItem(
            id: id, title: "Task \(id)", completedAt: completedAt, deletedAt: deletedAt, projectID: projectID,
            createdAt: Date(timeIntervalSince1970: 0))
    }

    var tasks: [TaskItem] {
        [
            task("open", completedAt: nil),
            task("old", completedAt: now.addingTimeInterval(-40 * 86_400), projectID: "work"),
            task("deleted", completedAt: now, deletedAt: now),
            task("today", completedAt: now.addingTimeInterval(-60)),
            task("same-b", completedAt: now.addingTimeInterval(-86_400)),
            task("same-a", completedAt: now.addingTimeInterval(-86_400), projectID: "work"),
            task("home", completedAt: now.addingTimeInterval(-2 * 86_400), projectID: "home"),
        ]
    }

    @Test("Every completed task, most recently completed first, equal times by ID; never open or deleted")
    func all() {
        #expect(CompletedList.tasks(tasks, in: .all).map(\.id) == ["today", "same-a", "same-b", "home", "old"])
        #expect(!CompletedList.contains(tasks[0], in: .all))
        #expect(!CompletedList.contains(tasks[2], in: .all))
    }

    @Test("A skipped occurrence record is not a completion: never listed or counted (issue #83)")
    func skippedRecords() {
        func record(_ id: TaskID, completedAt: Date?, skipped: Bool) -> TaskItem {
            var record = task(id, completedAt: completedAt, projectID: "home")
            record.serverFacts = TaskServerFacts(
                seriesID: "series", occurrenceDate: CalendarDay(year: 2026, month: 3, day: 10), isSkipped: skipped)
            return record
        }
        let done = record("done-record", completedAt: now.addingTimeInterval(-30), skipped: false)
        let skipped = record("skipped-record", completedAt: now.addingTimeInterval(-20), skipped: true)
        let reopened = record("reopened-record", completedAt: nil, skipped: true)
        let all = tasks + [done, skipped, reopened]

        #expect(CompletedList.isCompletion(done))
        #expect(!CompletedList.isCompletion(skipped))
        #expect(!CompletedList.contains(skipped, in: .all) && !CompletedList.contains(skipped, in: .project("home")))
        #expect(
            CompletedList.tasks(all, in: .all).map(\.id)
                == ["done-record", "today", "same-a", "same-b", "home", "old"])
        let page = CompletedList.page(all, in: .project("home"), limit: 10)
        #expect(page.tasks.map(\.id) == ["done-record", "home"] && page.totalCount == 2)
        // Reopened elsewhere (`completed_at: null`, `skipped` kept): an open occurrence.
        #expect(!reopened.isCompleted && !CompletedList.isCompletion(reopened))
        #expect(CompletedToday.tasks(all, now: now, calendar: berlin).map(\.id) == ["done-record", "today"])
        #expect(!CompletedToday.contains(skipped, now: now, calendar: berlin))
    }

    @Test("A project's scope holds only its own tasks")
    func projectScope() {
        #expect(CompletedList.tasks(tasks, in: .project("work")).map(\.id) == ["same-a", "old"])
        #expect(CompletedList.tasks(tasks, in: .project("home")).map(\.id) == ["home"])
        #expect(CompletedList.tasks(tasks, in: .project("unknown")).isEmpty)
        #expect(!CompletedList.contains(tasks[3], in: .project("work")), "No project is not every project")
    }

    @Test("The order is the completed-today order, cut to no day")
    func sameOrderAsCompletedToday() {
        let todays = CompletedToday.tasks(tasks, now: now, calendar: berlin).map(\.id)
        let all = CompletedList.tasks(tasks, in: .all).map(\.id)
        #expect(Array(all.prefix(todays.count)) == todays)
    }

    @Test("Days: newest day first, the order inside a day kept, by the local day of the completion")
    func days() {
        let sorted = CompletedList.tasks(tasks, in: .all)
        let days = CompletedList.days(sorted, calendar: berlin)
        #expect(
            days.map(\.day) == [
                CalendarDay(year: 2026, month: 3, day: 11), CalendarDay(year: 2026, month: 3, day: 10),
                CalendarDay(year: 2026, month: 3, day: 9), CalendarDay(year: 2026, month: 1, day: 30),
            ])
        #expect(days.map { $0.tasks.map(\.id) } == [["today"], ["same-a", "same-b"], ["home"], ["old"]])
        #expect(days.flatMap(\.tasks) == sorted)
        #expect(CompletedList.days([], calendar: berlin).isEmpty)
        #expect(CompletedList.days([task("open", completedAt: nil)], calendar: berlin).isEmpty)
    }

    @Test("The day is the viewer's: 23:30 in Berlin is the next day in Tokyo")
    func dayFollowsTimeZone() {
        // 10 March 2026, 23:30 in Berlin (22:30 UTC) is 11 March, 07:30 in Tokyo.
        let late = task("late", completedAt: Date(timeIntervalSince1970: 1_773_181_800))
        #expect(CompletedList.days([late], calendar: berlin).map(\.day) == [CalendarDay(year: 2026, month: 3, day: 10)])
        #expect(
            CompletedList.days([late], calendar: Self.calendar("Asia/Tokyo")).map(\.day)
                == [CalendarDay(year: 2026, month: 3, day: 11)])
    }

    @Test("Days follow the account's day start: with 04:30, 01:00 belongs to the day before (issue #218)")
    func daysFollowDayStart() {
        let at = { (day: Int, hour: Int, minute: Int) in
            self.berlin.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour, minute: minute))!
        }
        let sorted = CompletedList.tasks(
            [
                task("evening", completedAt: at(11, 22, 0)),
                task("night", completedAt: at(12, 1, 0)),
                task("before-start", completedAt: at(12, 4, 29)),
                task("morning", completedAt: at(12, 4, 30)),
                // Spring forward (29 March): 05:00 summer time is after the 04:30 day start.
                task("dst-before", completedAt: at(29, 4, 15)),
                task("dst-after", completedAt: at(29, 5, 0)),
            ], in: .all)
        let days = CompletedList.days(sorted, calendar: berlin, dayStartMinutes: 270)
        #expect(
            days.map(\.day) == [29, 28, 12, 11].map { CalendarDay(year: 2026, month: 3, day: $0) })
        #expect(
            days.map { $0.tasks.map(\.id) } == [
                ["dst-after"], ["dst-before"], ["morning"], ["before-start", "night", "evening"],
            ])
        // Without a day start the calendar day counts.
        let midnight = CompletedList.days(sorted, calendar: berlin)
        #expect(midnight.map(\.day) == [29, 12, 11].map { CalendarDay(year: 2026, month: 3, day: $0) })
        #expect(midnight[1].tasks.map(\.id) == ["morning", "before-start", "night"])
    }

    @Test("A page: the newest tasks of the scope and how many there are (issue #168)")
    func page() {
        let first = CompletedList.page(tasks, in: .all, limit: 2)
        #expect(first.tasks.map(\.id) == ["today", "same-a"])
        #expect(first.totalCount == 5 && first.hasMore)
        let work = CompletedList.page(tasks, in: .project("work"), limit: 1)
        #expect(work.tasks.map(\.id) == ["same-a"] && work.totalCount == 2)
        #expect(CompletedList.page(tasks, in: .all, limit: 5).hasMore == false)
        #expect(CompletedList.page(tasks, in: .all, limit: .max).tasks == CompletedList.tasks(tasks, in: .all))
        let none = CompletedList.page(tasks, in: .all, limit: -1)
        #expect(none.tasks.isEmpty && none.totalCount == 5 && none.hasMore)
        #expect(CompletedPage(tasks: Array(tasks.prefix(2)), totalCount: 1).totalCount == 2, "Never below its tasks")
    }
}
