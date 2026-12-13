import Foundation
import Testing
@testable import OpenTodoModel

private func calendar(_ zone: String) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: zone)!
    return calendar
}

private func instant(_ iso: String) -> Date {
    ISO8601DateFormatter().date(from: iso)!
}

private func day(_ string: String) -> CalendarDay {
    CalendarDay(string)!
}

private func zone(_ identifier: String) -> TimeZone {
    TimeZone(identifier: identifier)!
}

private func task(
    _ id: String, due: Due?, project: ProjectID? = nil, parent: TaskID? = nil,
    completedAt: Date? = nil, deletedAt: Date? = nil, position: Double = 0
) -> TaskItem {
    TaskItem(
        id: TaskID(id), title: id, due: due, completedAt: completedAt, deletedAt: deletedAt,
        projectID: project, parentID: parent, createdAt: instant("2026-01-01T00:00:00Z"), position: position)
}

/// `"YYYY-MM-DD: id id …"` per day, for compact expectations.
private func outline(_ days: [UpcomingDay]) -> [String] {
    days.map { "\($0.day): " + $0.tasks.map(\.id.rawValue).joined(separator: " ") }
}

@Suite("Upcoming grouping")
struct UpcomingGroupingTests {
    let berlin = calendar("Europe/Berlin")

