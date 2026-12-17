import Foundation
import Testing
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel

/// The When picker's choices (WP-37b, issue #86): the days they mean, which ones are
/// offered, the fields each writes, and what VoiceOver reads.
@Suite("When planner")
struct WhenPlannerTests {
    // MARK: - Days

    @Test("Today, Tomorrow, Weekend and Next Week on a Monday in Germany")
    func daysOnMonday() {
        let planner = planner(on: 7, locale: "de_DE")  // Monday 7 December 2026
        #expect(planner.day(for: .today) == day(7))
        #expect(planner.day(for: .thisEvening) == day(7))
        #expect(planner.day(for: .tomorrow) == day(8))
        #expect(planner.day(for: .weekend) == day(12), "Saturday")
        #expect(planner.day(for: .nextWeek) == day(14), "On the first day of a week, Next Week is a week later")
        #expect(planner.day(for: .someday) == nil)
        #expect(planner.day(for: .noDate) == nil)
        #expect(planner.day(for: .date(day(24))) == day(24))
    }

    @Test("Next Week starts on the calendar's first weekday, or the account's week start")
    func nextWeekFollowsWeekStart() {
        // "the first day of next week (Monday unless you start your week on Sunday or
        // Saturday)" (upstream docs/quick-add.md v1.15.0).
        #expect(planner(on: 9, locale: "de_DE").day(for: .nextWeek) == day(14), "Monday in Germany")
        #expect(planner(on: 9, locale: "en_US").day(for: .nextWeek) == day(13), "Sunday in the US")
        #expect(planner(on: 9, locale: "en_US", weekStart: .monday).day(for: .nextWeek) == day(14))
        #expect(planner(on: 9, locale: "de_DE", weekStart: .saturday).day(for: .nextWeek) == day(12))
        #expect(planner(on: 9, locale: "de_DE", weekStart: .sunday).day(for: .nextWeek) == day(13))
        #expect(planner(on: 13, locale: "en_US").day(for: .nextWeek) == day(20), "Sunday → the Sunday after")
    }

    @Test("user_prefs.week_start values; unknown ones mean the system's")
    func weekStartWireValues() {
        #expect(WhenWeekStart(wireValue: "mon") == .monday)
        #expect(WhenWeekStart(wireValue: "sun") == .sunday)
        #expect(WhenWeekStart(wireValue: "sat") == .saturday)
        #expect(WhenWeekStart(wireValue: "system") == .system)
        #expect(WhenWeekStart(wireValue: "fri") == .system)
        #expect(WhenWeekStart(wireValue: "") == .system)
    }

    @Test("Weekend is the next Saturday by default, whatever the device's weekend")
    func weekendIsSaturdayByDefault() {
        // Owner decision (2026-12-07): Saturday unless the user chooses another day.
        #expect(WhenWeekendDay.default == .saturday)
        #expect(planner(on: 7, locale: "de_DE").weekend == .saturday)
        #expect(planner(on: 11, locale: "de_DE").day(for: .weekend) == day(12), "Friday → tomorrow")
        #expect(planner(on: 12, locale: "de_DE").day(for: .weekend) == day(12), "Saturday → today (issue #406)")
        #expect(planner(on: 13, locale: "de_DE").day(for: .weekend) == day(19), "Sunday → the next Saturday")
        // Saudi Arabia's weekend starts on Friday; Weekend is still Saturday.
        #expect(planner(on: 7, locale: "ar_SA").day(for: .weekend) == day(12))
        #expect(planner(on: 7, locale: "en_US").day(for: .weekend) == day(12))
    }

    @Test("A chosen weekend day: Friday or Sunday")
    func chosenWeekendDay() {
        // Monday 7 December 2026.
        #expect(planner(on: 7, locale: "de_DE", weekend: .friday).day(for: .weekend) == day(11))
        #expect(planner(on: 7, locale: "de_DE", weekend: .sunday).day(for: .weekend) == day(13))
        // On the chosen day itself, today (issue #406).
        #expect(planner(on: 11, locale: "de_DE", weekend: .friday).day(for: .weekend) == day(11))
        #expect(planner(on: 13, locale: "en_US", weekend: .sunday).day(for: .weekend) == day(13))
        // Saturday after a Friday weekend day: the next Friday.
        #expect(planner(on: 12, locale: "de_DE", weekend: .friday).day(for: .weekend) == day(18))
        // Across the year's end: Thursday 31 December → Sunday 3 January.
        let newYear = planner(on: 31, locale: "de_DE", weekend: .sunday).day(for: .weekend)
        #expect(newYear == day(3, year: 2027, month: 1))
    }

