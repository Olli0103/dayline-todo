import Foundation

/// How a launch treats the first-run onboarding (issue #193).
///
/// - Live (every Release build): the real rule (``OnboardingLaunchRule``) on the flag
///   stored in `UserDefaults`.
/// - Test modes (`--fixtures`, `--show-sign-in`, `--sign-in-scenario=…`; Debug builds
///   only): no onboarding, and nothing stored is read or written, so a UI test never
///   sees what an earlier one chose. `--onboarding` applies the real rule on the stored
///   flag instead; `-OpenTodoResetOnboarding YES` forgets the flag and the demo choice
///   first (a first run).
public struct OnboardingLaunchOptions: Equatable, Sendable {
    /// `--onboarding`.
    public var asksForOnboarding: Bool
    /// `-OpenTodoResetOnboarding YES`.
    public var resetsStoredState: Bool

    public init(arguments: [String], resetsStoredState: Bool) {
        asksForOnboarding = arguments.contains("--onboarding")
        self.resetsStoredState = resetsStoredState
    }

    /// The onboarding for a launch in `mode`.
    ///
    /// - Parameters:
    ///   - mode: The launch mode.
    ///   - hasStoredAccount: An account is signed in at launch (live data only).
    ///   - defaults: Where the flag and the demo choice are stored.
    @MainActor
    public func makeModel(
        mode: AppLaunchMode, hasStoredAccount: Bool, defaults: UserDefaults = .standard
    ) -> OnboardingModel {
        let isTestMode = mode != .live
        let storage: any OnboardingStorage
        if isTestMode, !asksForOnboarding {
            storage = InMemoryOnboardingStorage(hasCompleted: true)
        } else {
            let stored = UserDefaultsOnboardingStorage(defaults: defaults)
            if isTestMode, resetsStoredState { stored.reset() }
            storage = stored
        }
        return OnboardingModel(
            storage: storage, hasStoredAccount: hasStoredAccount, isTestMode: isTestMode,
            asksForOnboarding: asksForOnboarding)
    }
}
