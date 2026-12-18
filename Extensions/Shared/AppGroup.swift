import CoreFoundation
import Foundation
import OpenTodoExtensionBridge

/// The App Group this build shares between the app and its extensions (WP-51,
/// docs/architecture.md "Widgets and extensions"). Compiled into the app and the widget
/// extension.
///
/// The identifier comes only from the build settings: `OPENTODO_APP_GROUP` in
/// `Config/Base.xcconfig` (derived from `BUNDLE_ID_PREFIX` and, on the Mac, the team), put
/// into each target's Info.plist as `OpenTodoAppGroup`. Nothing about the team, the prefix
/// or a server is written in the code.
enum AppGroup {
    /// The App Group identifier from the Info.plist; empty when the build has none. A Mac
    /// build without a team has only the ".<prefix>" part, which is no group.
    static var identifier: String {
        let identifier = (Bundle.main.object(forInfoDictionaryKey: "OpenTodoAppGroup") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return identifier.hasPrefix(".") ? "" : identifier
    }

    /// The shared folder; `nil` when this build or process has no App Group (an unsigned
    /// build, or an identifier the signature does not grant). The app asks for it only while
    /// it runs on the live account (`AppLaunchMode.sharesDataWithExtensions`).
    static var container: SharedContainer? {
        SharedContainer.appGroup(identifier)
    }

    /// The Darwin notification an extension posts after it queued a command or an open
    /// request, so a running app takes it in at once. Prefixed with the App Group, which
    /// the Mac's sandbox requires for notifications between the app and its extensions.
    static var queueChangedNotificationName: String {
        "\(identifier).extension-queue"
    }

    /// Set by the app while it runs (`AppExtensionLink.receiveControlRequests()`): the New Task
    /// control's intent, when the system runs it in the app's process, hands its request to the
    /// app directly instead of through the folder (``SharedOpenRequestHandoff``, audit R4).
    /// `nil` in the extensions.
    @MainActor static var openRequested: (@MainActor (SharedOpenRequest) -> Void)?

    /// Tells a running app that the queue changed. Carries no data; nothing happens when
    /// the app does not run (it takes the queue in when it next becomes active).
    static func notifyApp() {
        guard !identifier.isEmpty else { return }
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(queueChangedNotificationName as CFString), nil, nil, true)
    }
}
