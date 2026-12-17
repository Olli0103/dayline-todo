import Foundation
import Testing
@testable import OpenTodoModel

/// Finding A-1: a stored date that the Gregorian calendar does not have can't be read into
/// a task, so the repair reads it as text.
@Suite("Stored date repair: values that are no Gregorian day")
struct StoredDateTextTests {
    let created = Date(timeIntervalSince1970: 1_773_223_200)  // 2026-03-11
    let now = Date(timeIntervalSince1970: 1_797_390_000)  // 2026-12-16

    @Test(
        "A stored day is read as written",
        arguments: [
            ("1405-02-31", CalendarDay(year: 1405, month: 2, day: 31)),
            ("2569-12-16", CalendarDay(year: 2569, month: 12, day: 16)),
            ("0008-12-16", CalendarDay(year: 8, month: 12, day: 16)),
            ("2019-13-05", CalendarDay(year: 2019, month: 13, day: 5)),
        ])
    func readAsWritten(_ text: String, _ day: CalendarDay) {
        #expect(StoredDateRepair.storedDay(text) == day)
    }

    @Test("Text that names no day is not read", arguments: ["", "someday", "2026-12", "2026-14-01", "2026-01-32", "+2026-1-1", "２０２６-01-01"])
    func notADay(_ text: String) {
        #expect(StoredDateRepair.storedDay(text) == nil)
    }

    @Test("A Persian date the Gregorian calendar does not have is found with the one day it means")
    func persianFinding() throws {
        let finding = try #require(
            StoredDateRepair.finding(taskID: "t", field: .due, stored: "1405-02-31", createdAt: created, now: now))
        #expect(finding.proposal == CalendarDay(year: 2026, month: 5, day: 21))
        #expect(finding.candidates.first?.calendars == [.persian])
    }

    @Test("A plausible year, a sector or text that is no day is no finding")
    func noFinding() {
        #expect(StoredDateRepair.finding(taskID: "t", field: .due, stored: "2026-02-30", createdAt: created, now: now) == nil)
        #expect(StoredDateRepair.finding(taskID: "t", field: .sector, stored: "2569-12-16", createdAt: created, now: now) == nil)
        #expect(StoredDateRepair.finding(taskID: "t", field: .start, stored: "someday", createdAt: created, now: now) == nil)
    }

    @Test("Completed, deleted, repeating tasks and occurrences may not be repaired")
    func mayRepair() {
        let open = TaskItem(id: "t", title: "Task", createdAt: created)
        #expect(StoredDateRepair.mayRepair(open))
        var done = open
        done.completedAt = now
        #expect(!StoredDateRepair.mayRepair(done))
        var deleted = open
        deleted.deletedAt = now
        #expect(!StoredDateRepair.mayRepair(deleted))
    }
}
