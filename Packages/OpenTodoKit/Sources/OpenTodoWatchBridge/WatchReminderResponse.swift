import Foundation
import OpenTodoModel

/// A tap or a button on a reminder notification as the Watch app receives it (issue #27).
///
/// The Watch schedules no notification of its own (no second, parallel alarm): it shows
/// the iPhone's local reminder notifications, with the iPhone's buttons. When watchOS hands
/// a response to the Watch app instead of the iPhone app (a tap on the notification opens
/// the Watch app), the Watch reads it here: Open shows the task, Complete queues a Watch
/// command, which the iPhone performs through its Repository like any change made on the
/// Watch. The identifiers and keys are the ones the iPhone app writes
/// (`ReminderNotificationRequest` and `ReminderNotificationAction` in OpenTodoFeatures;
/// a test keeps them equal).
///
/// The iPhone's follow-up notifications (`ReminderFollowUpRequest`, issue #239: Complete on
/// a reminder could not complete) reach the Watch the same way. Their only button is Open,
/// a foreground action, which watchOS handles on the device where it was chosen, so Open
/// on the Watch reaches the Watch app; a tap or Open shows the task like a reminder's
/// (issue #248). A follow-up never completes anything.
///
/// The iPhone's location notifications (`LocationNotificationRequest`, issue #93) are
/// iPhone local notifications too and are forwarded the same way (issue #263). Their
/// buttons are Done and Dismiss, or Open and Dismiss when Done could do nothing. Done and
/// Dismiss are background actions, which run on the iPhone; Open is the time reminders'
/// Open, a foreground action. A tap or Open shows the task like a reminder's; Done and
/// Dismiss are never read on the Watch, so the Watch never completes a task from a
/// location notification.
///
/// A snoozed reminder (`SnoozedReminderRequest`, issue #336) is the reminder shown again
/// later, with the same buttons: the Watch reads it as a reminder. Its snooze buttons are
/// background actions, which run on the iPhone, so the Watch never reads them.
public enum WatchReminderResponse: Hashable, Sendable {
    /// Show the task.
    case open(TaskID)
    /// Complete the task.
    case complete(TaskID)

    /// The prefix of every reminder notification's identifier.
    public static let identifierPrefix = "opentodo.reminder."
    /// The prefix of every follow-up's identifier (`ReminderFollowUpRequest`).
    public static let followUpIdentifierPrefix = "opentodo.followup."
    /// The prefix of every location notification's identifier (`LocationNotificationRequest`).
    public static let locationIdentifierPrefix = "opentodo.location."
    /// The prefix of every snoozed reminder's identifier (`SnoozedReminderRequest`, issue #336).
    public static let snoozeIdentifierPrefix = "opentodo.snooze."
    /// The user-info key of the task.
    public static let taskIDKey = "opentodo.taskID"
    /// The Complete button.
    public static let completeAction = "opentodo.action.complete"
    /// The Open button.
    public static let openAction = "opentodo.action.open"

    /// The response, or `nil` when the notification is not a reminder, follow-up or
    /// location notification of this app, names no task, or the action is not one of its
    /// buttons (dismissing it, for example). Only a reminder's Complete completes: a
    /// follow-up or a location notification only opens its task (a location notification's
    /// Done and Dismiss run on the iPhone).
    /// - Parameter isDefaultAction: The notification itself was tapped.
    public init?(identifier: String, actionIdentifier: String, isDefaultAction: Bool, userInfo: [AnyHashable: Any]) {
        guard let kind = Kind(identifier: identifier), let taskID = userInfo[Self.taskIDKey] as? String,
            !taskID.isEmpty
        else { return nil }
        if isDefaultAction || actionIdentifier == Self.openAction {
            self = .open(TaskID(taskID))
        } else if actionIdentifier == Self.completeAction, kind == .reminder {
            self = .complete(TaskID(taskID))
        } else {
            return nil
        }
    }

    /// Which of the iPhone's notifications the Watch app reads.
    public enum Kind: Hashable, Sendable {
        /// A time reminder, or a snoozed one: shown with its sound while the Watch app is
        /// in front.
        case reminder
        /// A follow-up: shown without a sound, as on the iPhone.
        case followUp
        /// A location notification: shown with its sound, as on the iPhone.
        case location

        /// The kind of a notification, or `nil` for one the Watch app does not read
        /// (another app's).
        public init?(identifier: String) {
            if identifier.hasPrefix(WatchReminderResponse.identifierPrefix)
                || identifier.hasPrefix(WatchReminderResponse.snoozeIdentifierPrefix)
            {
                self = .reminder
            } else if identifier.hasPrefix(WatchReminderResponse.followUpIdentifierPrefix) {
                self = .followUp
            } else if identifier.hasPrefix(WatchReminderResponse.locationIdentifierPrefix) {
                self = .location
            } else {
                return nil
            }
        }

        /// Whether it plays a sound when shown while the Watch app is in front.
        public var playsSound: Bool { self != .followUp }
    }

    /// The task the response is about.
    public var taskID: TaskID {
        switch self {
        case let .open(taskID), let .complete(taskID): taskID
        }
    }
}
