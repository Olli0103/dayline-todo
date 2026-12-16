import Foundation
import Testing
@testable import OpenTodoModel

/// Dates stored in the user's own calendar are found and explained; nothing is written
/// without a choice, and never for a task that changed since.
@Suite("Stored date repair")
struct StoredDateRepairTests {
    let now = Date(timeIntervalSince1970: 1_797_390_000)  // 2026-12-16
    let meant = CalendarDay(year: 2026, month: 12, day: 16)

    /// What the old code stored for `day` with `identifier`.
    func wrong(_ day: CalendarDay, _ identifier: Calendar.Identifier) -> CalendarDay {
        var calendar = Calendar(identifier: identifier)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month, .day], from: day.instant(in: calendar)!)
        return CalendarDay(year: parts.year!, month: parts.month!, day: parts.day!)
    }

    func task(
        due: Due? = nil, deadline: CalendarDay? = nil, start: StartValue? = nil, sector: TimeSector? = nil,
        facts: TaskServerFacts = .none
    ) -> TaskItem {
        TaskItem(
            id: "t", title: "Task", due: due, deadline: deadline, start: start, sector: sector, createdAt: now,
            serverFacts: facts)
    }

    @Test("The dates of the audit", arguments: [
        (Calendar.Identifier.buddhist, "2569-12-16"), (.japanese, "0008-12-16"), (.islamicUmmAlQura, "1448-07-07"),
    ])
    func auditDates(_ identifier: Calendar.Identifier, _ stored: String) throws {
        #expect(wrong(meant, identifier).description == stored)
        let finding = try #require(
            StoredDateRepair.findings(in: [task(due: .allDay(wrong(meant, identifier)))], now: now).first)
        #expect(finding.field == .due)
        #expect(finding.stored == stored)
        #expect(finding.candidates.contains { $0.day == meant && $0.calendars.contains(identifier) })
    }

    @Test("Each calendar's date leads back to the meant one", arguments: StoredDateRepair.calendars)
    func roundTrip(_ identifier: Calendar.Identifier) throws {
        // Use the date written by Apple devices even when the test host maps both
        // Ethiopic identifiers to Amete Mihret (2019, a plausible Gregorian year).
        let stored =
            identifier == .ethiopicAmeteAlem ? CalendarDay(year: 7519, month: 4, day: 7) : wrong(meant, identifier)
        let findings = StoredDateRepair.findings(in: [task(deadline: stored)], now: now)
        let finding = try #require(findings.first)
        #expect(finding.field == .deadline)
        #expect(finding.candidates.contains { $0.day == meant && $0.calendars.contains(identifier) })
        // Never centuries away from the task's life, whatever else the numbers could mean.
        #expect(finding.candidates.allSatisfy { (2025...2047).contains($0.day.year) })
    }

    @Test("A Buddhist date has one meaning; the Islamic calendars may differ by a day")
    func ambiguity() throws {
        let buddhist = try #require(
            StoredDateRepair.findings(in: [task(due: .allDay(wrong(meant, .buddhist)))], now: now).first)
        #expect(buddhist.proposal == meant)
        let islamic = try #require(
            StoredDateRepair.findings(in: [task(due: .allDay(wrong(meant, .islamicUmmAlQura)))], now: now).first)
        #expect(islamic.candidates.count > 1)
        #expect(islamic.proposal == nil, "The user has to choose")
    }

    @Test("Real dates, Someday, completed and deleted tasks are left alone")
    func leftAlone() {
        var completed = task(due: .allDay(wrong(meant, .buddhist)))
        completed.completedAt = now
        var deleted = task(due: .allDay(wrong(meant, .buddhist)))
        deleted.deletedAt = now
        let tasks = [
            task(), task(deadline: CalendarDay(year: 2019, month: 4, day: 7)),
            task(due: .allDay(meant), deadline: CalendarDay(year: 1999, month: 1, day: 1)),
            task(due: .allDay(CalendarDay(year: 2100, month: 1, day: 1)), start: .someday), completed, deleted,
        ]
        #expect(StoredDateRepair.findings(in: tasks, now: now).isEmpty)
    }

    @Test("The confirmed dates are one ordinary command that keeps the time and undoes exactly")
    func command() throws {
        let wrongDay = wrong(meant, .buddhist)
        let stored = task(
            due: .zoned(wrongDay, hour: 9, minute: 30, timeZone: TimeZone(identifier: "Asia/Tokyo")!),
            deadline: wrongDay.adding(days: 1))
        let findings = StoredDateRepair.findings(in: [stored], now: now)
        let choices = Dictionary(uniqueKeysWithValues: try findings.map { ($0, try #require($0.proposal)) })
        let command = try #require(StoredDateRepair.command(applying: choices, to: stored))
        guard case let .update(_, taskID, changes) = command else { throw TestFailure() }
        #expect(taskID == stored.id)
        #expect(changes.due?.new == .zoned(meant, hour: 9, minute: 30, timeZone: TimeZone(identifier: "Asia/Tokyo")!))
        #expect(changes.deadline?.new == meant.adding(days: 1))
        guard case let .update(_, _, undone) = command.inverse else { throw TestFailure() }
        #expect(undone.due?.new == stored.due)
        #expect(undone.deadline?.new == stored.deadline)
    }

    @Test("No command for a date that changed since, another task, or a day that is no candidate")
    func staleChoices() throws {
        let stored = task(due: .allDay(wrong(meant, .buddhist)))
        let finding = try #require(StoredDateRepair.findings(in: [stored], now: now).first)
        #expect(StoredDateRepair.command(applying: [:], to: stored) == nil)
        #expect(StoredDateRepair.command(applying: [finding: meant.adding(days: 1)], to: stored) == nil)
        #expect(StoredDateRepair.command(applying: [finding: meant], to: task(due: .allDay(meant))) == nil)
        var other = stored
        other.id = "other"
        #expect(StoredDateRepair.command(applying: [finding: meant], to: other) == nil)
    }

    @Test("Series and occurrences are reported but get no command")
    func series() throws {
        let day = wrong(meant, .buddhist)
        for facts in [
            TaskServerFacts(recurrence: "every day"), TaskServerFacts(seriesID: "series", occurrenceDate: day),
        ] {
            let stored = task(due: .allDay(day), facts: facts)
            let finding = try #require(StoredDateRepair.findings(in: [stored], now: now).first)
            #expect(finding.proposal == meant)
            #expect(StoredDateRepair.command(applying: [finding: meant], to: stored) == nil)
        }
    }

    @Test("A time sector and a rule's last day are reported without a proposal")
    func reportOnly() {
        let stored = task(
            due: .allDay(meant), sector: TimeSector(wireValue: "2569-W51"),
            facts: TaskServerFacts(recurrence: "every day until 2569-12-31"))
        let findings = StoredDateRepair.findings(in: [stored], now: now)
        #expect(findings.map(\.field) == [.sector, .repeatEnd])
        #expect(findings.map(\.stored) == ["2569-W51", "2569-12-31"])
        #expect(findings.allSatisfy { $0.candidates.isEmpty })
    }

    private struct TestFailure: Error {}
}
