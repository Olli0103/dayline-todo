import AppIntents
import Foundation
import OpenTodoExtensionBridge

/// The action of the Watch's New Task control (audit G-20): opens the Watch app's dictation
/// screen, the same one as Today's "+" and the New Task complication.
///
/// The iPhone's New Task control (`QuickAddControl`) opens the iPhone app, so watchOS never
/// offers it on the Watch: controls whose action brings the iPhone app to the front do not
/// appear there. This one runs on the Watch.
///
/// Compiled into the Watch app and the complication extension, because the control names it and
/// the app is what it opens. It opens the app (`supportedModes = .foreground`) and hands the
/// request over (``SharedOpenRequestHandoff``, audit R4): in the app's process directly
/// (``WatchAppGroup/openRequested``), otherwise through the Watch's App Group folder, which the
/// app reads when it becomes active. Dictation opens exactly once, and only while the request is
/// fresh. When the request reaches neither (no App Group in the extension's process, or a folder
/// that can't be written), the action fails with ``WatchNewTaskError`` instead of opening the app
/// without dictation.
struct WatchNewTaskIntent: AppIntent {
    static let title = LocalizedStringResource("New Task", table: "WatchShared")
    // App Store Connect refuses an intent text that contains "Apple" (ITMS-90626), in any
    // language; `verify_archive.py` checks the archive for it.
    static let description = IntentDescription(
        LocalizedStringResource("Opens Dayline to dictate a task.", table: "WatchShared"))
    static let isDiscoverable = false
    static let supportedModes: IntentModes = .foreground

    @MainActor
    func perform() async throws -> some IntentResult {
        let request = SharedOpenRequest(place: .quickAdd, requestedAt: Date())
        do {
            _ = try SharedOpenRequestHandoff.hand(
                request, inProcess: WatchAppGroup.openRequested, container: WatchAppGroup.container)
        } catch {
            throw WatchNewTaskError.notHandedOver
        }
        return .result()
    }
}

/// Why the Watch's New Task control did not open dictation (audit R4).
enum WatchNewTaskError: Error, CustomLocalizedStringResourceConvertible {
    /// The request reached neither the Watch app's process nor the App Group folder.
    case notHandedOver

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notHandedOver:
            LocalizedStringResource("Couldn't open a new task. Open Dayline and add it there.", table: "WatchShared")
        }
    }
}
