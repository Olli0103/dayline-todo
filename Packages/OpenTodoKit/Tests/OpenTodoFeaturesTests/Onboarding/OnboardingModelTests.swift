import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoFeatures

/// The first-run onboarding (issue #193): when it shows, its pages, the hand-over to the
/// sign-in flow and back, the demo data, and Show Welcome.
@MainActor
@Suite("Onboarding")
struct OnboardingModelTests {
    // MARK: Launch rule

    @Test("Shown once per install, never for a stored account, in test modes only on request")
    func launchRule() {
        func decide(
            completed: Bool, account: Bool, testMode: Bool = false, asks: Bool = false
        ) -> OnboardingLaunchRule.Decision {
            OnboardingLaunchRule.decide(
                hasCompleted: completed, hasStoredAccount: account, isTestMode: testMode, asksForOnboarding: asks)
        }
        #expect(decide(completed: false, account: false) == .show)
        #expect(decide(completed: true, account: false) == .skip)
        // An existing user updating the app.
        #expect(decide(completed: false, account: true) == .skipAndRemember)
        #expect(decide(completed: true, account: true) == .skip)
        // UI tests and fixture demos.
        #expect(decide(completed: false, account: false, testMode: true) == .skip)
        #expect(decide(completed: false, account: false, testMode: true, asks: true) == .show)
        #expect(decide(completed: true, account: false, testMode: true, asks: true) == .skip)
    }

    @Test("A stored account at launch marks the onboarding as done and leaves the demo")
    func existingUser() {
        let storage = InMemoryOnboardingStorage(usesDemoData: true)
        let model = OnboardingModel(storage: storage, hasStoredAccount: true)
        #expect(!model.isShown)
        #expect(storage.hasCompleted)
        #expect(!model.usesDemoData)
        #expect(model.screen(hasAccount: true) == .content)
    }

    // MARK: First run

    @Test("First run: Welcome, Connect, then the demo data's page and Today")
    func demoPath() {
        let storage = InMemoryOnboardingStorage()
        let model = OnboardingModel(storage: storage, hasStoredAccount: false)
        #expect(model.isShown)
        #expect(model.page == .welcome)
        #expect(model.actions(on: .welcome) == [.continue])
        #expect(!model.canClose, "The first run has no Close")
        #expect(model.screen(hasAccount: false) == .onboarding)

        model.perform(.continue)
        #expect(model.page == .connect)
        #expect(model.actions(on: .connect) == [.connectServer, .tryDemo])

        model.perform(.tryDemo)
        #expect(model.path == [.connect, .demoReady])
        #expect(!storage.hasCompleted, "Nothing is chosen before the last button")
        #expect(!storage.usesDemoData)

        model.perform(.startDemo)
        #expect(!model.isShown)
        #expect(model.usesDemoData)
        #expect(storage.hasCompleted)
        #expect(storage.usesDemoData)
        #expect(model.screen(hasAccount: false) == .content, "The demo data's lists")
    }

    @Test("Going back from the demo data's page changes nothing")
    func backFromDemo() {
        let storage = InMemoryOnboardingStorage()
        let model = OnboardingModel(storage: storage, hasStoredAccount: false)
        model.perform(.continue)
        model.perform(.tryDemo)
        model.path.removeLast()
        #expect(model.page == .connect)
        #expect(!storage.usesDemoData)
        #expect(model.isShown)
    }

    @Test("The second launch after the demo opens on the demo data, without the onboarding")
    func secondLaunchAfterDemo() {
        let storage = InMemoryOnboardingStorage()
        let first = OnboardingModel(storage: storage, hasStoredAccount: false)
        first.perform(.continue)
        first.perform(.tryDemo)
        first.perform(.startDemo)

        let second = OnboardingModel(storage: storage, hasStoredAccount: false)
        #expect(!second.isShown)
        #expect(second.usesDemoData)
        #expect(second.screen(hasAccount: false) == .content)
    }

