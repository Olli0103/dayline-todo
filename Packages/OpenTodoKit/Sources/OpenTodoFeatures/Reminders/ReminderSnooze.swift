import Foundation
import OpenTodoModel

/// A snooze button of a reminder notification (issue #336): **Snooze 10 Min**, **Snooze 1
/// Hour** and **Tomorrow Morning**, upstream's three choices ("10 minutes, 1 hour,
/// tomorrow at 09:00", upstream openspec/specs/reminders/spec.md v1.15.0, "Snooze and
/// dismiss"; `snoozeUntil` in web/src/lib/reminderTime.ts).
///
/// Unlike upstream's snooze, which writes the reminder's `fire_at`, a snooze here only
/// schedules the notification again on this device (owner decision 2026-12-11 for v1;
/// writing the reminder is a follow-up): nothing is written, so the task and its reminders
/// stay as they are on every device. Opening or completing the task removes the snoozed
/// notification (``ReminderResponseHandler``, ``ReminderScheduler/removeSnoozes(notIn:)``).
public enum ReminderSnoozeChoice: String, CaseIterable, Hashable, Sendable {
    case tenMinutes
    case oneHour
    case tomorrowMorning

    /// The time of day Tomorrow Morning fires at: 09:00, upstream's default reminder time.
    /// The account has no morning time this client knows (its `user_prefs` hold a day start
    /// and day parts, but no time for a morning).
    public static let morning = (hour: 9, minute: 0)

    /// When the snoozed notification fires, seen from `now`: ten minutes or an hour later,
    /// or 09:00 on the next calendar day in `calendar` (its time zone).
    public func fireDate(after now: Date, calendar: Calendar) -> Date {
        switch self {
        case .tenMinutes:
            return now.addingTimeInterval(10 * 60)
        case .oneHour:
            return now.addingTimeInterval(60 * 60)
        case .tomorrowMorning:
            let today = calendar.startOfDay(for: now)
            guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: today),
                let morning = calendar.date(
                    bySettingHour: Self.morning.hour, minute: Self.morning.minute, second: 0, of: tomorrow)
            else { return now.addingTimeInterval(24 * 60 * 60) }
            return morning
        }
    }

    /// The notification button that snoozes this way.
    public var action: ReminderNotificationAction {
        switch self {
        case .tenMinutes: .snoozeTenMinutes
        case .oneHour: .snoozeOneHour
        case .tomorrowMorning: .snoozeTomorrowMorning
        }
    }
}

/// A reminder notification shown again later on this device (issue #336): the notification
/// the user snoozed, with its title, task, account and buttons, at a new time.
///
/// Its identifier, `opentodo.snooze.<reminder id>`, is outside the reminders' own prefix
/// (``ReminderNotificationRequest/identifierPrefix``), so the scheduler's reschedules never
/// take it away; one per reminder, so snoozing it again replaces it. Its user info is the
/// reminder notification's, the reminder's own `fire_at` included (so Complete on a
/// repeating task still checks the occurrence it was about, issue #221), plus the time it
/// was snoozed to.
public struct SnoozedReminderRequest: Hashable, Sendable {
    /// Every snoozed notification's identifier starts with it.
    public static let identifierPrefix = "opentodo.snooze."
    /// The user-info key of ``fireAt`` (Unix milliseconds).
    public static let snoozedUntilKey = "opentodo.snoozedUntil"

    /// The notification that was snoozed, as it was scheduled.
    public var reminder: ReminderNotificationRequest
    /// When it fires again.
    public var fireAt: Date

    public init(reminder: ReminderNotificationRequest, fireAt: Date) {
        self.reminder = reminder
        self.fireAt = fireAt
    }

    /// `opentodo.snooze.<reminder id>`.
    public var identifier: String { Self.identifierPrefix + reminder.reminderID.rawValue }

    public var taskID: TaskID { reminder.taskID }

    /// Whether `identifier` is one of this client's snoozed notifications.
    public static func isSnoozeIdentifier(_ identifier: String) -> Bool {
        identifier.hasPrefix(identifierPrefix)
    }

    /// The reminder notification's user info and the time it was snoozed to.
    public var userInfo: [String: String] {
        var info = reminder.userInfo
        info[Self.snoozedUntilKey] = String(Int64((fireAt.timeIntervalSince1970 * 1_000).rounded()))
        return info
    }

    /// The request a pending snoozed notification was made from, or `nil` when its user info
    /// is not this client's.
    public init?(userInfo: [AnyHashable: Any]) {
        guard let reminder = ReminderNotificationRequest(userInfo: userInfo),
            let until = (userInfo[Self.snoozedUntilKey] as? String).flatMap(Int64.init)
        else { return nil }
        self.init(reminder: reminder, fireAt: Date(timeIntervalSince1970: Double(until) / 1_000))
    }
}
