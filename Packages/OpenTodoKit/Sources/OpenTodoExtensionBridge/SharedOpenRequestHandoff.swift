import Foundation

/// How a New Task control's intent hands its request to the app (audit R4): the iPhone's,
/// iPad's and Mac's (`QuickAddControlIntent`) and the Watch's (`WatchNewTaskIntent`).
///
/// - In the app's own process (the system runs the intent there when it opens the app), the
///   request goes to the app directly (`inProcess`, set by the running app). No App Group is
///   needed, and nothing is left in the folder that could open Quick Add a second time.
/// - In the extension's process it is written to the App Group folder, which the app reads
///   when it becomes active (``SharedContainer/takeOpenRequest(now:)``).
/// - Without either, or when the folder can't be written, it fails (``Failure``): the intent
///   shows an error instead of opening the app without Quick Add.
public enum SharedOpenRequestHandoff {
    /// How the request reached the app.
    public enum Route: Hashable, Sendable {
        /// Handed to the app that runs in this process.
        case inProcess
        /// Written to the App Group folder; the app takes it when it becomes active.
        case appGroup
    }

    /// Why the request did not reach the app.
    public enum Failure: Error, Hashable, Sendable {
        /// The build or process has no App Group (an unsigned build, or an identifier the
        /// signature does not grant), and the app does not run in this process.
        case noAppGroup
        /// The App Group folder could not be written (the disk is full, or the device has not
        /// been unlocked since it restarted).
        case notWritten
    }

    /// Hands `request` to the app.
    /// - Parameters:
    ///   - inProcess: the running app's receiver; `nil` in an extension's process.
    ///   - container: the App Group folder; `nil` without one.
    /// - Returns: how it reached the app. Only ``Route/appGroup`` needs the app to be told
    ///   (the extensions' Darwin notification).
    /// - Throws: ``Failure`` when it reached nothing.
    @MainActor
    public static func hand(
        _ request: SharedOpenRequest,
        inProcess: (@MainActor (SharedOpenRequest) -> Void)?,
        container: SharedContainer?
    ) throws(Failure) -> Route {
        if let inProcess {
            inProcess(request)
            return .inProcess
        }
        guard let container else { throw .noAppGroup }
        do {
            try container.requestOpen(request.place, at: request.requestedAt)
        } catch {
            throw .notWritten
        }
        return .appGroup
    }
}
