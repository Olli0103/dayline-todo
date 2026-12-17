import Foundation
import OpenTodoModel

/// The texts, symbols and buttons of one onboarding page (issue #193, docs/design.md
/// "Onboarding"). Pure, so the wording and the VoiceOver texts are tested on Linux;
/// ``OnboardingPageView`` lays it out.
public struct OnboardingPagePresentation: Hashable, Sendable {
    /// One of the welcome page's three short points.
    public struct Point: Hashable, Sendable, Identifiable {
        public var symbolName: String
        public var title: String
        public var detail: String

        public var id: String { symbolName }

        /// What VoiceOver reads for the point: title, then detail.
        public var accessibilityLabel: String { "\(title), \(detail)" }
    }

    /// One of the page's buttons.
    public struct Button: Hashable, Sendable {
        public var action: OnboardingAction
        public var title: String
        /// The UI tests' identifier.
        public var identifier: String
    }

    public var page: OnboardingPage
    /// The large symbol above the title (decorative; VoiceOver skips it).
    public var symbolName: String
    public var title: String
    public var message: String
    /// A second paragraph under the message, if any.
    public var detail: String?
    public var points: [Point]
    /// The prominent button.
    public var primary: Button
    /// The second button, if any.
    public var secondary: Button?
    /// A line under the buttons that says what the second button does.
    public var footnote: String?
    /// The title of the link to the privacy policy, on the welcome page only.
    public var privacyPolicyTitle: String?
    /// The title of Close, offered when the pages were opened again from Settings.
    public var closeTitle: String

    /// - Parameters:
    ///   - page: The page.
    ///   - actions: The page's actions, primary first (``OnboardingModel/actions(on:)``);
    ///     the welcome page offers Done instead of Continue when it was opened again
    ///     from Settings while signed in.
    ///   - locale: The language and region of the texts.
    public init(_ page: OnboardingPage, actions: [OnboardingAction]? = nil, locale: Locale = .current) {
        let text = Localizer(locale: locale)
        self.page = page
        closeTitle = text(.onboardingClose)
        let actions = actions ?? Self.defaultActions(page)
        let buttons = (actions.isEmpty ? [.continue] : actions).map { action in
            Button(action: action, title: Self.title(of: action, text), identifier: "onboarding.\(action)")
        }
        primary = buttons[0]
        secondary = buttons.dropFirst().first
        privacyPolicyTitle = page == .welcome ? text(.onboardingPrivacyPolicy) : nil
        switch page {
        case .welcome:
            symbolName = "sun.horizon.fill"
            title = text(.onboardingWelcomeTitle)
            message = text(.onboardingWelcomeMessage)
            detail = nil
            points = [
                Point(
                    symbolName: "lock.shield", title: text(.onboardingPrivacyTitle),
                    detail: text(.onboardingPrivacyDetail)),
                Point(
                    symbolName: "arrow.triangle.2.circlepath", title: text(.onboardingOfflineTitle),
                    detail: text(.onboardingOfflineDetail)),
                Point(
                    symbolName: "plus.circle", title: text(.onboardingCaptureTitle),
                    detail: text(.onboardingCaptureDetail)),
            ]
            footnote = nil
        case .connect:
            symbolName = "server.rack"
            title = text(.onboardingConnectTitle)
            message = text(.onboardingConnectMessage)
            detail = text(.onboardingConnectDetail)
            points = []
            footnote = secondary?.action == .tryDemo ? text(.onboardingDemoFootnote) : nil
        case .demoReady:
            symbolName = "checklist"
            title = text(.onboardingDemoTitle)
            message = text(.onboardingDemoMessage)
            detail = text(.onboardingDemoDetail)
            points = []
            footnote = nil
        }
    }

    /// The first run's buttons of `page`.
    static func defaultActions(_ page: OnboardingPage) -> [OnboardingAction] {
        switch page {
        case .welcome: [.continue]
        case .connect: [.connectServer, .tryDemo]
        case .demoReady: [.startDemo]
        }
    }

    private static func title(of action: OnboardingAction, _ text: Localizer) -> String {
        switch action {
        case .continue: text(.onboardingContinue)
        case .done: text(.onboardingDone)
        case .connectServer: text(.onboardingConnectServer)
        case .tryDemo: text(.onboardingTryDemo)
        case .startDemo: text(.onboardingStartDemo)
        }
    }
}

/// What the sign-in flow offers besides a server when it shows because no account is signed
/// in, as after a sign-out (audit I-6): the first run's Try the Demo Data with its footnote
/// (the Connect page) and its link to the privacy policy (the welcome page), in the same
/// words.
public struct SignInAlternativesPresentation: Hashable, Sendable {
    public var tryDemoTitle: String
    /// What the demo data is, under the button.
    public var tryDemoFootnote: String
    public var privacyPolicyTitle: String

    public init(locale: Locale = .current) {
        let text = Localizer(locale: locale)
        tryDemoTitle = text(.onboardingTryDemo)
        tryDemoFootnote = text(.onboardingDemoFootnote)
        privacyPolicyTitle = text(.onboardingPrivacyPolicy)
    }
}