    @Test("A chosen weekend day still leaves out Weekend when an earlier choice names its day")
    func chosenWeekendDayIsNotADuplicate() {
        // Thursday with Friday: Weekend is Tomorrow.
        let thursday = planner(on: 10, locale: "de_DE", weekend: .friday).options().map(\.choice)
        #expect(thursday == [.today, .thisEvening, .tomorrow, .nextWeek, .someday])
        // Saturday with Sunday: Weekend is Tomorrow; Next Week (Monday) stays.
        let saturday = planner(on: 12, locale: "de_DE", weekend: .sunday).options().map(\.choice)
        #expect(saturday == [.today, .thisEvening, .tomorrow, .nextWeek, .someday])
        // Friday with Monday, a week starting on Monday: Weekend names Next Week's day
        // (Monday 14th), so the later Next Week is left out.
        let friday = planner(on: 11, locale: "de_DE", weekend: .monday).options().map(\.choice)
        #expect(friday == [.today, .thisEvening, .tomorrow, .weekend, .someday])
        // Monday with Sunday: all four days differ.
        let monday = planner(on: 7, locale: "de_DE", weekend: .sunday).options().map(\.choice)
        #expect(monday == [.today, .thisEvening, .tomorrow, .weekend, .nextWeek, .someday])
    }

