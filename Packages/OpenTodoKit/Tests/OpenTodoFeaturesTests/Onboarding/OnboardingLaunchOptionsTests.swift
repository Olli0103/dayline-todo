import Foundation
import Testing
@testable import OpenTodoFeatures

/// The onboarding per launch mode (issue #193): live by the stored flag; test modes
/// without it and without touching what is stored, unless `--onboarding` asks.
@MainActor
@Suite("Onboarding launch options")
struct OnboardingLaunchOptionsTests {
    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "OnboardingLaunchOptionsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    @Test("Live: a first launch shows it, a stored flag doesn't, a stored account sets the flag")
    func live() throws {
        try withDefaults { defaults in
            let options = OnboardingLaunchOptions(arguments: [], resetsStoredState: false)
            #expect(options.makeModel(mode: .live, hasStoredAccount: false, defaults: defaults).isShown)

            let updating = options.makeModel(mode: .live, hasStoredAccount: true, defaults: defaults)
            #expect(!updating.isShown)
            #expect(defaults.bool(forKey: UserDefaultsOnboardingStorage.completedKey))
            #expect(!options.makeModel(mode: .live, hasStoredAccount: false, defaults: defaults).isShown)
        }
    }

    @Test("Live ignores the test flags: --onboarding changes nothing, the reset never runs")
    func liveIgnoresTestFlags() throws {
        try withDefaults { defaults in
            defaults.set(true, forKey: UserDefaultsOnboardingStorage.completedKey)
            let options = OnboardingLaunchOptions(arguments: ["--onboarding"], resetsStoredState: true)
            #expect(!options.makeModel(mode: .live, hasStoredAccount: false, defaults: defaults).isShown)
            #expect(defaults.bool(forKey: UserDefaultsOnboardingStorage.completedKey))
        }
    }

    @Test("Test modes: no onboarding and nothing stored is read or written")
    func testModes() throws {
        try withDefaults { defaults in
            defaults.set(true, forKey: UserDefaultsOnboardingStorage.demoDataKey)
            let options = OnboardingLaunchOptions(arguments: ["--fixtures"], resetsStoredState: false)
            for mode in [AppLaunchMode.fixtures, .fakeSignIn] {
                let model = options.makeModel(mode: mode, hasStoredAccount: false, defaults: defaults)
                #expect(!model.isShown)
                #expect(!model.usesDemoData, "A demo chosen in another test doesn't leak in")
                model.showAgain(isSignedIn: false)
                model.perform(.continue)
                model.perform(.tryDemo)
                model.perform(.startDemo)
            }
            #expect(!defaults.bool(forKey: UserDefaultsOnboardingStorage.completedKey))
        }
    }

    @Test("--onboarding with the reset: a first run, then not again on the next launch")
    func uiTestFirstRun() throws {
        try withDefaults { defaults in
            defaults.set(true, forKey: UserDefaultsOnboardingStorage.completedKey)
            let first = OnboardingLaunchOptions(arguments: ["--fixtures", "--onboarding"], resetsStoredState: true)
                .makeModel(mode: .fixtures, hasStoredAccount: false, defaults: defaults)
            #expect(first.isShown)
            first.perform(.continue)
            first.perform(.tryDemo)
            first.perform(.startDemo)

            let second = OnboardingLaunchOptions(arguments: ["--fixtures", "--onboarding"], resetsStoredState: false)
                .makeModel(mode: .fixtures, hasStoredAccount: false, defaults: defaults)
            #expect(!second.isShown)
        }
    }
}
