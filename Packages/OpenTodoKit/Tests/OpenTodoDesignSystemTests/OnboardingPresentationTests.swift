import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoDesignSystem

/// The onboarding's wording (issue #193) in English and German: every page has a title,
/// text and buttons, the buttons follow the actions, and nothing names a real server.
@Suite("Onboarding presentation")
struct OnboardingPresentationTests {
    private let english = Locale(identifier: "en_US")
    private let german = Locale(identifier: "de_DE")

    @Test("Welcome: what Dayline is, three points, Continue")
    func welcome() {
        let page = OnboardingPagePresentation(.welcome, locale: english)
        #expect(page.title == "Welcome to Dayline")
        #expect(page.message.contains("OpenTodo server"))
        #expect(page.points.map(\.title) == ["Your server, your data", "Works offline", "Capture in one step"])
        #expect(page.primary.action == .continue)
        #expect(page.primary.title == "Continue")
        #expect(page.primary.identifier == "onboarding.continue")
        #expect(page.secondary == nil)
        #expect(page.footnote == nil)
        #expect(page.points[1].accessibilityLabel == "Works offline, \(page.points[1].detail)")
    }

    @Test("Only the welcome page links the privacy policy, in English and German")
    func privacyPolicy() {
        #expect(OnboardingPagePresentation(.welcome, locale: english).privacyPolicyTitle == "Privacy Policy")
        #expect(OnboardingPagePresentation(.welcome, locale: german).privacyPolicyTitle == "Datenschutzerklärung")
        #expect(OnboardingPagePresentation(.connect, locale: english).privacyPolicyTitle == nil)
        #expect(OnboardingPagePresentation(.demoReady, locale: english).privacyPolicyTitle == nil)
    }

    @Test("Welcome opened again while signed in: Done instead of Continue")
    func welcomeSignedIn() {
        let page = OnboardingPagePresentation(.welcome, actions: [.done], locale: german)
        #expect(page.primary.action == .done)
        #expect(page.primary.title == "Fertig")
        #expect(page.primary.identifier == "onboarding.done")
    }

    @Test("Connect: Connect a Server first, then the demo data with what it is")
    func connect() {
        let page = OnboardingPagePresentation(.connect, locale: english)
        #expect(page.title == "Your OpenTodo Server")
        #expect(page.detail?.contains("API token") == true)
        #expect(page.primary.action == .connectServer)
        #expect(page.primary.title == "Connect a Server")
        #expect(page.secondary?.action == .tryDemo)
        #expect(page.secondary?.title == "Try the Demo Data")
        #expect(page.footnote == "Invented tasks on this device only. Nothing is sent anywhere.")
        #expect(page.points.isEmpty)
    }

    @Test("The demo data's page says it stays on the device and how to connect later")
    func demoReady() {
        let page = OnboardingPagePresentation(.demoReady, locale: english)
        #expect(page.title == "The Demo Data Is Ready")
        #expect(page.message.contains("aren't kept"))
        #expect(page.detail == "Connect your own server any time in Settings.")
        #expect(page.primary.action == .startDemo)
        #expect(page.primary.title == "Get Started")
        #expect(page.secondary == nil)
    }

    @Test("German texts")
    func germanTexts() {
        let welcome = OnboardingPagePresentation(.welcome, locale: german)
        #expect(welcome.title == "Willkommen bei Dayline")
        #expect(welcome.primary.title == "Weiter")
        #expect(welcome.closeTitle == "Schließen")
        let connect = OnboardingPagePresentation(.connect, locale: german)
        #expect(connect.primary.title == "Server verbinden")
        #expect(connect.secondary?.title == "Demodaten ausprobieren")
        let demo = OnboardingPagePresentation(.demoReady, locale: german)
        #expect(demo.primary.title == "Loslegen")
    }

    @Test("Every page in both languages has text, a symbol and a primary button; no hostnames")
    func everyPage() {
        for locale in [english, german] {
            for page in OnboardingPage.allCases {
                let presentation = OnboardingPagePresentation(page, locale: locale)
                #expect(!presentation.title.isEmpty)
                #expect(!presentation.message.isEmpty)
                #expect(!presentation.symbolName.isEmpty)
                #expect(!presentation.primary.title.isEmpty)
                let paragraphs = [presentation.detail, presentation.footnote].compactMap { $0 }
                let texts = [presentation.title, presentation.message] + paragraphs
                    + presentation.points.flatMap { [$0.title, $0.detail] }
                for text in texts {
                    #expect(!text.contains(".com") && !text.contains("http"), "No server names: \(text)")
                }
            }
        }
    }
}
