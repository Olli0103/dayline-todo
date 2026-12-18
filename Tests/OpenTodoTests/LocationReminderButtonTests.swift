#if os(iOS)
import OpenTodoFeatures
import Testing
import UserNotifications
@testable import OpenTodo

/// A location reminder's Done and Dismiss change the user's data (December 2026 audit,
/// D-10): Done completes the task, Dismiss turns the reminder off on every device. Like
/// Complete on a time reminder, they ask for Face ID or the passcode on a locked device
/// first; neither brings the app to the front.
@Suite("Location reminder buttons")
@MainActor
struct LocationReminderButtonTests {
    private func action(
        _ identifier: String, in category: AppNotificationCategory
    ) throws -> UNNotificationAction {
        let actions = UserNotificationLocationPoster.category(category).actions
        return try #require(actions.first { $0.identifier == identifier })
    }

    @Test(arguments: [
        (LocationNotificationRequest.Action.done.rawValue, AppNotificationCategory.location),
        (LocationNotificationRequest.Action.dismiss.rawValue, .location),
        (LocationNotificationRequest.Action.dismiss.rawValue, .locationWithoutDone),
    ])
    func writingButtonsNeedUnlock(identifier: String, category: AppNotificationCategory) throws {
        let options = try action(identifier, in: category).options
        #expect(options.contains(.authenticationRequired))
        #expect(!options.contains(.foreground))
    }

    /// Open is the time reminders' button: it brings the app to the front, which unlocks
    /// anyway.
    @Test func openStillOpensTheApp() throws {
        let options = try action(ReminderNotificationAction.open.rawValue, in: .locationWithoutDone).options
        #expect(options.contains(.foreground))
    }
}
#endif
