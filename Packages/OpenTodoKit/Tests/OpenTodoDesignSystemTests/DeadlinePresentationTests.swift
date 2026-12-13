import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoDesignSystem

/// Deadline texts against the fixed reference date: Wednesday 11 March 2026, 11:00 in
/// Berlin (docs/ux-concept.md §3.2 and §4.4, issue #117).
@Suite("DeadlinePresentation")
struct DeadlinePresentationTests {
    static let now = Fixtures.referenceDate
    static let berlin = Fixtures.referenceCalendar
    static let today = CalendarDay(now, in: berlin)
    static let english = Locale(identifier: "en_GB")
    static let german = Locale(identifier: "de_DE")

    static func deadline(
        _ offset: Int,
        _ locale: Locale = english,
        completed: Bool = false,
        omittingDay: CalendarDay? = nil
    ) -> DeadlinePresentation {
        DeadlinePresentation(
            deadline: today.adding(days: offset), now: now, calendar: berlin, locale: locale,
            isCompleted: completed, omittingDay: omittingDay)
    }

    @Test("Today and tomorrow: orange, in words")
    func soon() {
        let today = Self.deadline(0)
        #expect(today.text == "Deadline today")
        #expect(today.tone == .soon)
        #expect(today.symbolName == "flag.checkered")
        #expect(Self.deadline(0, Self.german).text == "Deadline heute")
        #expect(Self.deadline(1).text == "Deadline tomorrow")
        #expect(Self.deadline(1).tone == .soon)
        #expect(Self.deadline(1, Self.german).text == "Deadline morgen")
    }

    @Test("Within the week: in days; later: the date")
    func later() {
        #expect(Self.deadline(3).text == "Deadline in 3 days")
        #expect(Self.deadline(3).tone == .neutral)
        #expect(Self.deadline(6, Self.german).text == "Deadline in 6 Tagen")
        // 21 March 2026 is a Saturday; the year only when it differs.
        let date = Self.deadline(10).text
        #expect(date.hasPrefix("Deadline ") && date.contains("21") && date.contains("Mar") && !date.contains("2026"))
        let german = Self.deadline(10, Self.german).text
        #expect(german.hasPrefix("Deadline ") && german.contains("21") && german.contains("März"))
        #expect(Self.deadline(300).text.contains("2027"))
        #expect(Self.deadline(10).tone == .neutral)
    }

    @Test("Passed: said in words, with the overdue colour")
    func passed() {
        let yesterday = Self.deadline(-1)
        #expect(yesterday.text == "Deadline passed yesterday")
        #expect(yesterday.tone == .passed)
        #expect(yesterday.isPassed)
        #expect(Self.deadline(-1, Self.german).text == "Deadline gestern verstrichen")
        #expect(Self.deadline(-4).text == "Deadline passed 4 days ago")
        #expect(Self.deadline(-4, Self.german).text == "Deadline vor 4 Tagen verstrichen")
        #expect(Self.deadline(-4).daysFromToday == -4)
    }

    @Test("A done task's deadline never passes and is never tinted")
    func completed() {
        let yesterday = Self.deadline(-1, completed: true)
        #expect(yesterday.text == "Deadline yesterday")
        #expect(yesterday.tone == .neutral)
        #expect(Self.deadline(-1, Self.german, completed: true).text == "Deadline gestern")
        let earlier = Self.deadline(-4, completed: true)
        #expect(earlier.text.hasPrefix("Deadline ") && earlier.text.contains("7") && !earlier.text.contains("passed"))
        #expect(Self.deadline(0, completed: true).tone == .neutral)
        #expect(Self.deadline(0, completed: true).text == "Deadline today")
    }

    @Test("Under its own day's heading only \"Deadline\"; VoiceOver keeps the day")
    func omittedDay() {
        let day = Self.today.adding(days: 4)
        let row = Self.deadline(4, omittingDay: day)
        #expect(row.text == "Deadline")
        #expect(row.accessibilityLabel == "Deadline in 4 days")
        #expect(Self.deadline(4, Self.german, omittingDay: day).text == "Deadline")
        // Another day's heading keeps the day.
        #expect(Self.deadline(4, omittingDay: day.adding(days: -1)).text == "Deadline in 4 days")
        // A passed deadline always says so (a heading around midnight).
        #expect(Self.deadline(-1, omittingDay: Self.today.adding(days: -1)).text == "Deadline passed yesterday")
    }

