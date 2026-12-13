import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoFeatures

/// The second line of a reminder notification (issue #416): the due time, relative and
/// localized, then the project when titles are on and its name is not encrypted.
@Suite("Reminder notification body")
struct ReminderNotificationBodyTests {
    private static let english = ReminderNotificationWords(today: "Today", tomorrow: "Tomorrow", inbox: "Inbox")
    private static let german = ReminderNotificationWords(today: "Heute", tomorrow: "Morgen", inbox: "Eingang")

    /// Gregorian, Europe/Berlin (UTC+1 in December).
    private static let berlin: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .gmt
        return calendar
    }()

    private static let us12 = Locale(identifier: "en_US")
    private static let us24: Locale = {
        var components = Locale.Components(identifier: "en_US")
        components.hourCycle = .zeroToTwentyThree
        return Locale(components: components)
    }()
    private static let german24 = Locale(identifier: "de_DE")
    private static let german12: Locale = {
        var components = Locale.Components(identifier: "de_DE")
        components.hourCycle = .oneToTwelve
        return Locale(components: components)
    }()

    /// 2026-12-08, a Tuesday; `reminderNow` is 11:00 that day in Berlin.
    private static let today = CalendarDay(year: 2026, month: 12, day: 8)

    private func request(
        due: Due?, project: ReminderNotificationProject? = nil, title: String? = nil, fireAt: Date = reminderNow
    ) -> ReminderNotificationRequest {
        ReminderNotificationRequest(
            reminderID: "r", taskID: "t", fireAt: fireAt, title: title, due: due, project: project)
    }

    private func text(
        _ request: ReminderNotificationRequest, shownAt: Date = reminderNow, locale: Locale = us24,
        words: ReminderNotificationWords = english
    ) -> String {
        Self.plain(
            ReminderNotificationBody.text(
                for: request, shownAt: shownAt, calendar: Self.berlin, locale: locale, words: words))
    }

    /// The formatters separate "1:15" and "PM" with a narrow no-break space, and their
    /// versions differ in the comma after a weekday ("Mo., 14. Dez." or "Mo. 14. Dez."):
    /// neither is what these tests are about. Times are 10:00 or later for the same reason
    /// (a 24-hour "9:00" or "09:00").
    private static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{A0}", with: " ")
            .replacingOccurrences(of: ",", with: "")
    }

    @Test("Today and Tomorrow with the time, in English and German, 12-hour and 24-hour")
    func relativeDays() {
        let today = request(due: .floating(Self.today, hour: 13, minute: 15))
        #expect(text(today, locale: Self.us24) == "Today 13:15")
        #expect(text(today, locale: Self.us12) == "Today 1:15 PM")
        #expect(text(today, locale: Self.german24, words: Self.german) == "Heute 13:15")
        #expect(text(today, locale: Self.german12, words: Self.german) == "Heute 1:15 PM")

        let tomorrow = request(due: .floating(Self.today.adding(days: 1), hour: 10, minute: 30))
        #expect(text(tomorrow, locale: Self.us24) == "Tomorrow 10:30")
        #expect(text(tomorrow, locale: Self.us12) == "Tomorrow 10:30 AM")
        #expect(text(tomorrow, locale: Self.german24, words: Self.german) == "Morgen 10:30")
    }

    @Test("Any other day shows the date, with the year when it is another year")
    func otherDays() {
        let later = request(due: .floating(Self.today.adding(days: 6), hour: 13, minute: 15))
        #expect(text(later) == "Mon Dec 14 13:15")
        #expect(text(later, locale: Self.us12) == "Mon Dec 14 1:15 PM")
        #expect(text(later, locale: Self.german24, words: Self.german) == "Mo. 14. Dez. 13:15")

        // Yesterday has no word of its own: it is a date.
        let overdue = request(due: .floating(Self.today.adding(days: -1), hour: 18))
        #expect(text(overdue) == "Mon Dec 7 18:00")

        let nextYear = request(due: .allDay(year: 2027, month: 1, day: 4))
        #expect(text(nextYear) == "Mon Jan 4 2027")
        #expect(text(nextYear, locale: Self.german24, words: Self.german) == "Mo. 4. Jan. 2027")
    }

    @Test("A due date without a time shows the day only")
    func dayOnly() {
        #expect(text(request(due: .allDay(Self.today))) == "Today")
        #expect(text(request(due: .allDay(Self.today.adding(days: 1))), words: Self.german) == "Morgen")
        #expect(text(request(due: .allDay(Self.today.adding(days: 6)))) == "Mon Dec 14")
    }

    @Test("A zoned due time is shown in the device's zone")
    func zoned() throws {
        let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
        // 07:00 on the 9th in Tokyo is 23:00 on the 8th in Berlin.
        let due = Due.zoned(Self.today.adding(days: 1), hour: 7, timeZone: tokyo)
        #expect(text(request(due: due)) == "Today 23:00")
    }

    @Test("The project follows the time; Inbox without one")
    func project() {
        let due = Due.floating(Self.today, hour: 13, minute: 15)
        #expect(text(request(due: due, project: .named("Errands"), title: "Buy milk")) == "Today 13:15 · Errands")
        #expect(text(request(due: due, project: .inbox, title: "Buy milk")) == "Today 13:15 · Inbox")
        #expect(
            text(request(due: due, project: .inbox, title: "Milch"), locale: Self.german24, words: Self.german)
                == "Heute 13:15 · Eingang")
        #expect(text(request(due: .allDay(Self.today), project: .named("Errands"))) == "Today · Errands")
    }

    @Test("With titles off, or an encrypted project name, the line is the time alone")
    func discreet() throws {
        let due = Due.floating(Self.today, hour: 13, minute: 15)
        let project = Project(id: "p", name: "Errands")
        let secret = Project(id: "s", name: "enc:v1:AAAA")
        let snapshot = ReminderSnapshot(
            tasks: [
                reminderTask("inbox").with(due: due), reminderTask("plain", projectID: "p").with(due: due),
                reminderTask("secret", projectID: "s").with(due: due),
            ],
            reminders: [
                timeReminder("a", task: "inbox", fireAt: reminderNow.adding(minutes: 10)),
                timeReminder("b", task: "plain", fireAt: reminderNow.adding(minutes: 20)),
                timeReminder("c", task: "secret", fireAt: reminderNow.adding(minutes: 30)),
            ],
            projects: [project, secret])
        let scheduler = ReminderScheduler(center: FakeNotificationCenter(), now: { reminderNow })

        let shown = scheduler.wanted(snapshot, showsTitles: true)
        #expect(shown.map(\.project) == [.inbox, .named("Errands"), nil])
        #expect(
            shown.map { text($0, shownAt: $0.fireAt) }
                == ["Today 13:15 · Inbox", "Today 13:15 · Errands", "Today 13:15"])

        let hidden = scheduler.wanted(snapshot, showsTitles: false)
        #expect(hidden.allSatisfy { $0.title == nil && $0.project == nil })
        #expect(hidden.map { text($0, shownAt: $0.fireAt) } == ["Today 13:15", "Today 13:15", "Today 13:15"])
        // Nothing of the project is kept with the notification either.
        for request in hidden {
            #expect(request.userInfo[ReminderNotificationRequest.UserInfoKey.project] == nil)
            #expect(request.userInfo[ReminderNotificationRequest.UserInfoKey.projectName] == nil)
        }
        let encrypted = try #require(shown.last)
        #expect(encrypted.userInfo[ReminderNotificationRequest.UserInfoKey.projectName] == nil)
    }

    @Test("The day is relative to when the notification is shown")
    func relativeToDelivery() {
        // A reminder the day before: it fires on the 8th for a task due on the 9th.
        let due = Due.floating(Self.today.adding(days: 1), hour: 10)
        let dayBefore = request(due: due, fireAt: reminderNow)
        #expect(text(dayBefore, shownAt: dayBefore.fireAt) == "Tomorrow 10:00")
        // Thirty minutes before, scheduled days ahead: it reads "Today" when it arrives.
        let fireAt = reminderNow.adding(days: 1).adding(minutes: -90)
        #expect(text(request(due: due, fireAt: fireAt), shownAt: fireAt) == "Today 10:00")
    }

    @Test("A task without a due date shows the reminder's own time")
    func noDue() {
        #expect(text(request(due: nil, fireAt: reminderNow.adding(minutes: 135))) == "Today 13:15")
        #expect(
            text(request(due: nil, project: .inbox, fireAt: reminderNow.adding(days: 1)), locale: Self.us12)
                == "Tomorrow 11:00 AM · Inbox")
    }

    @Test("A deadline reminder shows the deadline's day; other kinds the due date")
    func deadline() {
        let deadline = Self.today.adding(days: 1)
        var task = reminderTask("t").with(due: .floating(Self.today, hour: 13, minute: 15))
        task.deadline = deadline
        let snapshot = ReminderSnapshot(
            tasks: [task],
            reminders: [
                timeReminder("dl", task: "t", kind: .deadline, fireAt: reminderNow.adding(minutes: 10), offset: -1_440),
                timeReminder("rel", task: "t", kind: .relative, fireAt: reminderNow.adding(minutes: 20), offset: -30),
            ])
        let due = ReminderSelection.select(snapshot, now: reminderNow)
        #expect(due.map(\.due) == [.allDay(deadline), task.due])
    }

    @Test("A snoozed notification keeps the task's due time, not the snooze's")
    func snooze() {
        let due = Due.floating(Self.today, hour: 13, minute: 15)
        let reminder = request(due: due, project: .named("Errands"), title: "Buy milk")
        func body(_ snooze: SnoozedReminderRequest, words: ReminderNotificationWords = Self.english) -> String {
            Self.plain(
                ReminderNotificationBody.text(for: snooze, calendar: Self.berlin, locale: Self.us24, words: words))
        }
        let hour = SnoozedReminderRequest(reminder: reminder, fireAt: reminderNow.adding(minutes: 60))
        #expect(body(hour) == "Today 13:15 · Errands")
        #expect(body(hour, words: Self.german) == "Heute 13:15 · Errands")
        // Shown again the next morning, the due day is a date by then.
        let morning = SnoozedReminderRequest(
            reminder: reminder,
            fireAt: ReminderSnoozeChoice.tomorrowMorning.fireDate(after: reminderNow, calendar: Self.berlin))
        #expect(body(morning) == "Tue Dec 8 13:15 · Errands")

        // The body survives the notification's user info, as the snooze is built from it.
        let restored = SnoozedReminderRequest(userInfo: hour.userInfo as [AnyHashable: Any])
        #expect(restored == hour)
        #expect(restored.map { body($0) } == "Today 13:15 · Errands")
    }

    @Test("The due date and the project survive the notification's user info")
    func userInfo() {
        let newYork = TimeZone(identifier: "America/New_York") ?? .gmt
        let requests = [
            request(due: .allDay(Self.today), project: .inbox, title: "A"),
            request(due: .floating(Self.today, hour: 13, minute: 15), project: .named("Errands"), title: "B"),
            request(due: .zoned(Self.today, hour: 20, minute: 30, timeZone: newYork)),
            request(due: nil),
        ]
        for original in requests {
            #expect(ReminderNotificationRequest(userInfo: original.userInfo as [AnyHashable: Any]) == original)
        }
        // A project or due change replaces the pending notification: same identifier, other text.
        let before = requests[1]
        var after = before
        after.project = .named("Shopping")
        let plan = ReminderSchedulePlan.diff(pending: [PendingReminderNotification(before)], wanted: [after])
        #expect(plan.remove.isEmpty)
        #expect(plan.add == [after])
        // A notification of a build before the second line is replaced by one that has it.
        var old = before.userInfo
        for key in old.keys where key.hasPrefix("opentodo.due") || key.hasPrefix("opentodo.project") { old[key] = nil }
        let pending = ReminderNotificationRequest(userInfo: old as [AnyHashable: Any])
        #expect(pending?.due == nil)
        #expect(pending?.project == nil)
        #expect(
            ReminderSchedulePlan.diff(
                pending: [PendingReminderNotification(identifier: before.identifier, request: pending)],
                wanted: [before]
            ).add == [before])
    }
}

extension TaskItem {
    fileprivate func with(due: Due?) -> TaskItem {
        var copy = self
        copy.due = due
        return copy
    }
}
