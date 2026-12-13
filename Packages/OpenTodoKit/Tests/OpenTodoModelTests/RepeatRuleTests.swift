import Foundation
import Testing
@testable import OpenTodoModel

/// Issue #312: reading and writing repeat rules (``RepeatRule``). The cases are the
/// examples of upstream docs/recurrence.md and docs/repeat-rules.md v1.15.0 ("Every example
/// on this page is one of those vectors"). The shared vectors themselves
/// (web/src/lib/recurrence.vectors.json) are not copied, upstream is AGPL (docs/design.md);
/// the implementation was checked against all their `parse`, `first` and `compatible`
/// entries once (153 checks), see the pull request of issue #312.
@Suite("Repeat rules")
struct RepeatRuleTests {
    private func day(_ text: String) -> CalendarDay { CalendarDay(text)! }

    @Test(
        "Every documented rule reads and is stored in its canonical form",
        arguments: [
            ("every day", "every day"), ("every 3 days", "every 3 days"), ("every week", "every week"),
            ("every 2 weeks", "every 2 weeks"), ("every 2 weeks on saturday", "every 2 weeks on saturday"),
            ("every 3 weeks on mon, fri", "every 3 weeks on monday, friday"),
            ("every week on tuesday", "every tuesday"), ("every weekday", "every weekday"),
            ("every month", "every month"), ("every 6 months", "every 6 months"), ("every year", "every year"),
            ("every 2 years", "every 2 years"), ("every monday", "every monday"),
            ("every mon, wed, fri", "every monday, wednesday, friday"),
            ("every tuesday and thursday", "every tuesday, thursday"), ("every 1st", "every 1st"),
            ("every 2nd", "every 2nd"), ("every 15th", "every 15th"),
            ("every 31st", "every 31st"), ("every last day", "every last day"),
            ("every first weekday", "every 1st weekday"), ("every 2nd weekday", "every 2nd weekday"),
            ("every last weekday", "every last weekday"), ("every 2nd tuesday", "every 2nd tuesday"),
            ("every first monday", "every 1st monday"), ("every last friday", "every last friday"),
            ("every last sunday of march", "every last sunday of march"),
            ("every 4th thursday of november", "every 4th thursday of november"),
            ("every 2nd monday in oct", "every 2nd monday of october"),
            ("every 3 days after completion", "every 3 days after completion"),
            ("every week after completion", "every week after completion"),
            ("every day until 2026-12-31", "every day until 2026-12-31"),
            ("every weekday for 10 times", "every weekday for 10 times"),
            ("Every  2nd  Tuesday", "every 2nd tuesday"),
        ])
    func canonical(input: String, stored: String) {
        #expect(RepeatRule.canonical(input) == stored)
    }

    @Test(
        "What is not a rule",
        arguments: [
            "", "daily", "every", "every mon mon", "every 5th monday", "every 1000 days",
            "every 0 days", "every monday after completion", "every day until tomorrow", "every day for 0 times",
            "every day until 2026-12-31 for 3 times", "every 2 weeks on", "every mon and", "every 22th",
            String(repeating: "every day ", count: 21),
        ])
    func notARule(input: String) {
        #expect(RepeatRule.parse(input) == nil)
    }

    @Test("A rule without a due date gives the task the first matching date from today on")
    func firstOccurrence() throws {
        // Documented: "for every 2 weeks on saturday, the next Saturday, which then sets the
        // rhythm"; March 2026 starts on a Sunday, so the 1st weekday is Monday 2 March and
        // the 2nd is Tuesday 3 March.
        let cases: [(String, String, String)] = [
            ("every day", "2026-10-10", "2026-10-10"),
            ("every 3 days after completion", "2026-10-10", "2026-10-10"),
            ("every weekday", "2026-10-10", "2026-10-12"),
            ("every 2 weeks on saturday", "2026-11-04", "2026-11-07"),
            ("every 1st weekday", "2026-03-01", "2026-03-02"),
            ("every 2nd weekday", "2026-03-01", "2026-03-03"),
            ("every 31st", "2026-11-01", "2026-11-30"),
            ("every last day", "2026-10-10", "2026-10-31"),
            ("every last sunday of march", "2026-11-13", "2027-03-28"),
            ("every 2nd tuesday", "2026-10-14", "2026-11-10"),
        ]
        for (text, from, expected) in cases {
            let rule = try #require(RepeatRule.parse(text))
            #expect(rule.firstOccurrence(onOrAfter: day(from)) == day(expected), "\(text) from \(from)")
        }
    }