    @Test("Connect hands over to the sign-in flow; Cancel comes back to the Connect page")
    func connectAndCancel() {
        let storage = InMemoryOnboardingStorage()
        let model = OnboardingModel(storage: storage, hasStoredAccount: false)
        model.perform(.continue)
        model.perform(.connectServer)
        #expect(!model.isShown)
        #expect(model.screen(hasAccount: false) == .signIn(cancellable: true))
        #expect(!storage.hasCompleted)

        model.cancelSignIn()
        #expect(model.isShown)
        #expect(model.page == .connect)
        #expect(model.screen(hasAccount: false) == .onboarding)
    }

    @Test("Signing in finishes the onboarding; the next launch shows no onboarding")
    func signInFinishes() {
        let storage = InMemoryOnboardingStorage()
        let model = OnboardingModel(storage: storage, hasStoredAccount: false)
        model.perform(.continue)
        model.perform(.connectServer)
        model.accountChanged(isSignedIn: true)
        #expect(storage.hasCompleted)
        #expect(!model.isConnecting)
        #expect(model.screen(hasAccount: true) == .content)

        // Signed out later: the sign-in flow, as before the onboarding existed.
        model.accountChanged(isSignedIn: false)
        #expect(model.screen(hasAccount: false) == .signIn(cancellable: false))
        let next = OnboardingModel(storage: storage, hasStoredAccount: false)
        #expect(!next.isShown)
        #expect(next.screen(hasAccount: false) == .signIn(cancellable: false))
    }

    @Test("Quitting in the sign-in flow before signing in shows the onboarding again")
    func quitBeforeSignIn() {
        let storage = InMemoryOnboardingStorage()
        let model = OnboardingModel(storage: storage, hasStoredAccount: false)
        model.perform(.continue)
        model.perform(.connectServer)
        let next = OnboardingModel(storage: storage, hasStoredAccount: false)
        #expect(next.isShown)
    }

    // MARK: Demo data

