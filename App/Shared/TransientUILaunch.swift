import Foundation
import OpenTodoFeatures

extension TransientUIDuration {
    /// The UI tests' `--transient-ui-seconds=<n>` for this launch (issue #181): every UI
    /// test passes it, so transient UI stays until the test has checked the slower
    /// effects of an action and taps Undo. Only Debug builds read it; Release builds
    /// compile it out and always use the standard durations.
    private static let launchOverride: Duration? = {
        #if DEBUG
        return TransientUIDuration.from(arguments: ProcessInfo.processInfo.arguments)
        #else
        return nil
        #endif
    }()

    /// How long the undo toast and Quick Add's confirmation stay in this launch.
    static var undoForLaunch: Duration { launchOverride ?? undo }

    /// How long an acknowledgement such as "Copied" stays in this launch.
    static var acknowledgementForLaunch: Duration { launchOverride ?? acknowledgement }
}
