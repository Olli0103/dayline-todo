import Foundation

/// How long transient UI stays before it goes away on its own: the undo toast (the
/// iPhone's bottom accessory and a detail's toolbar, ``UndoCoordinator``), Quick Add's
/// "Added to …" confirmation, and Settings' "Copied".
///
/// UI tests on a busy simulator can need longer than that to reach the Undo button, so
/// they launch the app with `--transient-ui-seconds=<n>` (issue #181). The app reads that
/// argument only in Debug builds; a Release build always uses the standard durations.
public enum TransientUIDuration {
    /// The undo toast and Quick Add's confirmation.
    public static let undo: Duration = .seconds(6)
    /// A short acknowledgement on a button, such as "Copied".
    public static let acknowledgement: Duration = .seconds(2)

    /// The prefix of the launch argument: `--transient-ui-seconds=60`.
    public static let argumentPrefix = "--transient-ui-seconds="
    /// The longest duration the argument may ask for: one hour.
    static let maximumSeconds: Double = 3_600

    /// The duration a `--transient-ui-seconds=<n>` argument in `arguments` asks for, used
    /// for all transient UI instead of the standard durations: `n` seconds, more than 0
    /// and at most an hour, whole or decimal. The last such argument counts (as with
    /// `--sign-in-scenario=`); `nil` without one or when its value is not such a number.
    public static func from(arguments: [String]) -> Duration? {
        guard let argument = arguments.last(where: { $0.hasPrefix(argumentPrefix) }),
            let seconds = Double(argument.dropFirst(argumentPrefix.count)),
            seconds > 0, seconds <= maximumSeconds
        else { return nil }
        return .seconds(seconds)
    }
}