    @Test("On the weekend day itself Today is the one choice for it; a day later Weekend is back")
    func weekendOnTheWeekendDayIsToday() {
        // Saturday 12 December 2026 with the default: no Weekend a week later (issue #406).
        let saturday = planner(on: 12, locale: "de_DE")
        #expect(saturday.options().map(\.choice) == [.today, .thisEvening, .tomorrow, .nextWeek, .someday])
        #expect(saturday.options().first?.day == day(12))
        // Sunday: Weekend is the coming Saturday.
        let sunday = planner(on: 13, locale: "de_DE").options()
        #expect(sunday.map(\.choice) == [.today, .thisEvening, .tomorrow, .weekend, .someday])
        #expect(sunday.first { $0.choice == .weekend }?.day == day(19))
        // Sunday as the chosen day, on a Sunday (issue #388): Today names it.
        let chosen = planner(on: 13, locale: "de_DE", weekend: .sunday).options().map(\.choice)
        #expect(chosen == [.today, .thisEvening, .tomorrow, .someday])
        // Before the day start it is still Saturday, so Weekend is still today.
        var early = planner(on: 13, locale: "de_DE")
        early.now = early.calendar.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 2))!
        early.dayStartMinutes = 240
        #expect(early.day(for: .weekend) == day(12))
        #expect(early.options().map(\.choice) == [.today, .thisEvening, .tomorrow, .nextWeek, .someday])
    }

    @Test("The weekend day preference: Saturday until set, then the stored day")
    func weekendDayPreference() throws {
        let suite = "WhenPlannerTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = WhenPreferences(defaults: defaults)

        #expect(WhenPreferences.weekendDayKey == "when.weekendDay")
        #expect(preferences.weekendDay == .saturday, "Saturday until the user chooses")

        preferences.weekendDay = .friday
        #expect(defaults.integer(forKey: WhenPreferences.weekendDayKey) == 6, "Calendar's weekday number")
        #expect(WhenPreferences(defaults: defaults).weekendDay == .friday)

        preferences.weekendDay = .sunday
        #expect(preferences.weekendDay == .sunday)

        defaults.set(42, forKey: WhenPreferences.weekendDayKey)
        #expect(preferences.weekendDay == .saturday, "An unknown value reads as Saturday")
    }

    @Test("Never two choices for one day; This Evening stays")
    func duplicatesAreLeftOut() {
        let monday = planner(on: 7, locale: "de_DE").options().map(\.choice)
        #expect(monday == [.today, .thisEvening, .tomorrow, .weekend, .nextWeek, .someday])

        // Friday: the weekend starts tomorrow.
        let friday = planner(on: 11, locale: "de_DE").options()
        #expect(friday.map(\.choice) == [.today, .thisEvening, .tomorrow, .nextWeek, .someday])
        #expect(friday.first { $0.choice == .tomorrow }?.day == day(12))

        // Sunday in Germany: next week starts tomorrow.
        let sunday = planner(on: 13, locale: "de_DE").options().map(\.choice)
        #expect(sunday == [.today, .thisEvening, .tomorrow, .weekend, .someday])
    }

    @Test("Tomorrow is always the third quick choice, right below Today")
    func tomorrowIsBelowToday() {
        for date in 6...19 {
            for locale in ["de_DE", "en_US"] {
                let options = planner(on: date, locale: locale).options()
                #expect(options.firstIndex { $0.choice == .tomorrow } == 2, "\(locale), \(date) December")
            }
        }
    }

    // MARK: - Edits

    @Test("Today and This Evening switch the evening flag; other days keep it and the time")
    func datedChoices() {
        let planner = planner(on: 7, locale: "de_DE")
        let evening = task(due: .floating(day(4), hour: 19), evening: true)

        let today = planner.edited(evening, choice: .today)
        #expect(today.due == .floating(day(7), hour: 19), "The time is kept")
        #expect(!today.evening)

        let thisEvening = planner.edited(task(due: .allDay(day(4))), choice: .thisEvening)
        #expect(thisEvening.due == .allDay(day(7)))
        #expect(thisEvening.evening)

        let tomorrow = planner.edited(evening, choice: .tomorrow)
        #expect(tomorrow.due == .floating(day(8), hour: 19))
        #expect(tomorrow.evening, "Tomorrow keeps the day part, as upstream")

        let undated = planner.edited(task(), choice: .nextWeek)
        #expect(undated.due == .allDay(day(14)), "A new due date is all-day")
    }

    @Test("A time can be set or removed with the date")
    func timeChoices() {
        let planner = planner(on: 7, locale: "de_DE")
        let timed = task(due: .floating(day(4), hour: 19))
        #expect(planner.edited(timed, choice: .date(day(24)), time: .allDay).due == .allDay(day(24)))
        #expect(
            planner.edited(task(), choice: .date(day(24)), time: .at(WallTime(hour: 9, minute: 30))).due
                == .floating(day(24), hour: 9, minute: 30))
        let zoned = task(due: .zoned(day(4), hour: 8, timeZone: TimeZone(identifier: "America/New_York")!))
        // 10:00 on the viewer's clock in Berlin is 04:00 in New York.
        #expect(
            planner.edited(zoned, choice: .tomorrow, time: .at(WallTime(hour: 10))).due
                == Due(date: day(8), time: WallTime(hour: 4), timeZoneIdentifier: "America/New_York"),
            "A zoned due keeps its zone, at the time the viewer picked")
    }

    /// A viewer and a task in different zones, and the time the viewer picks.
    struct ZonedPick: Sendable, CustomTestStringConvertible {
        var viewer: String
        var calendar: Calendar.Identifier = .gregorian
        var task: String
        var picked: WallTime
        var testDescription: String { "\(viewer) (\(calendar)) picks \(picked) for a task in \(task)" }
    }

    @Test(
        "A time picked for a zoned task is the time on the viewer's clock, stored in the task's zone",
        arguments: [
            // The audit's case: 09:00 New York shows as 15:00 in Berlin; 16:00 is picked.
            ZonedPick(viewer: "Europe/Berlin", task: "America/New_York", picked: WallTime(hour: 16)),
            // East of the task's zone, early in the day: the task's date is the day before.
            ZonedPick(viewer: "Asia/Tokyo", task: "America/Los_Angeles", picked: WallTime(hour: 8)),
            // West of it, late in the day: the task's date is the day after.
            ZonedPick(viewer: "America/New_York", task: "Asia/Tokyo", picked: WallTime(hour: 22, minute: 30)),
            // A device that shows another calendar still stores Gregorian days.
            ZonedPick(viewer: "Asia/Bangkok", calendar: .buddhist, task: "Europe/Berlin", picked: WallTime(hour: 7)),
        ])
    func zonedTimeIsViewersWallTime(_ pick: ZonedPick) throws {
        var viewer = Calendar(identifier: pick.calendar)
        viewer.timeZone = try #require(TimeZone(identifier: pick.viewer))
        let taskZone = try #require(TimeZone(identifier: pick.task))
        let now = try #require(CalendarDay(year: 2026, month: 12, day: 7).instant(at: WallTime(hour: 10), in: viewer))
        let planner = WhenPlanner(now: now, calendar: viewer)
        let chosen = day(10)
        let existing = Due.zoned(day(4), hour: 9, timeZone: taskZone)

        let due = try #require(planner.due(for: .date(chosen), time: .at(pick.picked), existing: existing))
        #expect(due.timeZoneIdentifier == pick.task, "The task keeps its zone")
        let shown = due.local(in: viewer)
        #expect(shown.time == pick.picked, "stored \(due), shown at \(String(describing: shown.time))")
        #expect(shown.date == chosen, "stored \(due), shown on \(shown.date)")
        #expect(due.zonedInstant == chosen.instant(at: pick.picked, in: viewer))
    }

    @Test("A time picked for a floating or all-day task is stored as picked")
    func floatingPickIsStoredAsPicked() throws {
        var berlin = Calendar(identifier: .gregorian)
        berlin.timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
        let now = try #require(day(7).instant(at: WallTime(hour: 10), in: berlin))
        let planner = WhenPlanner(now: now, calendar: berlin)
        let picked = WallTime(hour: 16)
        for existing in [nil, Due.allDay(day(4)), .floating(day(4), hour: 9)] {
            #expect(
                planner.due(for: .date(day(10)), time: .at(picked), existing: existing) == .floating(day(10), hour: 16),
                "existing: \(String(describing: existing))")
        }
    }

    @Test("A zoned due lands on the chosen day as the viewer sees it")
    func zonedDueMovesByLocalDay() {
        // Tokyo call: tomorrow 06:00 in Tokyo, which is today 22:00 in Berlin.
        let data = Fixtures.sample(.english)
        let call = data.tasks.first { $0.id == Fixtures.SampleTask.tokyoCall.id(.english) }!
        let planner = WhenPlanner(now: Fixtures.referenceDate, calendar: Fixtures.referenceCalendar)
        let today = planner.today

        let moved = planner.edited(call, choice: .tomorrow)
        #expect(moved.due?.local(in: Fixtures.referenceCalendar).date == today.adding(days: 1))
        #expect(moved.due?.local(in: Fixtures.referenceCalendar).time == WallTime(hour: 22))
        #expect(moved.due == .zoned(today.adding(days: 2), hour: 6, timeZone: TimeZone(identifier: "Asia/Tokyo")!))
        #expect(!planner.isCurrent(.tomorrow, for: call))
        #expect(planner.isCurrent(.today, for: call), "Today for a Berlin viewer")
    }

    @Test("Someday parks the task without a due date; a date brings it back")
    func someday() {
        let planner = planner(on: 7, locale: "de_DE")
        let dated = task(due: .allDay(day(4)), evening: true)
        let parked = planner.edited(dated, choice: .someday)
        #expect(parked.start == .someday)
        #expect(parked.due == nil)
        #expect(parked.evening, "Only start and due change")

        let back = planner.edited(parked, choice: .tomorrow)
        #expect(back.start == nil, "Giving it a due date brings it back")
        #expect(back.due == .allDay(day(8)))

        let deferred = task(due: .allDay(day(4)), start: .date(day(20)))
        #expect(planner.edited(deferred, choice: .tomorrow).start == .date(day(20)), "A start date stays")
    }

    @Test("No Date removes only the due date")
    func noDate() {
        let planner = planner(on: 7, locale: "de_DE")
        let edited = planner.edited(task(due: .allDay(day(4)), deadline: day(20)), choice: .noDate)
        #expect(edited.due == nil)
        #expect(edited.deadline == day(20))
        #expect(planner.edited(task(start: .someday), choice: .noDate).start == .someday)
    }

    @Test("Each choice is one update command whose inverse restores the task")
    func commandsAreUndoable() throws {
        let planner = planner(on: 7, locale: "de_DE")
        let original = task(due: .floating(day(4), hour: 19), evening: true)
        let choices = WhenChoice.taskQuickChoices + [.date(day(24)), .noDate]
        for choice in choices {
            let command = try #require(planner.command(for: original, choice: choice), "\(choice)")
            #expect(command.kind == .update)
            let applied = try command.apply(to: original, at: Date())
            #expect(applied == planner.edited(original, choice: choice))
            #expect(try command.inverse.apply(to: applied, at: Date()) == original, "\(choice)")
        }
        let parked = task(start: .someday)
        let back = try #require(planner.command(for: parked, choice: .tomorrow))
        let applied = try back.apply(to: parked, at: Date())
        #expect(applied.start == nil)
        #expect(try back.inverse.apply(to: applied, at: Date()) == parked, "Undo parks it again")
    }

    @Test("This Evening and Today write the part pair; the other days keep the part")
    func partOfDayPairs() throws {
        // "Every client SHALL set a part by writing `day_part` and `evening` together in one
        // batch"; "The part SHALL be kept when the task is rescheduled" (upstream
        // openspec/specs/day-parts/spec.md v1.15.0, "Day part field"). Evening is
        // `day_part: null, evening: true`; Any time is `null, false` (web
        // `dayPartFields`).
        let planner = planner(on: 7, locale: "de_DE")
        var morning = task(due: .allDay(day(4)))
        morning.dayPart = .morning
        let evening = try #require(planner.command(for: morning, choice: .thisEvening))
        guard case let .update(_, _, changes) = evening else { Issue.record("not an update"); return }
        #expect(changes.evening == FieldChange(old: false, new: true))
        #expect(changes.dayPart == FieldChange(old: .morning, new: nil))
        let inEvening = try evening.apply(to: morning, at: Date())
        #expect(inEvening.partOfDay == .evening)
        #expect(try evening.inverse.apply(to: inEvening, at: Date()) == morning)

        let today = try #require(planner.command(for: inEvening, choice: .today))
        guard case let .update(_, _, todayChanges) = today else { Issue.record("not an update"); return }
        #expect(todayChanges.evening == FieldChange(old: true, new: false))
        #expect(todayChanges.dayPart == FieldChange(old: nil, new: nil), "Both fields are written")
        #expect(try today.apply(to: inEvening, at: Date()).partOfDay == nil)

        // Today on a task outside This Evening and Tomorrow keep the part.
        for choice in [WhenChoice.today, .tomorrow, .nextWeek] {
            let command = try #require(planner.command(for: morning, choice: choice), "\(choice)")
            guard case let .update(_, _, kept) = command else { continue }
            #expect(kept.dayPart == nil && kept.evening == nil, "\(choice)")
            #expect(try command.apply(to: morning, at: Date()).dayPart == .morning, "\(choice)")
        }
    }

    @Test("A dated choice or Someday clears a time sector; undo brings it back; No Date keeps it")
    func choicesClearTheSector() throws {
        // "setting a do-on date, a start date or Someday from the app SHALL clear the sector
        // in the same batch" (upstream openspec/specs/time-sectors/spec.md v1.15.0, "One
        // when at a time").
        let planner = planner(on: 7, locale: "de_DE")
        var sectored = task(deadline: day(20))
        sectored.sector = TimeSector(wireValue: "2026-W50")
        #expect(sectored.sector != nil)
        for choice in WhenChoice.taskQuickChoices + [.date(day(24))] {
            let command = try #require(planner.command(for: sectored, choice: choice), "\(choice)")
            guard case let .update(_, _, changes) = command else { continue }
            #expect(changes.sector?.new == nil && changes.sector?.old == sectored.sector, "\(choice)")
            let applied = try command.apply(to: sectored, at: Date())
            #expect(applied == planner.edited(sectored, choice: choice), "\(choice)")
            #expect(applied.sector == nil && applied.deadline == day(20), "\(choice)")
            #expect(try command.inverse.apply(to: applied, at: Date()) == sectored, "\(choice)")
        }
        #expect(planner.command(for: sectored, choice: .noDate) == nil, "No due date to remove, no sector change")
    }

    @Test("Nothing to change: no command")
    func unchanged() {
        let planner = planner(on: 7, locale: "de_DE")
        #expect(planner.command(for: task(due: .allDay(day(7))), choice: .today) == nil)
        #expect(planner.command(for: task(), choice: .noDate) == nil)
        #expect(planner.command(for: task(start: .someday), choice: .someday) == nil)
    }

    @Test("The current plan is marked")
    func current() {
        let planner = planner(on: 7, locale: "de_DE")
        let evening = task(due: .allDay(day(7)), evening: true)
        #expect(planner.isCurrent(.thisEvening, for: evening))
        #expect(!planner.isCurrent(.today, for: evening))
        #expect(planner.isCurrent(.weekend, for: task(due: .allDay(day(12)))))
        #expect(planner.isCurrent(.date(day(12)), for: task(due: .allDay(day(12)))))
        #expect(planner.isCurrent(.someday, for: task(start: .someday)))
        #expect(!planner.isCurrent(.noDate, for: task(start: .someday)))
        #expect(planner.isCurrent(.noDate, for: task()))
    }

    // MARK: - Text

    @Test("VoiceOver names each choice with its date, in English")
    func englishLabels() {
        let planner = planner(on: 7, locale: "en_GB")
        let en = Locale(identifier: "en_GB")
        let labels = Dictionary(
            uniqueKeysWithValues: planner.options().map { option in
                (option.choice, planner.accessibilityLabel(for: option, title: option.choice.titleKey!, locale: en))
            })
        #expect(labels[.today] == "Today, Monday 7 December")
        #expect(labels[.thisEvening] == "This Evening, Monday 7 December")
        #expect(labels[.tomorrow] == "Tomorrow, Tuesday 8 December")
        #expect(labels[.weekend] == "Weekend, Saturday 12 December")
        #expect(labels[.nextWeek] == "Next Week, Monday 14 December")
        #expect(labels[.someday] == "Someday", "Someday has no date")
        let date = WhenOption(choice: .date(day(24)), day: day(24))
        #expect(planner.accessibilityLabel(for: date, title: "", locale: en) == "Thursday 24 December")
    }

    @Test("A day in another year says the year")
    func yearIsShownWhenItDiffers() {
        let planner = planner(on: 28, locale: "en_GB")
        let option = planner.options().first { $0.choice == .nextWeek }!
        #expect(option.day == CalendarDay(year: 2027, month: 1, day: 4))
        let label = planner.accessibilityLabel(for: option, title: "Next Week", locale: Locale(identifier: "en_GB"))
        #expect(label.hasPrefix("Next Week, Monday"))
        #expect(label.hasSuffix("4 January 2027"), "\(label)")
    }

    @Test("Short dates under the names follow the locale")
    func shortDates() {
        let planner = planner(on: 7, locale: "de_DE")
        let english = planner.shortDate(day(8), locale: Locale(identifier: "en_GB"))
        let german = planner.shortDate(day(8), locale: Locale(identifier: "de_DE"))
        #expect(english.contains("Tue") && english.contains("8") && english.contains("Dec"))
        #expect(german.contains("Di") && german.contains("8") && german.contains("Dez"))
    }

    @Test("A compact choice shows the weekday of Tomorrow, Weekend and Next Week only")
    func compactDetail() {
        let english = planner(on: 7, locale: "en_GB")  // Monday 7 December 2026
        let german = planner(on: 7, locale: "de_DE")
        func details(_ planner: WhenPlanner, _ locale: String) -> [String?] {
            let options = planner.options() + [WhenOption(choice: .noDate, day: nil)]
            return options.map { planner.compactDetail(for: $0, locale: Locale(identifier: locale)) }
        }
        // Today, This Evening, Tomorrow, Weekend, Next Week, Someday, No Date.
        #expect(details(english, "en_GB") == [nil, nil, "Tue", "Sat", "Mon", nil, nil])
        // "Di." on Apple platforms, "Di" with Linux's ICU.
        let germanDetails = details(german, "de_DE").map { $0?.trimmingCharacters(in: ["."]) }
        #expect(germanDetails == [nil, nil, "Di", "Sa", "Mo", nil, nil])
        // Across the year's end the weekday stays alone.
        let newYear = planner(on: 31, locale: "en_GB")
        let tomorrow = WhenOption(choice: .tomorrow, day: newYear.day(for: .tomorrow))
        #expect(newYear.compactDetail(for: tomorrow, locale: Locale(identifier: "en_GB")) == "Fri")
        #expect(newYear.compactDetail(for: WhenOption(choice: .date(day(24)), day: day(24)), locale: .init(identifier: "en_GB")) == nil)
    }

    // MARK: - Helpers

    private func day(_ day: Int, year: Int = 2026, month: Int = 12) -> CalendarDay {
        CalendarDay(year: year, month: month, day: day)
    }

    /// A planner at 10:00 Berlin time on `date` December 2026.
    private func planner(
        on date: Int, locale: String, weekStart: WhenWeekStart = .system, weekend: WhenWeekendDay = .default
    ) -> WhenPlanner {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: locale)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: date, hour: 10))!
        return WhenPlanner(now: now, calendar: calendar, weekStart: weekStart, weekend: weekend)
    }

    private func task(
        due: Due? = nil, evening: Bool = false, start: StartValue? = nil, deadline: CalendarDay? = nil
    ) -> TaskItem {
        var task = TaskItem(id: "when-task", title: "Renew passport", due: due, createdAt: .distantPast)
        task.evening = evening
        task.start = start
        task.deadline = deadline
        return task
    }
}