    @Test("Open tasks after today, one entry per day with tasks, sorted like Today within a day")
    func grouping() {
        let now = instant("2026-03-11T10:00:00Z")
        let tasks = [
            task("today", due: .allDay(day("2026-03-11"))),
            task("overdue", due: .allDay(day("2026-03-10"))),
            task("tomorrow-late", due: .floating(day("2026-03-12"), hour: 18), position: 1),
            task("tomorrow-all-day", due: .allDay(day("2026-03-12")), position: 2),
            task("tomorrow-early", due: .floating(day("2026-03-12"), hour: 8), position: 3),
            task("tomorrow-early-b", due: .floating(day("2026-03-12"), hour: 8), position: 0),
            task("done", due: .allDay(day("2026-03-12")), completedAt: now),
            task("deleted", due: .allDay(day("2026-03-13")), deletedAt: now),
            task("undated", due: nil),
            task("next-year", due: .allDay(day("2027-01-05"))),
            task("next-week", due: .allDay(day("2026-03-18"))),
        ]
        let days = UpcomingGrouping.days(for: tasks, now: now, calendar: berlin)
        #expect(
            outline(days) == [
                "2026-03-12: tomorrow-all-day tomorrow-early-b tomorrow-early tomorrow-late",
                "2026-03-18: next-week",
                "2027-01-05: next-year",
            ])
        #expect(days.first?.id == day("2026-03-12"))
        #expect(UpcomingGrouping.days(for: [TaskItem](), now: now, calendar: berlin).isEmpty)
    }

    @Test("Zoned dues are grouped by the day in the viewer's zone; floating dues by their own date")
    func timeZones() {
        // 12 October 2026: 12:00 in Berlin, 19:00 in Tokyo, 06:00 in New York.
        let now = instant("2026-10-12T10:00:00Z")
        let tokyo = zone("Asia/Tokyo")
        let newYork = zone("America/New_York")
        let tasks = [
            // 14 Oct 01:00 Tokyo = 13 Oct 18:00 Berlin = 13 Oct 12:00 New York.
            task("tokyo-early", due: .zoned(day("2026-10-14"), hour: 1, timeZone: tokyo)),
            // 13 Oct 22:00 New York = 14 Oct 04:00 Berlin = 14 Oct 11:00 Tokyo.
            task("ny-late", due: .zoned(day("2026-10-13"), hour: 22, timeZone: newYork)),
            // Stored for today, but 13 Oct 05:00 in Berlin: Upcoming there.
            task("ny-tonight", due: .zoned(day("2026-10-12"), hour: 23, timeZone: newYork)),
            // Stored for tomorrow, but 12 Oct 18:00 in Berlin: Today there, not Upcoming.
            task("tokyo-tomorrow", due: .zoned(day("2026-10-13"), hour: 1, timeZone: tokyo)),
            task("floating", due: .floating(day("2026-10-13"), hour: 9)),
        ]
        #expect(
            outline(UpcomingGrouping.days(for: tasks, now: now, calendar: berlin)) == [
                "2026-10-13: ny-tonight floating tokyo-early",
                "2026-10-14: ny-late",
            ])
        #expect(
            outline(UpcomingGrouping.days(for: tasks, now: now, calendar: calendar("Asia/Tokyo"))) == [
                "2026-10-13: tokyo-tomorrow floating ny-tonight",
                "2026-10-14: tokyo-early ny-late",
            ])
        #expect(
            outline(UpcomingGrouping.days(for: tasks, now: now, calendar: calendar("America/New_York"))) == [
                "2026-10-13: floating tokyo-early ny-late"
            ])
    }

    @Test("Zoned dues across Berlin's spring-forward gap and autumn overlap")
    func daylightSaving() {
        let berlinZone = zone("Europe/Berlin")
        let newYork = zone("America/New_York")
        // 27 March 2026, 13:00 in Berlin (CET); New York is already on EDT.
        let spring = instant("2026-03-27T12:00:00Z")
        let springTasks = [
            // 02:30 on 29 March does not exist in Berlin: 03:00 CEST (01:00 UTC).
            task("gap", due: .zoned(day("2026-03-29"), hour: 2, minute: 30, timeZone: berlinZone)),
            // 28 March 20:00 EDT = 29 March 00:00 UTC = 01:00 CET.
            task("ny-evening", due: .zoned(day("2026-03-28"), hour: 20, timeZone: newYork)),
            // 28 March 21:30 EDT = 29 March 01:30 UTC = 03:30 CEST.
            task("ny-later", due: .zoned(day("2026-03-28"), hour: 21, minute: 30, timeZone: newYork)),
        ]
        let inBerlin = UpcomingGrouping.days(for: springTasks, now: spring, calendar: berlin)
        #expect(outline(inBerlin) == ["2026-03-29: ny-evening gap ny-later"])
        #expect(
            inBerlin.first?.tasks.compactMap { $0.due?.local(in: berlin).time?.description } == [
                "01:00", "03:00", "03:30",
            ])
        #expect(
            outline(UpcomingGrouping.days(for: springTasks, now: spring, calendar: calendar("America/New_York")))
                == ["2026-03-28: ny-evening gap ny-later"])

        // 23 October 2026; 02:30 on 25 October happens twice in Berlin: the first (CEST)
        // is 00:30 UTC, which is 01:30 BST in London and 20:30 EDT on the 24th in New York.
        let autumn = instant("2026-10-23T12:00:00Z")
        let autumnTasks = [
            task("overlap", due: .zoned(day("2026-10-25"), hour: 2, minute: 30, timeZone: berlinZone)),
            task("floating", due: .floating(day("2026-10-25"), hour: 2, minute: 30)),
        ]
        #expect(
            outline(UpcomingGrouping.days(for: autumnTasks, now: autumn, calendar: calendar("Europe/London")))
                == ["2026-10-25: overlap floating"])
        #expect(
            outline(UpcomingGrouping.days(for: autumnTasks, now: autumn, calendar: calendar("America/New_York")))
                == ["2026-10-24: overlap", "2026-10-25: floating"])
    }

    @Test("At midnight the first Upcoming day becomes Today, also on a 23-hour day")
    func midnightRollover() {
        let tasks = [
            task("12th", due: .allDay(day("2026-03-12"))),
            task("13th", due: .floating(day("2026-03-13"), hour: 9)),
        ]
        // 23:59 and 00:01 in Berlin (CET).
        #expect(
            outline(UpcomingGrouping.days(for: tasks, now: instant("2026-03-11T22:59:00Z"), calendar: berlin))
                == ["2026-03-12: 12th", "2026-03-13: 13th"])
        #expect(
            outline(UpcomingGrouping.days(for: tasks, now: instant("2026-03-11T23:01:00Z"), calendar: berlin))
                == ["2026-03-13: 13th"])

        // 29 March 2026 has 23 hours in Berlin: it starts at 23:00 UTC and ends at 22:00 UTC.
        let dst = [task("29th", due: .allDay(day("2026-03-29"))), task("30th", due: .allDay(day("2026-03-30")))]
        func upcoming(at iso: String) -> [String] {
            outline(UpcomingGrouping.days(for: dst, now: instant(iso), calendar: berlin))
        }
        #expect(upcoming(at: "2026-03-28T22:59:00Z") == ["2026-03-29: 29th", "2026-03-30: 30th"])
        #expect(upcoming(at: "2026-03-28T23:00:30Z") == ["2026-03-30: 30th"])
        #expect(upcoming(at: "2026-03-29T21:59:00Z") == ["2026-03-30: 30th"])
        #expect(upcoming(at: "2026-03-29T22:00:30Z") == [])
    }
}

