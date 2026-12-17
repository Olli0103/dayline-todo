import Foundation
import Testing
import UserNotifications
@testable import OpenTodo

/// A tap on a notification hands the system's completion handler back on the main thread
/// (TestFlight crash TF-2, issue #49): UIKit asserts the main thread when it is called, and
/// the app crashed when it came back on a thread of the concurrency pool. The app's own
/// delegate is used, as the system calls it, through the Objective-C method. Invented
/// identifiers only.
@MainActor
struct ReminderNotificationTapTests {
    /// The app installs its delegate at launch (``AppReminders/connect(session:)``).
    private func appDelegate() throws -> any UNUserNotificationCenterDelegate {
        let delegate = try #require(UNUserNotificationCenter.current().delegate)
        #expect(delegate is ReminderNotificationDelegate)
        return delegate
    }

    @Test func dismissedReminderCompletesOnTheMainThread() async throws {
        let delegate = try appDelegate()
        let response = try NotificationResponseFixture.response(
            identifier: "opentodo.reminder.invented", action: UNNotificationDismissActionIdentifier)
        let onMainThread = await withCheckedContinuation { continuation in
            delegate.userNotificationCenter?(UNUserNotificationCenter.current(), didReceive: response) {
                continuation.resume(returning: Thread.isMainThread)
            }
        }
        #expect(onMainThread)
    }

    /// The system may call the delegate on a queue of its own: the handler still comes back
    /// on the main thread, and nothing asserts the calling thread.
    @Test func responseFromAnotherThreadCompletesOnTheMainThread() async throws {
        _ = try appDelegate()
        let onMainThread = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                guard
                    let delegate = UNUserNotificationCenter.current().delegate,
                    let response = try? NotificationResponseFixture.response(
                        identifier: "opentodo.followup.invented", action: UNNotificationDismissActionIdentifier)
                else {
                    continuation.resume(returning: false)
                    return
                }
                delegate.userNotificationCenter?(UNUserNotificationCenter.current(), didReceive: response) {
                    continuation.resume(returning: Thread.isMainThread)
                }
            }
        }
        #expect(onMainThread)
    }

    nonisolated private static let presentations: [(String, UNNotificationPresentationOptions)] = [
        ("opentodo.reminder.invented", [.banner, .list, .sound]),
        ("opentodo.snooze.invented", [.banner, .list, .sound]),
        ("opentodo.location.invented", [.banner, .list, .sound]),
        ("opentodo.team.invented", [.banner, .list, .sound]),
        ("opentodo.followup.invented", [.banner, .list]),
        ("another.app.invented", []),
    ]

    /// A notification that arrives while the app is in front is answered at once, on the
    /// calling thread, with the same choice as before.
    @Test(arguments: presentations)
    func presentsInFront(identifier: String, expected: UNNotificationPresentationOptions) throws {
        let delegate = try appDelegate()
        let notification = try NotificationResponseFixture.notification(identifier: identifier)
        let answer = PresentationAnswer()
        delegate.userNotificationCenter?(UNUserNotificationCenter.current(), willPresent: notification) { options in
            answer.record(options)
        }
        #expect(answer.options == [expected])
    }
}

/// What `willPresent` answered, from whatever thread it answers on.
private final class PresentationAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [UNNotificationPresentationOptions] = []

    var options: [UNNotificationPresentationOptions] { lock.withLock { recorded } }

    func record(_ options: UNNotificationPresentationOptions) {
        lock.withLock { recorded.append(options) }
    }
}

/// Notifications and responses as the system delivers them. There is no public initializer
/// for either, so these use the class methods the system builds them with. Test code only:
/// nothing in the app calls them.
enum NotificationResponseFixture {
    struct Unavailable: Error {}

    static func notification(identifier: String) throws -> UNNotification {
        let request = UNNotificationRequest(
            identifier: identifier, content: UNMutableNotificationContent(), trigger: nil)
        let make = NSSelectorFromString("notificationWithRequest:date:")
        let type: AnyObject = UNNotification.self
        guard type.responds(to: make),
            let notification = type.perform(make, with: request, with: Date())?.takeUnretainedValue()
                as? UNNotification
        else { throw Unavailable() }
        return notification
    }

    static func response(identifier: String, action: String) throws -> UNNotificationResponse {
        let notification = try notification(identifier: identifier)
        let make = NSSelectorFromString("responseWithNotification:actionIdentifier:")
        let type: AnyObject = UNNotificationResponse.self
        guard type.responds(to: make),
            let response = type.perform(make, with: notification, with: action)?.takeUnretainedValue()
                as? UNNotificationResponse
        else { throw Unavailable() }
        return response
    }
}
