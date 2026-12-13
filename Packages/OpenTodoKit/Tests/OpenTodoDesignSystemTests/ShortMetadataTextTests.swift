import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoDesignSystem

/// The short forms a task row shows when the full due or deadline text doesn't fit on
/// one line (issue #187: iPhone Duo's 466 pt cover display, large text). Against the
/// fixed reference date: Wednesday 11 March 2026, 11:00 in Berlin.
@Suite("Short metadata texts")
struct ShortMetadataTextTests {
    static let now = Fixtures.referenceDate
    static let berlin = Fixtures.referenceCalendar
    static let today = CalendarDay(now, in: berlin)
    static let english = Locale(identifier: "en_GB")
    static let german = Locale(identifier: "de_DE")

    static func due(_ due: Due, _ locale: Locale = english, completed: Bool = false) -> DuePresentation {
        DuePresentation(due: due, now: now, calendar: berlin, locale: locale, isCompleted: completed)
    }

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

    @Test("A weekday is abbreviated, with its time kept")
    func weekday() {
        // 12 March is tomorrow; 13 March 2026 is a Friday, 14 March a Saturday.
        let saturday = Self.due(.allDay(Self.today.adding(days: 3)))
        #expect(saturday.text == "Saturday")
        #expect(saturday.shortText == "Sat")
        // "Sa." on Apple platforms, "Sa" with Linux's ICU data.
        let german = Self.due(.allDay(Self.today.adding(days: 3)), Self.german).shortText ?? ""
        #expect(german.hasPrefix("Sa") && german.count <= 3)
        let timed = Self.due(.floating(Self.today.adding(days: 3), hour: 7))
        #expect(timed.text == "Saturday, 07:00")
        #expect(timed.shortText == "Sat, 07:00")
        #expect(timed.shortDisplayText == "Sat, 07:00")
    }

    @Test("A date leaves out the weekday, and keeps the year when it differs")
    func date() throws {
        let later = Self.due(.allDay(Self.today.adding(days: 40)))  // Mon 20 Apr 2026
        let short = try #require(later.shortText)
        #expect(short.contains("20") && short.contains("Apr") && !short.contains("Mon"))
        #expect(short.count < later.text.count)
        let german = try #require(Self.due(.allDay(Self.today.adding(days: 40)), Self.german).shortText)
        #expect(german.contains("20") && german.contains("Apr") && !german.contains("Mo"))
        let nextYear = try #require(Self.due(.allDay(Self.today.adding(days: 300))).shortText)  // 5 Jan 2027
        #expect(nextYear.contains("2027") && nextYear.contains("Jan"))
    }

    @Test("Overdue stays in words")
    func overdue() {
        let yesterday = Self.due(.allDay(Self.today.adding(days: -1)))
        #expect(yesterday.shortText == "1 day overdue")
        #expect(Self.due(.allDay(Self.today.adding(days: -1)), Self.german).shortText == "1 Tag überfällig")
        #expect(Self.due(.floating(Self.today.adding(days: -3), hour: 9)).shortText == "3 days overdue")
        #expect(Self.due(.allDay(Self.today.adding(days: -3)), Self.german).shortText == "3 Tage überfällig")
        // VoiceOver keeps the full text.
        #expect(yesterday.accessibilityLabel == "Overdue since yesterday")
    }

    @Test("Today, tomorrow, yesterday and a time alone have no shorter form")
    func noShortForm() {
        #expect(Self.due(.allDay(Self.today)).shortText == nil)
        #expect(Self.due(.floating(Self.today, hour: 18)).shortText == nil)
        #expect(Self.due(.allDay(Self.today.adding(days: 1))).shortText == nil)
        #expect(Self.due(.allDay(Self.today.adding(days: -1)), completed: true).shortText == nil)
        let inToday = DuePresentation(
            due: .floating(Self.today, hour: 18), now: Self.now, calendar: Self.berlin, locale: Self.english,
            omittingDay: Self.today)
        #expect(inToday.text == "18:00")
        #expect(inToday.shortText == nil)
        #expect(inToday.shortDisplayText == nil)
    }

    @Test("The time zone hint stays in the short form")
    func timeZoneHint() throws {
        let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
        // In three days 06:00 in Tokyo is the day before 22:00 in Berlin: Friday.
        let due = Self.due(.zoned(Self.today.adding(days: 3), hour: 6, timeZone: tokyo))
        let hint = try #require(due.timeZoneHint)
        #expect(due.text == "Friday, 22:00")
        #expect(due.shortDisplayText == "Fri, 22:00 · \(hint)")
    }

    @Test("A deadline's short form leaves out the word Deadline")
    func deadline() {
        #expect(Self.deadline(0).shortText == "Today")
        #expect(Self.deadline(1, Self.german).shortText == "Morgen")
        #expect(Self.deadline(3).shortText == "In 3 days")
        #expect(Self.deadline(3, Self.german).shortText == "In 3 Tagen")
        #expect(Self.deadline(-1).shortText == "Passed yesterday")
        #expect(Self.deadline(-1, Self.german).shortText == "Gestern verpasst")
        #expect(Self.deadline(-3).shortText == "Passed 3 days ago")
        #expect(Self.deadline(-3, Self.german).shortText == "Vor 3 Tagen verpasst")
        // A done task's deadline is never called passed, also in the short form.
        #expect(Self.deadline(-1, completed: true).shortText == "Yesterday")
        let later = Self.deadline(10).shortText ?? ""  // Sat 21 Mar
        #expect(later.contains("21") && later.contains("Mar") && !later.contains("Deadline"))
        // VoiceOver keeps the full text.
        #expect(Self.deadline(-1).accessibilityLabel == "Deadline passed yesterday")
    }

