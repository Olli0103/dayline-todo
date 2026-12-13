import Foundation
import Testing
@testable import OpenTodoModel

/// The "completed today" rule and the per-command sync state (issue #75).
@Suite("Completed today")
struct CompletedTodayTests {
    static func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    let berlin = Self.calendar("Europe/Berlin")
    /// Wednesday 11 March 2026, 11:00 in Berlin.
    let now = Date(timeIntervalSince1970: 1_773_223_200)

    func task(_ id: TaskID, completedAt: Date?, deletedAt: Date? = nil) -> TaskItem {
        TaskItem(
            id: id, title: "Task \(id)", completedAt: completedAt, deletedAt: deletedAt,
            createdAt: Date(timeIntervalSince1970: 0))
    }

    @Test("Today is the local day of now: from its start up to the start of the next day")
    func interval() {
        let day = CompletedToday.interval(now: now, calendar: berlin)
        // 11 March 2026 00:00 and 12 March 2026 00:00 in Berlin (UTC+1).
        #expect(day.lowerBound == Date(timeIntervalSince1970: 1_773_183_600))
        #expect(day.upperBound == Date(timeIntervalSince1970: 1_773_270_000))
    }

    @Test("A daylight-saving day is 23 hours long, and still one day")
    func daylightSaving() {
        // Sunday 29 March 2026, 12:00 in Berlin: clocks go forward at 02:00.
        let noon = Date(timeIntervalSince1970: 1_774_778_400)
        let day = CompletedToday.interval(now: noon, calendar: berlin)
        #expect(day.upperBound.timeIntervalSince(day.lowerBound) == 23 * 3_600)
    }

    @Test("Only tasks completed within the day count; deleted ones never do")
    func membership() {
        let day = CompletedToday.interval(now: now, calendar: berlin)
        let tasks = [
            task("start", completedAt: day.lowerBound),
            task("last-ms", completedAt: day.upperBound.addingTimeInterval(-0.001)),
            task("yesterday", completedAt: day.lowerBound.addingTimeInterval(-0.001)),
            task("tomorrow", completedAt: day.upperBound),
            task("open", completedAt: nil),
            task("deleted", completedAt: now, deletedAt: now),
        ]
        let ids = CompletedToday.tasks(tasks, now: now, calendar: berlin).map(\.id)
        #expect(ids == ["last-ms", "start"])
        #expect(CompletedToday.contains(tasks[0], now: now, calendar: berlin))
        #expect(!CompletedToday.contains(tasks[5], now: now, calendar: berlin))
    }

    @Test("Most recently completed first; equal times by ID")
    func order() {
        let tasks = [
            task("b", completedAt: now.addingTimeInterval(-60)),
            task("c", completedAt: now),
            task("a", completedAt: now.addingTimeInterval(-60)),
        ]
        #expect(CompletedToday.tasks(tasks, now: now, calendar: berlin).map(\.id) == ["c", "a", "b"])
    }

    @Test("The day follows the device's time zone")
    func timeZones() {
        // Completed half an hour ago: 10:30 in Berlin and 05:30 in New York on 11 March,
        // but 23:30 the day before now in Honolulu (now is 00:00 on 11 March) and in
        // Kiritimati (now is 00:00 on 12 March).
        let completed = task("t", completedAt: now.addingTimeInterval(-1_800))
        #expect(CompletedToday.contains(completed, now: now, calendar: berlin))
        #expect(CompletedToday.contains(completed, now: now, calendar: Self.calendar("America/New_York")))
        #expect(!CompletedToday.contains(completed, now: now, calendar: Self.calendar("Pacific/Honolulu")))
        #expect(!CompletedToday.contains(completed, now: now, calendar: Self.calendar("Pacific/Kiritimati")))
    }

    // MARK: - The account's day start (issue #139)

