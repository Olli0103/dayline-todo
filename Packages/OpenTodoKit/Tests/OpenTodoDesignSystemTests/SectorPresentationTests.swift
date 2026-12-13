import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoDesignSystem

/// Time sector texts (issue #188) against the fixed reference date: Wednesday 11 March
/// 2026, 11:00 in Berlin, ISO week 11. Upstream's naming (web/src/lib/sectorNames.ts
/// v1.17.0, `sectorLabel`): a relative word, else the period's own name, "From week 43"
/// when carried over.
@Suite("SectorPresentation")
struct SectorPresentationTests {
    static let now = Fixtures.referenceDate
    static let berlin = Fixtures.referenceCalendar
    static let english = Locale(identifier: "en_GB")
    static let german = Locale(identifier: "de_DE")

    static func sector(
        _ wire: String, _ locale: Locale = english, firstWeekday: Int? = 2, now: Date = now
    ) -> SectorPresentation? {
        TimeSector(wireValue: wire).flatMap {
            SectorPresentation(sector: $0, now: now, calendar: berlin, firstWeekday: firstWeekday, locale: locale)
        }
    }

    /// Date ranges differ between ICU versions in the spaces around the dash (none, thin
    /// or narrow no-break spaces): compared without them, "9–15 Mar".
    static func plain(_ text: String?) -> String? {
        text.map {
            $0.replacingOccurrences(of: "\u{2009}", with: " ").replacingOccurrences(of: "\u{202F}", with: " ")
                .replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: " – ", with: "–")
        }
    }

    @Test("A relative word when one fits, in English and German", arguments: [
        ("2026-W11", "This week", "Diese Woche"),
        ("2026-W12", "Next week", "Nächste Woche"),
        ("2026-03", "This month", "Dieser Monat"),
        ("2026-04", "Next month", "Nächster Monat"),
        ("2026-Q1", "This quarter", "Dieses Quartal"),
        ("2026-Q2", "Next quarter", "Nächstes Quartal"),
    ])
    func relativeWords(wire: String, english: String, german: String) throws {
        let presentation = try #require(Self.sector(wire))
        #expect(presentation.text == english)
        #expect(!presentation.isCarriedOver)
        #expect(presentation.relativeName != nil)
        #expect(Self.sector(wire, Self.german)?.text == german)
        #expect(presentation.symbolName == SectorPresentation.symbolName)
    }

    @Test("Otherwise the period's own name, with the year outside this one")
    func ownNames() {
        #expect(Self.sector("2026-W13")?.text == "Week 13")
        #expect(Self.sector("2026-W13", Self.german)?.text == "Woche 13")
        #expect(Self.sector("2027-W02")?.text == "Week 2, 2027")
        #expect(Self.sector("2027-W02", Self.german)?.text == "Woche 2, 2027")
        #expect(Self.sector("2026-06")?.text == "June")
        #expect(Self.sector("2026-06", Self.german)?.text == "Juni")
        #expect(Self.sector("2027-01")?.text == "January 2027")
        #expect(Self.sector("2027-01", Self.german)?.text == "Januar 2027")
        #expect(Self.sector("2026-Q3")?.text == "Q3 2026")
        #expect(Self.sector("2027-Q1")?.text == "Q1 2027")
        #expect(Self.sector("2026-W13")?.relativeName == nil)
    }

    @Test("Carried over: \"From week 10\", \"From February\", quietly")
    func carriedOver() throws {
        let week = try #require(Self.sector("2026-W10"))
        #expect(week.text == "From week 10")
        #expect(week.isCarriedOver)
        #expect(week.relativeName == nil)
        #expect(Self.sector("2026-W10", Self.german)?.text == "Aus Woche 10")
        #expect(Self.sector("2026-02")?.text == "From February")
        #expect(Self.sector("2026-02", Self.german)?.text == "Aus Februar")
        #expect(Self.sector("2025-Q4")?.text == "From Q4 2025")
        #expect(Self.sector("2025-12")?.text == "From December 2025")
        #expect(Self.sector("2025-W52")?.text == "From week 52")
    }

    @Test("VoiceOver: the name, the period's dates, and carried over")
    func accessibility() {
        #expect(
            Self.plain(Self.sector("2026-W11")?.accessibilityLabel) == "Time sector: This week, Week 11 (9–15 Mar)")
        #expect(Self.plain(Self.sector("2026-W13")?.accessibilityLabel) == "Time sector: Week 13 (23–29 Mar)")
        #expect(
            Self.plain(Self.sector("2026-W10")?.accessibilityLabel)
                == "Time sector: Week 10 (2–8 Mar), carried over")
        #expect(Self.plain(Self.sector("2026-04")?.accessibilityLabel) == "Time sector: Next month, April (1–30 Apr)")
        let quarter = Self.plain(Self.sector("2026-Q2")?.accessibilityLabel) ?? ""
        #expect(quarter.hasPrefix("Time sector: Next quarter, Q2 2026 (Apr") && quarter.hasSuffix("Jun)"))
        let german = Self.plain(Self.sector("2026-W10", Self.german)?.accessibilityLabel) ?? ""
        #expect(german.hasPrefix("Zeitabschnitt: Woche 10 (2.") && german.hasSuffix("März), übertragen"))
    }

    @Test("The account's first weekday moves This week: Sunday 15 March with Sunday weeks")
    func firstWeekday() {
        // Sunday 15 March 2026, 11:00 in Berlin.
        let sunday = Self.now.addingTimeInterval(4 * 86_400)
        #expect(Self.sector("2026-W11", now: sunday)?.text == "This week")
        #expect(Self.sector("2026-W12", now: sunday)?.text == "Next week")
        #expect(Self.sector("2026-W11", firstWeekday: 1, now: sunday)?.text == "From week 11")
        #expect(Self.sector("2026-W12", firstWeekday: 1, now: sunday)?.text == "This week")
        // `nil`: the calendar's own first weekday (Berlin's reference calendar).
        var sundayCalendar = Self.berlin
        sundayCalendar.firstWeekday = 1
        let presentation = SectorPresentation(
            sector: TimeSector(wireValue: "2026-W12")!, now: sunday, calendar: sundayCalendar, locale: Self.english)
        #expect(presentation?.text == "This week")
    }

    @Test("A value this client cannot read has no presentation")
    func unreadable() {
        #expect(Self.sector("2027-H1") == nil)
        #expect(Self.sector("someday") == nil)
    }

    @Test("Group headings in upstream's words")
    func groupNames() {
        let english = SectorPlan.Group.allCases.map { SectorPresentation.groupName($0, locale: Self.english) }
        #expect(english == [
            "Carried over", "This week", "Next week", "This month", "Next month", "This quarter", "Next quarter",
            "Later",
        ])
        let german = SectorPlan.Group.allCases.map { SectorPresentation.groupName($0, locale: Self.german) }
        #expect(german == [
            "Übertragen", "Diese Woche", "Nächste Woche", "Dieser Monat", "Nächster Monat", "Dieses Quartal",
            "Nächstes Quartal", "Später",
        ])
    }
}