    @Test("Given today's day: the same texts as from now, short forms in sentence case (D-6)")
    func fromToday() {
        for offset in [-3, -1, 0, 1, 3, 10] {
            for locale in [Self.english, Self.german] {
                let fromDay = DeadlinePresentation(
                    deadline: Self.today.adding(days: offset), today: Self.today, calendar: Self.berlin,
                    locale: locale)
                #expect(fromDay == Self.deadline(offset, locale))
            }
        }
        // The task detail's chip shows the short form after "Deadline ·": one source for
        // the row and the detail, no "Passed, Yesterday".
        let passed = DeadlinePresentation(
            deadline: Self.today.adding(days: -1), today: Self.today, calendar: Self.berlin, locale: Self.english)
        #expect(passed.shortText == "Passed yesterday")
        let soon = DeadlinePresentation(
            deadline: Self.today.adding(days: 3), today: Self.today, calendar: Self.berlin, locale: Self.english)
        #expect(soon.shortText == "In 3 days")
    }
}

/// The deadline on the task row (issue #117): after the due date, on the metadata line
/// and for VoiceOver.
@Suite("TaskRow deadline")
struct TaskRowDeadlineTests {
    static func task(_ key: Fixtures.SampleTask, _ language: FixtureLanguage = .english) -> TaskItem {
        TaskRowPresentationTests.task(key, language)
    }

    static let today = CalendarDay(Fixtures.referenceDate, in: Fixtures.referenceCalendar)

    @Test("Order: title, due, deadline, project")
    func readingOrder() {
        let task = Self.task(.cancelMembership)
        let row = TaskRowPresentationTests.row(task, project: "Home")
        #expect(row.deadline?.text == "Deadline passed yesterday")
        #expect(row.accessibilityLabel == task.title + ", Due: Friday, Deadline passed yesterday, Project: Home")
        let german = Self.task(.cancelMembership, .german)
        let germanRow = TaskRowPresentationTests.row(
            german, project: "Zuhause", locale: TaskRowPresentationTests.german)
        let expected = ", Fällig: Freitag, Deadline gestern verstrichen, Projekt: Zuhause"
        #expect(germanRow.accessibilityLabel == german.title + expected)
    }

    @Test("A deadline alone is metadata")
    func deadlineOnly() {
        let row = TaskRowPresentationTests.row(Self.task(.printPhotos), project: nil)
        #expect(row.due == nil)
        #expect(row.hasMetadata)
        #expect(row.deadline?.text == "Deadline in 4 days")
        #expect(TaskRowPresentationTests.row(Self.task(.buyMilk), project: nil).deadline == nil)
    }

    @Test("Upcoming: a deadline-only task under its deadline day still says Deadline")
    func upcoming() {
        let task = Self.task(.printPhotos)
        let row = TaskRowPresentationTests.row(task, project: nil, context: .upcoming(Self.today.adding(days: 4)))
        #expect(row.deadline?.text == "Deadline")
        #expect(row.accessibilityLabel == task.title + ", Deadline in 4 days")
    }

    @Test("Today keeps the day: its Overdue and This Evening groups don't name it")
    func today() {
        let row = TaskRowPresentationTests.row(Self.task(.returnContract), project: "Work", context: .today)
        #expect(row.deadline?.text == "Deadline today")
        #expect(row.deadline?.tone == .soon)
    }

    @Test("German yesterday keeps its word on one line in the AX deadline chip")
    func germanDeadlineChip() throws {
        let locale = Locale(identifier: "de_DE")
        let today = try #require(CalendarDay("2026-03-11"))
        let deadline = DeadlinePresentation(
            deadline: today.adding(days: -1), today: today, calendar: Fixtures.referenceCalendar, locale: locale)
        #expect(deadline.chipText(locale: locale, accessibilitySize: true) == "Gestern\nverpasst")
        #expect(deadline.chipText(locale: locale, accessibilitySize: false) == "Gestern verpasst")
        #expect(!deadline.accessibilityLabel.contains("\n"))
    }

    @Test("A passed deadline uses the short date only under the Overdue heading")
    func overdueGroupDeadline() throws {
        let today = try #require(CalendarDay("2026-03-11"))
        let due = today.adding(days: -3)
        let deadline = DeadlinePresentation(
            deadline: due, today: today, calendar: Fixtures.referenceCalendar,
            locale: Locale(identifier: "en_GB"), underOverdueHeading: true)
        #expect(deadline.metadataText.full == "3 days ago")
        #expect(deadline.metadataText.short == nil)
        #expect(deadline.symbolName == "flag.checkered")
        #expect(deadline.accessibilityLabel == "Deadline passed 3 days ago")
    }

}