    /// `hour`:`minute` on `day` March 2026 in Berlin (UTC+1 in early March).
    func berlinTime(day: Int, hour: Int, minute: Int = 0) -> Date {
        berlin.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour, minute: minute))!
    }

    @Test("With a 04:30 day start, the day runs from 04:30 to 04:30 the next morning")
    func dayStartInterval() {
        let twoAM = berlinTime(day: 12, hour: 2)
        let night = CompletedToday.interval(now: twoAM, calendar: berlin, dayStartMinutes: 270)
        #expect(night.lowerBound == berlinTime(day: 11, hour: 4, minute: 30))
        #expect(night.upperBound == berlinTime(day: 12, hour: 4, minute: 30))
        let fiveAM = berlinTime(day: 12, hour: 5)
        let morning = CompletedToday.interval(now: fiveAM, calendar: berlin, dayStartMinutes: 270)
        #expect(morning.lowerBound == berlinTime(day: 12, hour: 4, minute: 30))
        #expect(morning.upperBound == berlinTime(day: 13, hour: 4, minute: 30))
        // At the day start itself the new day has begun.
        let atStart = CompletedToday.interval(
            now: berlinTime(day: 12, hour: 4, minute: 30), calendar: berlin, dayStartMinutes: 270)
        #expect(atStart == morning)
        // Midnight (0) is the calendar day, as without a day start.
        #expect(
            CompletedToday.interval(now: twoAM, calendar: berlin, dayStartMinutes: 0)
                == CompletedToday.interval(now: twoAM, calendar: berlin))
    }

    @Test("Before 04:30 last evening's completions still count; from 04:30 they don't")
    func dayStartMembership() {
        let evening = task("evening", completedAt: berlinTime(day: 11, hour: 22))
        let lateNight = task("late-night", completedAt: berlinTime(day: 12, hour: 1, minute: 15))
        let earlyMorning = task("early-morning", completedAt: berlinTime(day: 11, hour: 4, minute: 29))
        let tasks = [evening, lateNight, earlyMorning]

        let twoAM = berlinTime(day: 12, hour: 2)
        #expect(
            CompletedToday.tasks(tasks, now: twoAM, calendar: berlin, dayStartMinutes: 270).map(\.id)
                == ["late-night", "evening"])
        // Counted from midnight, the evening's completion would already be gone.
        #expect(CompletedToday.tasks(tasks, now: twoAM, calendar: berlin).map(\.id) == ["late-night"])

        let fiveAM = berlinTime(day: 12, hour: 5)
        #expect(CompletedToday.tasks(tasks, now: fiveAM, calendar: berlin, dayStartMinutes: 270).isEmpty)
        #expect(!CompletedToday.contains(lateNight, now: fiveAM, calendar: berlin, dayStartMinutes: 270))
        #expect(CompletedToday.contains(lateNight, now: twoAM, calendar: berlin, dayStartMinutes: 270))
    }

    @Test("The day start follows the rule of the Today list: before 04:30 on the wall clock is the day before")
    func dayStartMatchesTodayRule() {
        // Every completion counts exactly when its account day is now's, also across the
        // spring daylight-saving change in Berlin (29 March 2026): that day starts at 04:30
        // summer time, not 4 h 30 min after midnight (issue #218).
        let start = berlinTime(day: 27, hour: 0)
        for nowStep in stride(from: 0, through: 96, by: 7) {
            let at = start.addingTimeInterval(TimeInterval(nowStep) * 3_600)
            for doneStep in stride(from: -40, through: 40, by: 3) {
                let completed = task("t", completedAt: at.addingTimeInterval(TimeInterval(doneStep) * 1_800))
                let moved = { (date: Date) -> CalendarDay in
                    let parts = berlin.dateComponents([.hour, .minute], from: date)
                    let day = CalendarDay(date, in: berlin)
                    return parts.hour! * 60 + parts.minute! < 270 ? day.adding(days: -1) : day
                }
                let expected = moved(completed.completedAt!) == moved(at)
                #expect(
                    CompletedToday.contains(completed, now: at, calendar: berlin, dayStartMinutes: 270) == expected,
                    "now +\(nowStep) h, completed \(doneStep) half hours from it")
            }
        }
    }
}

@Suite("Command sync state")
struct CommandSyncStateTests {
    @Test("Confirmed, rejected and cancelled are final; the others can still change")
    func finality() {
        let final: [CommandSyncState] = [.confirmed, .rejected(reason: "forbidden"), .cancelled]
        let open: [CommandSyncState] = [.unknown, .pending, .sent, .failed(.offline)]
        #expect(final.allSatisfy { $0.isFinal })
        #expect(!open.contains { $0.isFinal })
    }
}
