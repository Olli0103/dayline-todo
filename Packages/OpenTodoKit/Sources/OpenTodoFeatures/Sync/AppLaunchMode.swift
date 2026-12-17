import Foundation

/// Which data and sign-in the app runs on (WP-21, live by default since WP-24).
///
/// 1. `--sign-in-scenario=<name>` or `--show-sign-in`: the sign-in flow on fake auth (UI
///    tests, trying the flow without a server).
/// 2. `--fixtures`, or a fixture scenario (`-OpenTodoFixtureScenario <name>`): fixture data
///    (UI tests, demos).
/// 3. Otherwise the live app: without a stored account it starts with the real sign-in;
///    with one it opens the account's database and syncs with its Keychain credentials.
///    `--live` is accepted and changes nothing.
///
/// The first two exist only in builds that allow test modes (the app's Debug builds): a
/// Release build always runs live, whatever arguments or defaults it finds. The fake sign-in
/// is not compiled into Release builds at all (audit I-14). Previews and the DesignLab build
/// their own fixture repositories and never resolve a launch mode.
public enum AppLaunchMode: Equatable, Sendable {
    case fakeSignIn
    case fixtures
    case live

    /// - Parameters:
    ///   - arguments: the process's launch arguments.
    ///   - fixtureScenario: the `OpenTodoFixtureScenario` default, if set.
    ///   - allowsTestModes: whether fixture data and the fake sign-in may be chosen (`DEBUG`).
    public static func resolve(arguments: [String], fixtureScenario: String?, allowsTestModes: Bool)
        -> AppLaunchMode
    {
        guard allowsTestModes else { return .live }
        #if DEBUG
        if SignInScenario.from(arguments: arguments) != nil || arguments.contains("--show-sign-in") {
            return .fakeSignIn
        }
        #endif
        if arguments.contains("--fixtures") || fixtureScenario != nil { return .fixtures }
        return .live
    }
}

extension AppLaunchMode {
    /// Whether the app may put tasks into the system's search index (Spotlight): only on
    /// the live account. Fixture data and the fake sign-in (UI tests, demos, `--fixtures`)
    /// are never indexed, and neither is the demo data of a signed-out live launch, which
    /// has no account repository (issues #185 and #400). On those the index is cleared.
    public var indexesSpotlight: Bool { self == .live }
}