    @Test("Rules older devices read: one weekday every N weeks on a task due that weekday is stored as the interval")
    func storedForOlderDevices() throws {
        let rule = try #require(RepeatRule.parse("every 2 weeks on saturday"))
        #expect(rule.stored(due: day("2026-11-07")) == "every 2 weeks", "due on a Saturday")
        #expect(rule.stored(due: day("2026-11-04")) == "every 2 weeks on saturday", "due on a Wednesday")
        #expect(rule.stored(due: nil) == "every 2 weeks on saturday")
        let two = try #require(RepeatRule.parse("every 3 weeks on mon, fri"))
        #expect(two.stored(due: day("2026-11-02")) == "every 3 weeks on monday, friday")
        let ends = try #require(RepeatRule.parse("every 2 weeks on saturday until 2027-06-30"))
        #expect(ends.stored(due: day("2026-11-07")) == "every 2 weeks until 2027-06-30")
    }

    @Test("Day numbers and ISO weekdays")
    func dayNumbers() {
        #expect(CalendarDay(year: 1970, month: 1, day: 1).dayNumber == 0)
        #expect(CalendarDay(dayNumber: 20_797) == CalendarDay(year: 2026, month: 12, day: 10))
        #expect(CalendarDay(year: 2026, month: 12, day: 10).isoWeekday == 4)
        #expect(CalendarDay(year: 2026, month: 12, day: 13).isoWeekday == 7)
        #expect(CalendarDay(year: 2028, month: 2, day: 29).adding(days: 1) == CalendarDay(dayNumber: CalendarDay(year: 2028, month: 2, day: 29).dayNumber + 1))
    }
}

/// Issue #312: ``Command/setRepeat(_:to:today:id:)``, the write of upstream's
/// `planRecurrence` (web/src/lib/ops.ts v1.15.0).
@Suite("Setting a repeat rule")
struct SetRepeatCommandTests {
    let today = CalendarDay(year: 2026, month: 12, day: 10)

    private func task(due: Due? = nil, rule: String? = nil) -> TaskItem {
        TaskItem(
            id: TaskID("t"), title: "Task", due: due, createdAt: Date(timeIntervalSince1970: 0),
            serverFacts: TaskServerFacts(recurrence: rule))
    }

    @Test("An undated task gets the rule and its first date")
    func undated() throws {
        let command = try #require(Command.setRepeat(task(), to: RepeatRule.parse("every monday"), today: today))
        guard case let .update(_, _, changes) = command else { Issue.record("an update"); return }
        #expect(changes.recurrence?.new == "every monday")
        #expect(changes.due?.new == .allDay(CalendarDay(year: 2026, month: 12, day: 14)))
    }

    @Test("A dated task keeps its date; one weekday every N weeks on that weekday is stored as the interval")
    func dated() throws {
        let due = Due.allDay(today)
        let command = try #require(
            Command.setRepeat(task(due: due), to: RepeatRule.parse("every 2 weeks on thursday"), today: today))
        guard case let .update(_, _, changes) = command else { Issue.record("an update"); return }
        #expect(changes.recurrence?.new == "every 2 weeks")
        #expect(changes.due == nil)
    }

    @Test("Stopping writes only the rule; the same rule again writes nothing")
    func stop() throws {
        let series = task(due: .allDay(today), rule: "every day")
        let command = try #require(Command.setRepeat(series, to: nil, today: today))
        guard case let .update(_, _, changes) = command else { Issue.record("an update"); return }
        #expect(changes.recurrence == FieldChange(old: "every day", new: nil))
        #expect(changes.due == nil)
        #expect(Command.setRepeat(series, to: RepeatRule.parse("Every  Day"), today: today) == nil)
        #expect(Command.setRepeat(task(due: .allDay(today)), to: nil, today: today) == nil)
    }
}
