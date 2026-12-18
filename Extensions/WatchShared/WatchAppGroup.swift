import Foundation
import OpenTodoExtensionBridge
import OpenTodoWatchBridge

/// The Watch's own App Group (audit G-20; docs/architecture.md, "Watch"), shared by the Watch
/// app and its complication extension, which both compile this file.
///
/// - `complication.json`: what the complications and the Smart Stack card show
///   (``WatchComplicationSnapshot``). Only the Watch app writes it (`WatchComplicationWriter`),
///   after every new snapshot, change and day, and again after a failed write (audit 6).
/// - `open-request.json`: the New Task control's request to open dictation
///   (``WatchNewTaskIntent``) when its intent ran in the complication extension, taken by the
///   Watch app (`WatchQuickAddRequests`).
///
/// The identifier comes only from the build settings: `OPENTODO_WATCH_APP_GROUP` in
/// `Config/Base.xcconfig`, put into both Info.plists as `OpenTodoAppGroup`.
enum WatchAppGroup {
    /// The App Group identifier from the Info.plist; empty when the build has none.
    static var identifier: String {
        (Bundle.main.object(forInfoDictionaryKey: "OpenTodoAppGroup") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The shared folder; `nil` when this build has no App Group (an unsigned build, or an
    /// identifier the signature does not grant).
    static var container: SharedContainer? {
        SharedContainer.appGroup(identifier)
    }

    /// The name of the complications' file in the shared folder.
    static let complicationFileName = "complication.json"

    /// What the Watch app wrote for the complications, as the complication extension reads it;
    /// `nil` without an App Group. A file that cannot be read reads as none: the empty state,
    /// never a title. (The Watch app writes it through `WatchComplicationWriter.appGroup()`.)
    static var complicationFile: WatchComplicationFile? {
        container.map {
            WatchComplicationFile(
                storage: FileWatchBridgeStorage(fileURL: $0.url.appendingPathComponent(complicationFileName)))
        }
    }

    /// Set by the Watch app while it runs: the New Task control's intent, when the system runs
    /// it in the app's process, hands its request to the app directly instead of through the
    /// folder (``SharedOpenRequestHandoff``, audit R4).
    @MainActor static var openRequested: (@MainActor (SharedOpenRequest) -> Void)?
}

/// The kinds of the Watch's widgets, which the Watch app reloads by name.
enum WatchComplicationKind {
    /// "New Task" on the watch face: opens dictation (WP-51).
    static let newTask = "NewTaskComplication"
    /// "Today": the open count and the next tasks (audit G-20).
    static let today = "TodayComplication"
    /// The Smart Stack's card of a task due at a time (audit G-20).
    static let dueTask = "DueTaskRelevance"
    /// The New Task control (audit G-20).
    static let newTaskControl = "NewTaskControl"
}