    @Test("Just Deadline, under its own Upcoming day, has no shorter form")
    func omittedDeadline() {
        let onItsDay = Self.deadline(4, omittingDay: Self.today.adding(days: 4))
        #expect(onItsDay.text == "Deadline")
        #expect(onItsDay.shortText == nil)
    }

    @Test("Every short form is shorter than the full text", arguments: [english, german])
    func alwaysShorter(_ locale: Locale) {
        for offset in -10...400 {
            let day = Self.today.adding(days: offset)
            for due in [Due.allDay(day), .floating(day, hour: 9, minute: 30)] {
                let presentation = Self.due(due, locale)
                if let short = presentation.shortText {
                    #expect(short.count < presentation.text.count, "\(due)")
                }
            }
            let deadline = Self.deadline(offset, locale)
            if let short = deadline.shortText {
                #expect(short.count < deadline.text.count, "\(offset)")
            }
        }
    }

    // MARK: Which form wraps (issue #225)

    @Test("The full text first, then the short form; the short form wraps")
    func itemTextOrder() {
        let item = MetadataItemText(full: "Overdue since yesterday", short: "1 day overdue")
        #expect(item.oneLineTexts == ["Overdue since yesterday", "1 day overdue"])
        #expect(item.wrappingText == "1 day overdue")
    }

    @Test("Without a short form the full text wraps")
    func itemTextWithoutShortForm() {
        let project = MetadataItemText(full: "Household paperwork and garden", short: nil)
        #expect(project.oneLineTexts == ["Household paperwork and garden"])
        #expect(project.wrappingText == "Household paperwork and garden")
        // A short form that is empty or not shorter counts as none.
        #expect(MetadataItemText(full: "Today", short: "").short == nil)
        #expect(MetadataItemText(full: "Today", short: "Today").short == nil)
        #expect(MetadataItemText(full: "Today", short: "Heute!").wrappingText == "Today")
    }

    @Test("An overdue due wraps its short form, and VoiceOver keeps the full text")
    func overdueWraps() {
        let english = Self.due(.allDay(Self.today.adding(days: -1))).metadataText
        #expect(english.full == "Overdue since yesterday")
        #expect(english.wrappingText == "1 day overdue")
        let german = Self.due(.allDay(Self.today.adding(days: -1)), Self.german)
        #expect(german.metadataText.full == "Seit gestern überfällig")
        #expect(german.metadataText.wrappingText == "1 Tag überfällig")
        #expect(german.accessibilityLabel == "Seit gestern überfällig")
        let week = Self.due(.allDay(Self.today.adding(days: -7)), Self.german)
        #expect(week.metadataText.wrappingText == "7 Tage überfällig")
    }

    @Test("A passed deadline wraps its short form, and VoiceOver keeps the full text")
    func passedDeadlineWraps() {
        let english = Self.deadline(-1).metadataText
        #expect(english.oneLineTexts == ["Deadline passed yesterday", "Passed yesterday"])
        #expect(english.wrappingText == "Passed yesterday")
        let german = Self.deadline(-1, Self.german)
        #expect(german.metadataText.oneLineTexts == ["Deadline gestern verstrichen", "Gestern verpasst"])
        #expect(german.metadataText.wrappingText == "Gestern verpasst")
        #expect(german.accessibilityLabel == "Deadline gestern verstrichen")
        #expect(Self.deadline(-3, Self.german).metadataText.wrappingText == "Vor 3 Tagen verpasst")
    }

    @Test("A due without a short form wraps its full text, time zone hint included")
    func fullTextWraps() throws {
        #expect(Self.due(.floating(Self.today, hour: 18)).metadataText.wrappingText == "Today, 18:00")
        let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let zoned = Self.due(.zoned(Self.today.adding(days: 3), hour: 6, timeZone: tokyo))
        let hint = try #require(zoned.timeZoneHint)
        #expect(zoned.metadataText.full == "Friday, 22:00 · \(hint)")
        #expect(zoned.metadataText.wrappingText == "Fri, 22:00 · \(hint)")
    }

    /// At the largest text size a 390 pt row's metadata column holds "überfällig" in
    /// semibold, but not "verstrichen", which broke into "verstri-chen" (the taskRowGerman
    /// AX5 snapshots). Letters are only a proxy for width; the snapshots are the check.
    @Test("No word that wraps is longer than überfällig", arguments: [english, german])
    func wrappingWordsAreShort(_ locale: Locale) {
        var texts: [String] = []
        for offset in -10...400 {
            let day = Self.today.adding(days: offset)
            for completed in [false, true] {
                for due in [Due.allDay(day), .floating(day, hour: 9, minute: 30)] {
                    texts.append(Self.due(due, locale, completed: completed).metadataText.wrappingText)
                }
                texts.append(Self.deadline(offset, locale, completed: completed).metadataText.wrappingText)
            }
        }
        let limit = "überfällig".count
        for text in texts {
            let words = text.split(whereSeparator: { $0 == " " || $0 == "\u{00A0}" || $0 == "\u{202F}" })
            for word in words {
                #expect(word.count <= limit, "\(word) in \(text)")
            }
        }
    }
}
