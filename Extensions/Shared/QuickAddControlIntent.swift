import AppIntents
import Foundation
import OpenTodoExtensionBridge

/// The action of the Quick Add control (Control Center, the Lock Screen and the Action
/// Button; WP-51): opens OpenTodo with a new task ready to type.
///
/// Compiled into the app and the widget extension, because the control names it and the
/// app is what it opens. It opens the app (`supportedModes = .foreground`) and hands the
/// request over (``SharedOpenRequestHandoff``, audit R4): in the app's own process directly
/// (``AppGroup/openRequested``, set by the running app), otherwise through the App Group
/// folder, which the app reads when it becomes active (`AppExtensionLink`). The app opens
/// Quick Add exactly once, and only while the request is fresh, also when it launched for it
/// and the account's data is still opening (`QuickAddOpenRequests`). When the request reaches
/// neither (no App Group in an extension's process, or a folder that can't be written), the
/// action fails with ``QuickAddControlError`` instead of opening the app without Quick Add.
/// Not offered in the Shortcuts app on its own: "New Task" (`OpenQuickAddIntent`) is.
struct QuickAddControlIntent: AppIntent {
    static let title = LocalizedStringResource("New Task", table: "Extensions")
    static let description = IntentDescription(
        LocalizedStringResource("Opens OpenTodo with a new task ready to type.", table: "Extensions"))
    static let isDiscoverable = false
    static let supportedModes: IntentModes = .foreground

    @MainActor
    func perform() async throws -> some IntentResult {
        let request = SharedOpenRequest(place: .quickAdd, requestedAt: Date())
        do {
            let route = try SharedOpenRequestHandoff.hand(
                request, inProcess: AppGroup.openRequested, container: AppGroup.container)
            if route == .appGroup { AppGroup.notifyApp() }
        } catch {
            throw QuickAddControlError.notHandedOver
        }
        return .result()
    }
}

/// Why the Quick Add control did not open Quick Add (audit R4).
enum QuickAddControlError: Error, CustomLocalizedStringResourceConvertible {
    /// The request reached neither the app's process nor the App Group folder.
    case notHandedOver

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notHandedOver:
            LocalizedStringResource("Couldn't open a new task. Open Dayline and add it there.", table: "Extensions")
        }
    }
}