/// The task row with a time sector (issue #188): in the due date's place, read in its
/// place by VoiceOver, never for a dated task, left out under a planned group that names it.
@Suite("TaskRowPresentation: time sectors")
struct TaskRowSectorTests {
    let now = Fixtures.referenceDate
    let calendar = Fixtures.referenceCalendar
    let locale = Locale(identifier: "en_GB")

    private func task(_ sector: String, due: Due? = nil, deadline: CalendarDay? = nil) -> TaskItem {
        TaskItem(
            id: "t", title: "Clear the garage", due: due, deadline: deadline, sector: TimeSector(wireValue: sector),
            createdAt: now, position: 0)
    }

    private func row(_ task: TaskItem, context: TaskRowContext = .standard) -> TaskRowPresentation {
        TaskRowPresentation(
            task: task, projectName: "Home", context: context, now: now, calendar: calendar, locale: locale,
            firstWeekday: 2)
    }

    @Test("Without a due date: the sector, read after the title, before the deadline")
    func undated() throws {
        let today = CalendarDay(now, in: calendar)
        let presentation = row(task("2026-W11", deadline: today.adding(days: 3)))
        let sector = try #require(presentation.sector)
        #expect(sector.text == "This week")
        #expect(presentation.showsSector && presentation.hasMetadata)
        #expect(
            SectorPresentationTests.plain(presentation.accessibilityLabel)
                == "Clear the garage, Time sector: This week, Week 11 (9–15 Mar), Deadline in 3 days, Project: Home")
    }

    @Test("A dated task shows its date, never its sector")
    func dated() {
        let today = CalendarDay(now, in: calendar)
        let presentation = row(task("2026-W11", due: .allDay(today.adding(days: 2))))
        #expect(presentation.sector == nil)
        #expect(presentation.due != nil)
        #expect(!presentation.accessibilityLabel.contains("Time sector"))
    }

    @Test("Carried over: never the overdue tone, nothing overdue to read")
    func carried() throws {
        let presentation = row(task("2025-Q4"))
        let sector = try #require(presentation.sector)
        #expect(sector.isCarriedOver && sector.text == "From Q4 2025")
        #expect(!presentation.accessibilityLabel.contains("Overdue"))
    }

    @Test("Under a planned group that names it, no text; VoiceOver still reads it")
    func plannedContext() {
        let thisWeek = row(task("2026-W11"), context: .planned(.thisWeek))
        #expect(!thisWeek.showsSector)
        #expect(thisWeek.accessibilityLabel.contains("Time sector: This week"))
        // A week under This month, and a carried-over sector, still say which.
        #expect(row(task("2026-W13"), context: .planned(.thisMonth)).showsSector)
        #expect(row(task("2026-W10"), context: .planned(.carriedOver)).showsSector)
        // Only the project left: the row still has metadata.
        #expect(thisWeek.hasMetadata)
        let bare = TaskRowPresentation(
            task: task("2026-W11"), projectName: nil, context: .planned(.thisWeek), now: now, calendar: calendar,
            locale: locale, firstWeekday: 2)
        #expect(!bare.hasMetadata)
    }

    @Test("An unreadable sector shows nothing")
    func unreadable() {
        let presentation = row(task("2027-H1"))
        #expect(presentation.sector == nil)
    }
}
