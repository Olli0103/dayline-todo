import Foundation
import OpenTodoFeatures
import UserNotifications

#if os(macOS)
import AppKit
#endif

/// ``AppBadgeSystem`` for the app (issue #308): the count on the app icon.
///
/// - **iPhone:** `UNUserNotificationCenter.setBadgeCount(_:)`. The badge is shown only with
///   the notification permission and badges on for Dayline in the system Settings; the
///   permission is asked with alerts and sounds in one question
///   (``UserNotificationReminderCenter/requestAuthorization()`` asks for badges too), never
///   on its own.
/// - **Mac:** the Dock tile's badge (`NSDockTile.badgeLabel`), which needs no permission.
struct SystemAppBadge: AppBadgeSystem, @unchecked Sendable {
    // UNUserNotificationCenter is thread-safe; it is not marked Sendable.
    private let center: UNUserNotificationCenter

    init(center: UNUserNotificationCenter = .current()) {
        self.center = center
    }

    func setCount(_ count: Int) async {
        #if os(iOS)
        // A refusal (no permission) leaves the icon as it is; the switch says why.
        try? await center.setBadgeCount(max(count, 0))
        #elseif os(macOS)
        await MainActor.run {
            NSApplication.shared.dockTile.badgeLabel = count > 0 ? count.formatted() : nil
        }
        #endif
    }

    func permission() async -> AppBadgePermission {
        #if os(iOS)
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined: return .notAsked
        case .denied: return .denied
        default: return settings.badgeSetting == .enabled ? .allowed : .denied
        }
        #else
        return .allowed
        #endif
    }

    func requestPermission() async -> Bool {
        #if os(iOS)
        // The same question as for reminders: alerts, sounds and badges.
        return await UserNotificationReminderCenter(center: center).requestAuthorization()
        #else
        return true
        #endif
    }
}

#if DEBUG
/// UI tests only (`-OpenTodoStubPermissions YES`, like ``UITestPermissionReminderCenter``):
/// the permission answers at once ("not asked yet") and is never asked; the count still
/// goes to the system.
struct UITestPermissionAppBadge: AppBadgeSystem {
    let wrapped: any AppBadgeSystem

    func setCount(_ count: Int) async { await wrapped.setCount(count) }

    func permission() async -> AppBadgePermission {
        #if os(iOS)
        .notAsked
        #else
        .allowed
        #endif
    }

    func requestPermission() async -> Bool { false }
}
#endif