@Suite("Open-task counts")
struct OpenTaskCountsTests {
    let berlin = calendar("Europe/Berlin")
    let now = instant("2026-03-11T10:00:00Z")

    var tasks: [TaskItem] {
        let done = now
        return [
            task("inbox", due: nil),
            task("inbox-subtask", due: nil, parent: "inbox"),
            task("inbox-done", due: nil, completedAt: done),
            task("inbox-deleted", due: nil, deletedAt: done),
            task("p1-undated", due: nil, project: "p1"),
            task("p1-overdue", due: .allDay(day("2026-03-10")), project: "p1"),
            task("p1-done", due: .allDay(day("2026-03-11")), project: "p1", completedAt: done),
            task("p1-deleted", due: .allDay(day("2026-03-11")), project: "p1", deletedAt: done),
            task("p2-tonight", due: .floating(day("2026-03-11"), hour: 20), project: "p2"),
            task("p2-tomorrow", due: .allDay(day("2026-03-12")), project: "p2"),
            task("no-project-today", due: .allDay(day("2026-03-11"))),
            // 12 March 06:00 Tokyo = 11 March 22:00 Berlin: Today.
            task("tokyo", due: .zoned(day("2026-03-12"), hour: 6, timeZone: zone("Asia/Tokyo"))),
        ]
    }

    @Test("Open counts follow their lists and completed tasks contribute to project progress")
    func counts() {
        let counts = OpenTaskCounts.counting(tasks, now: now, calendar: berlin)
        #expect(counts.inbox == 2)
        #expect(counts.overdue == 1)
        #expect(counts.today == 4)
        #expect(counts.projects == ["p1": 2, "p2": 2])
        #expect(counts.count(for: "p1") == 2)
        #expect(counts.count(for: "unknown") == 0)
        // The same numbers as the lists.
        let buckets = TodayBucketing.buckets(for: tasks, now: now, calendar: berlin)
        #expect(counts.today == buckets.count)
        #expect(counts.overdue == buckets.overdue.count)
        #expect(counts.inbox == tasks.filter { !$0.isCompleted && !$0.isDeleted && $0.isInInbox }.count)
        #expect(counts.completedProjects == ["p1": 1])
        #expect(counts.progress(for: "p1") == 1.0 / 3)
        #expect(OpenTaskCounts.zero.progress(for: "p1") == nil)
        let empty = OpenTaskCounts.counting([TaskItem](), now: now, calendar: berlin)
        #expect(empty == OpenTaskCounts(completedProjects: [:]))
        #expect(empty.progress(for: "p1") == 0)
    }

    @Test("After midnight, Today's tasks count as overdue and tomorrow's as today")
    func countsNextDay() {
        let counts = OpenTaskCounts.counting(tasks, now: instant("2026-03-11T23:00:30Z"), calendar: berlin)
        #expect(counts.overdue == 4)
        #expect(counts.today == 5)
        #expect(counts.inbox == 2)
    }

    @Test("Project colour, Upcoming days and counts survive a Codable round trip; a missing colour reads as nil")
    func codable() throws {
        let project = Project(id: "p", name: "Garten", position: 1, color: "#2f9e44")
        #expect(try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project)) == project)
        let old = try JSONDecoder().decode(Project.self, from: Data(#"{"id":"p","name":"Garten","position":1}"#.utf8))
        #expect(old.color == nil)
        let days = UpcomingGrouping.days(for: tasks, now: now, calendar: berlin)
        #expect(try JSONDecoder().decode([UpcomingDay].self, from: JSONEncoder().encode(days)) == days)
        let counts = OpenTaskCounts.counting(tasks, now: now, calendar: berlin)
        #expect(try JSONDecoder().decode(OpenTaskCounts.self, from: JSONEncoder().encode(counts)) == counts)
    }
}
