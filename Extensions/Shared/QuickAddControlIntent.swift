import AppIntents
import Foundation

/// The action of the Quick Add control (Control Center, the Lock Screen and the Action
/// Button; WP-51): opens OpenTodo with a new task ready to type.
///
/// Compiled into the app and the widget extension, because the control names it and the
/// app is what it opens. It opens the app (`supportedModes = .foreground`) and leaves a
/// request in the App Group folder, which the app takes when it becomes active
/// (`AppExtensionLink`). That works whichever process the system runs `perform()` in, and
/// it opens Quick Add exactly once: the request is taken once, and only while it is fresh.
/// Not offered in the Shortcuts app on its own: "New Task" (`OpenQuickAddIntent`) is.
struct QuickAddControlIntent: AppIntent {
    static let title = LocalizedStringResource("New Task", table: "Extensions")
    static let description = IntentDescription(
        LocalizedStringResource("Opens OpenTodo with a new task ready to type.", table: "Extensions"))
    static let isDiscoverable = false
    static let supportedModes: IntentModes = .foreground

    func perform() async throws -> some IntentResult {
        try? AppGroup.container?.requestOpen(.quickAdd, at: Date())
        AppGroup.notifyApp()
        return .result()
    }
}
