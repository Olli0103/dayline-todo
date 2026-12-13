import Foundation

/// The first-run onboarding's pages (issue #193, docs/design.md "Onboarding"), in the
/// order they are pushed: what Dayline is, connecting a server or trying the demo data,
/// and the demo data's last page. A server sign-in hands over to the sign-in flow, whose
/// own "You're signed in" step is the last screen of that path.
public enum OnboardingPage: String, CaseIterable, Hashable, Sendable, Codable {
    /// What Dayline is: a native client for a self-hosted OpenTodo server.
    case welcome
    /// Connect a server (the sign-in flow) or try the demo data.
    case connect
    /// The demo data is ready; starting it opens Today.
    case demoReady
}

/// What the onboarding's buttons do.
public enum OnboardingAction: String, CaseIterable, Hashable, Sendable {
    /// From the welcome page to the next page.
    case `continue`
    /// Closes the onboarding when it was opened again from Settings while signed in.
    case done
    /// Hands over to the sign-in flow.
    case connectServer
    /// Shows the demo data's page.
    case tryDemo
    /// Starts the demo data and closes the onboarding.
    case startDemo
}

/// Whether the onboarding is shown at launch (issue #193): once per install, never for
/// someone who is already signed in (an existing user updating the app), and in the test
/// modes of a Debug build (UI tests, fixture demos) only when the launch asks for it.
public enum OnboardingLaunchRule {
    public enum Decision: Equatable, Sendable {
        /// Show the onboarding.
        case show
        /// Don't show it; nothing changes.
        case skip
        /// Don't show it, and remember it as done: an account is already stored.
        case skipAndRemember
    }

    /// - Parameters:
    ///   - hasCompleted: The stored flag: the onboarding was finished on this install.
    ///   - hasStoredAccount: An account is signed in at launch (live data only).
    ///   - isTestMode: Fixture data or the fake sign-in (Debug builds, `AppLaunchMode`).
    ///   - asksForOnboarding: The launch argument `--onboarding`, which applies the real
    ///     rule in a test mode.
    public static func decide(
        hasCompleted: Bool, hasStoredAccount: Bool, isTestMode: Bool, asksForOnboarding: Bool
    ) -> Decision {
        if isTestMode, !asksForOnboarding { return .skip }
        if hasCompleted { return .skip }
        if hasStoredAccount { return .skipAndRemember }
        return .show
    }
}
