import Foundation
import Observation
import OpenTodoModel
import OpenTodoWatchBridge
import UserNotifications

/// The iPhone's reminder notifications on the Watch (issue #27): the Watch schedules none
/// of its own and registers no categories, so it shows the iPhone's notifications with the
/// iPhone's buttons. When watchOS hands a tap or a button to the Watch app, this shows the
/// task (``pendingTaskID``, taken by ``WatchTodayView``) or queues its completion
/// (``WatchTodayStore/completeFromReminder(_:)``: only a task the Watch shows open). A tap
/// or Open on the iPhone's follow-up (Complete could not complete, issue #239) shows its
/// task the same way (issue #248), and so does a tap or Open on the iPhone's location
/// notification (issue #263; its Done and Dismiss run on the iPhone, never here).
@Observable
@MainActor
final class WatchReminderRouter {
    /// The task a tapped notification asks to show, until the Today list takes it.
    private(set) var pendingTaskID: TaskID?
    @ObservationIgnored private var complete: ((TaskID) -> Void)?
    private let delegate = WatchReminderDelegate()

    /// Becomes the notification delegate, at launch (a tap that launched the app arrives
    /// right after); `complete` queues a completion.
    func start(complete: @escaping (TaskID) -> Void) {
        self.complete = complete
        delegate.router = self
        UNUserNotificationCenter.current().delegate = delegate
    }

    func handle(_ response: WatchReminderResponse) {
        switch response {
        case let .open(taskID): pendingTaskID = taskID
        case let .complete(taskID): complete?(taskID)
        }
    }

    /// The task to show, once.
    func take() -> TaskID? {
        defer { pendingTaskID = nil }
        return pendingTaskID
    }

    /// How a notification is shown while the Watch app is in front: a reminder or a
    /// location notification with its sound, a follow-up without one (as on the iPhone),
    /// anything else not at all.
    nonisolated static func presentationOptions(forIdentifier identifier: String) -> UNNotificationPresentationOptions {
        guard let kind = WatchReminderResponse.Kind(identifier: identifier) else { return [] }
        return kind.playsSound ? [.banner, .list, .sound] : [.banner, .list]
    }
}

/// Reads a tap or a button of a reminder notification, a follow-up or a location
/// notification for ``WatchReminderRouter``.
private final class WatchReminderDelegate: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    // Set once, on the main actor, before the delegate is installed; read on the main actor.
    @MainActor weak var router: WatchReminderRouter?

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        WatchReminderRouter.presentationOptions(forIdentifier: notification.request.identifier)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let request = response.notification.request
        guard
            let reminder = WatchReminderResponse(
                identifier: request.identifier, actionIdentifier: response.actionIdentifier,
                isDefaultAction: response.actionIdentifier == UNNotificationDefaultActionIdentifier,
                userInfo: request.content.userInfo)
        else { return }
        await MainActor.run { router?.handle(reminder) }
    }
}