    @Test("Connect a Server from the demo: sign-in with Cancel back to the demo; signing in ends the demo")
    func connectFromDemo() {
        let storage = InMemoryOnboardingStorage(hasCompleted: true, usesDemoData: true)
        let model = OnboardingModel(storage: storage, hasStoredAccount: false)
        #expect(model.screen(hasAccount: false) == .content)
        #expect(model.showsContentWithoutAccount)

        model.connectServer()
        #expect(model.screen(hasAccount: false) == .signIn(cancellable: true))
        #expect(!model.showsContentWithoutAccount)
        model.cancelSignIn()
        #expect(model.screen(hasAccount: false) == .content, "Back to the demo data")
        #expect(!model.isShown, "Not the onboarding: it was finished")

        model.connectServer()
        model.accountChanged(isSignedIn: true)
        #expect(!model.usesDemoData)
        #expect(!storage.usesDemoData)
        #expect(model.screen(hasAccount: true) == .content)
        model.accountChanged(isSignedIn: false)
        #expect(
            model.screen(hasAccount: false) == .signIn(cancellable: false),
            "After a sign-out the sign-in flow, not the demo data")
    }

    /// Audit I-6: after a sign-out the sign-in flow had no way to the demo data (nor the
    /// privacy policy), unlike the first run.
    @Test("After a sign-out the sign-in flow offers the demo data: its page, Close back, Get Started")
    func demoFromTheSignInFlowAfterSignOut() {
        let storage = InMemoryOnboardingStorage()
        let model = OnboardingModel(storage: storage, hasStoredAccount: true)
        model.accountChanged(isSignedIn: false)
        #expect(model.screen(hasAccount: false) == .signIn(cancellable: false))
        #expect(model.offersDemoInSignIn)

        model.showDemoFromSignIn()
        #expect(model.screen(hasAccount: false) == .onboarding)
        #expect(model.page == .demoReady)
        #expect(model.path == [.connect, .demoReady], "Back leads to the Connect page, as in the first run")
        #expect(model.actions(on: .demoReady) == [.startDemo])
        #expect(model.canClose)
        model.close()
        #expect(model.screen(hasAccount: false) == .signIn(cancellable: false), "Close goes back to the sign-in flow")
        #expect(!storage.usesDemoData)

        model.showDemoFromSignIn()
        model.perform(.startDemo)
        #expect(model.screen(hasAccount: false) == .content)
        #expect(model.usesDemoData)
        #expect(storage.usesDemoData)
        #expect(!model.offersDemoInSignIn, "On the demo data, Connect a Server comes back to it")
    }

    @Test("A sign-in flow opened from the onboarding or the demo offers no second way to the demo")
    func noDemoOfferWhenConnecting() {
        let firstRun = OnboardingModel(storage: InMemoryOnboardingStorage(), hasStoredAccount: false)
        firstRun.perform(.continue)
        firstRun.perform(.connectServer)
        #expect(!firstRun.offersDemoInSignIn, "Cancel goes back to the Connect page, which offers it")
        firstRun.showDemoFromSignIn()
        #expect(firstRun.screen(hasAccount: false) == .signIn(cancellable: true))

        let demo = OnboardingModel(
            storage: InMemoryOnboardingStorage(hasCompleted: true, usesDemoData: true), hasStoredAccount: false)
        demo.connectServer()
        #expect(!demo.offersDemoInSignIn)
    }

    // MARK: Show Welcome

    @Test("Show Welcome while signed in: the welcome page with Done, nothing else changes")
    func showAgainSignedIn() {
        let storage = InMemoryOnboardingStorage(hasCompleted: true)
        let model = OnboardingModel(storage: storage, hasStoredAccount: true)
        model.showAgain(isSignedIn: true)
        #expect(model.isShown)
        #expect(model.page == .welcome)
        #expect(model.actions(on: .welcome) == [.done])
        #expect(model.canClose)
        #expect(model.screen(hasAccount: true) == .onboarding)
        model.perform(.done)
        #expect(!model.isShown)
        #expect(model.screen(hasAccount: true) == .content)
        #expect(model.actions(on: .welcome) == [.continue], "Done only while it is shown signed in")
    }

    @Test("Show Welcome on the demo data: the whole flow; Close keeps the demo")
    func showAgainOnDemo() {
        let storage = InMemoryOnboardingStorage(hasCompleted: true, usesDemoData: true)
        let model = OnboardingModel(storage: storage, hasStoredAccount: false)
        model.showAgain(isSignedIn: false)
        #expect(model.actions(on: .welcome) == [.continue])
        model.perform(.continue)
        #expect(model.canClose)
        model.close()
        #expect(model.screen(hasAccount: false) == .content)
        #expect(model.usesDemoData)

        // Connect from the flow, then Cancel: back to the demo data, not to the pages.
        model.showAgain(isSignedIn: false)
        model.perform(.continue)
        model.perform(.connectServer)
        model.cancelSignIn()
        #expect(!model.isShown)
        #expect(model.screen(hasAccount: false) == .content)
    }

    @Test("A sign-in while the pages are shown again signed in doesn't close them")
    func signInWhileShownSignedIn() {
        let storage = InMemoryOnboardingStorage(hasCompleted: true)
        let model = OnboardingModel(storage: storage, hasStoredAccount: true)
        model.showAgain(isSignedIn: true)
        model.accountChanged(isSignedIn: true)
        #expect(model.isShown)
    }

    // MARK: Storage

    @Test("UserDefaults storage keeps both values and forgets them on reset")
    func userDefaultsStorage() throws {
        let suite = "OnboardingModelTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let storage = UserDefaultsOnboardingStorage(defaults: defaults)
        #expect(!storage.hasCompleted)
        #expect(!storage.usesDemoData)
        storage.hasCompleted = true
        storage.usesDemoData = true
        let again = UserDefaultsOnboardingStorage(defaults: defaults)
        #expect(again.hasCompleted)
        #expect(again.usesDemoData)
        again.reset()
        #expect(!storage.hasCompleted)
        #expect(!storage.usesDemoData)
    }
}
