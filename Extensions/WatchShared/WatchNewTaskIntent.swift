import AppIntents
import Foundation

/// The action of the Watch's New Task control (audit G-20): opens the Watch app's dictation
/// screen, the same one as Today's "+" and the New Task complication.
///
/// The iPhone's New Task control (`QuickAddControl`) opens the iPhone app, so watchOS never
/// offers it on the Watch: controls whose action brings the iPhone app to the front do not
/// appear there. This one runs on the Watch.
///
/// Compiled into the Watch app and the complication extension, because the control names it
/// and the app is what it opens. It opens the app (`supportedModes = .foreground`) and leaves a
/// request in the Watch's App Group folder, which the app takes when it becomes active, or at
/// once when the system runs this in the app's process (``WatchAppGroup/openRequested``). The
/// request is taken once, and only while it is fresh, so dictation opens exactly once.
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
        try? WatchAppGroup.container?.requestOpen(.quickAdd, at: Date())
        WatchAppGroup.openRequested?()
        return .result()
    }
}
