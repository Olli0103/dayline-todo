import XCTest

/// What an accessibility audit does with the issues it finds.
enum AuditOutcome {
    /// Every issue of the app's own elements fails the test.
    case required
    /// Issues are written to the log and attached to the result, and the test passes. For a
    /// check whose first findings nobody has sorted yet: the system's contrast and hit
    /// region checks also judge parts the app doesn't draw (the tab bar, glass, the
    /// toolbar), so a screen can have issues that are no defect of the app. Once a screen's
    /// findings are fixed or explained, its audit becomes ``required``.
    ///
    /// With `OPENTODO_ACCESSIBILITY_AUDIT=strict` in the test runner's environment
    /// (`TEST_RUNNER_OPENTODO_ACCESSIBILITY_AUDIT=strict` in front of `xcodebuild`) these
    /// issues fail the test too. docs/workflow.md, "Accessibility audits".
    case reported

    static var isStrict: Bool {
        ProcessInfo.processInfo.environment["OPENTODO_ACCESSIBILITY_AUDIT"] == "strict"
    }
}

/// The language an audit launches the app in. The fixture data follows it
/// (`FixtureScenario`), so the rows have other identifiers.
enum AuditLanguage: String {
    case english = "en"
    case german = "de"

    /// The launch defaults; they replace the standard English ones
    /// (``AppLaunchArguments/standardDefaults``).
    var launchDefaults: KeyValuePairs<String, String> {
        switch self {
        case .english: ["AppleLanguages": "(en)", "AppleLocale": "en_US"]
        case .german: ["AppleLanguages": "(de)", "AppleLocale": "de_DE"]
        }
    }

    /// The row of a fixture task, for example `task-row-fixture-de-buy-milk`.
    func row(_ task: String) -> String { "task-row-fixture-\(rawValue)-\(task)" }
}

extension XCTestCase {
    /// Runs the system's accessibility audit for `types` on what `app` shows, as an activity
    /// named after the screen.
    ///
    /// Issues of the system keyboard are not the app's (issue #319): on some simulator
    /// clones the keyboard's QuickType suggestion cells (`TUIPredictionViewCell`) have no
    /// description while Quick Add shows the keyboard. Such an issue is attached to the
    /// activity and ignored, whatever the outcome.
    ///
    /// The app has to be in front before and after the audit (issue #413): an audit that
    /// loses the app (a crash, or the app leaving the foreground) fails as that, naming the
    /// screen and the app's state, and an audit that could not run attaches its error. Both
    /// fail the test with either outcome.
    @MainActor
    func audit(
        _ app: XCUIApplication, _ screen: String, for types: XCUIAccessibilityAuditType,
        outcome: AuditOutcome = .required
    ) throws {
        try XCTContext.runActivity(named: "Accessibility audit: \(screen)") { activity in
            XCTAssertEqual(
                app.state, .runningForeground,
                "The app is in front before the audit of \(screen) (state \(app.state.rawValue))")
            var reported: [String] = []
            do {
                try app.performAccessibilityAudit(for: types) { issue in
                    if Self.belongsToSystemKeyboard(issue, in: app) {
                        activity.attach(
                            Self.description(of: issue), named: "Ignored: an issue of the system keyboard (issue #319)")
                        return true
                    }
                    guard outcome == .reported, !AuditOutcome.isStrict else { return false }
                    reported.append(Self.description(of: issue))
                    return true
                }
            } catch {
                activity.attach(
                    "The audit of \(screen) could not run: \(error)\nApp state: \(app.state.rawValue)",
                    named: "Audit error: \(screen)")
                throw error
            }
            if !reported.isEmpty {
                // The log as well: the Mac's result bundle is deleted, its log is kept
                // (scripts/ci/mac-ui-tests.sh).
                print("OpenTodoUITests: accessibility audit of \(screen): \(reported.count) issue(s), not failing")
                for issue in reported {
                    print("OpenTodoUITests:   \(issue.replacingOccurrences(of: "\n", with: " | "))")
                }
                activity.attach(
                    reported.joined(separator: "\n\n"), named: "Reported: \(reported.count) issue(s) of \(screen)")
            }
            XCTAssertEqual(
                app.state, .runningForeground,
                "The app is still in front after the audit of \(screen) (state \(app.state.rawValue))")
        }
    }

    /// The issue and the element it is about, as text.
    @MainActor
    private static func description(of issue: XCUIAccessibilityAuditIssue) -> String {
        var lines = [issue.compactDescription, issue.detailedDescription]
        if let element = issue.element, element.exists {
            lines.append("\"\(element.label)\", identifier \"\(element.identifier)\", frame \(element.frame)")
        } else {
            lines.append("no element")
        }
        return lines.joined(separator: "\n")
    }

    /// Class names of the system keyboard's views as they appear in an audit issue's
    /// description (the QuickType bar's `TUIPredictionView…`, the keyboard's `UIKeyboard…`
    /// and `UIKB…`); no element of the app has such a name.
    private static var keyboardClassPrefixes: [String] { ["TUIPrediction", "UIKeyboard", "UIKB"] }

    /// `true` when `issue` is about an element of the system keyboard: its description
    /// names a keyboard class, or its element is a descendant of the keyboard (the same
    /// type at the same place).
    @MainActor
    private static func belongsToSystemKeyboard(_ issue: XCUIAccessibilityAuditIssue, in app: XCUIApplication) -> Bool {
        let described = issue.compactDescription + " " + issue.detailedDescription
        if keyboardClassPrefixes.contains(where: { described.contains($0) }) { return true }
        let keyboard = app.keyboards.firstMatch
        guard let element = issue.element, element.exists, keyboard.exists else { return false }
        let frame = element.frame
        guard !frame.isEmpty else { return false }
        return keyboard.descendants(matching: element.elementType).allElementsBoundByIndex.contains {
            $0.frame == frame
        }
    }
}

extension XCTActivity {
    /// Attaches `text` and keeps it when the test passes.
    @MainActor
    fileprivate func attach(_ text: String, named name: String) {
        let note = XCTAttachment(string: text)
        note.name = name
        note.lifetime = .keepAlways
        add(note)
    }
}

#if os(iOS)
/// A list the shell opens from its tab bar, or from its sidebar in the wide layout.
enum AuditList: String {
    case inbox, upcoming, projects

    /// The tab's name.
    func tab(in language: AuditLanguage) -> String {
        switch (self, language) {
        case (.inbox, .english): "Inbox"
        case (.inbox, .german): "Eingang"
        case (.upcoming, .english): "Upcoming"
        case (.upcoming, .german): "Demnächst"
        case (.projects, .english): "Projects"
        case (.projects, .german): "Projekte"
        }
    }

    /// The identifier of the list's tab in the regular-width layout (`WideSidebarLayout`),
    /// in its sidebar or, with the sidebar hidden, its tab bar.
    var sidebarRow: String { "wide-sidebar-\(rawValue)" }

    /// What shows once the list is on screen.
    func landmark(in language: AuditLanguage) -> String {
        switch self {
        case .inbox: language.row("buy-milk")
        case .upcoming: "upcoming-week-strip"
        case .projects: "projects-completed-row"
        }
    }
}

extension XCTestCase {
    /// Launches the app in `language` and waits until Today, where every launch starts,
    /// shows its first fixture row: the shell is up and its lists have loaded.
    /// - Returns: The app, or `nil` (with a recorded failure) when Today never showed.
    @MainActor
    func launchForAudit(
        in language: AuditLanguage = .english, file: StaticString = #filePath, line: UInt = #line
    ) -> XCUIApplication? {
        let app = XCUIApplication.launchWithFixtures(defaults: language.launchDefaults)
        let isUp = waitUntil("Today shows its tasks after the launch", in: app, file: file, line: line) {
            auditElement(language.row("call-plumber"), in: app).exists
        }
        return isUp ? app : nil
    }

    /// Opens `list` through the shell on screen and waits for its content: taps its row of
    /// the regular-width layout, or else its tab. A tab is looked for in the tab bar first
    /// and then as any button with its name.
    /// - Returns: Whether the list shows; `false` comes with a recorded failure and the
    ///   screen attached.
    @MainActor
    func openForAudit(
        _ list: AuditList, in app: XCUIApplication, language: AuditLanguage = .english,
        file: StaticString = #filePath, line: UInt = #line
    ) -> Bool {
        let name = list.tab(in: language)
        let tab = app.tabBars.buttons[name]
        let named = app.buttons[name].firstMatch
        let sidebar = auditElement(list.sidebarRow, in: app)
        guard
            waitUntil("The \(name) tab or the sidebar shows", in: app, file: file, line: line, {
                sidebar.exists || tab.exists || named.exists
            })
        else { return false }
        // The sidebar first: its rows can be buttons with a tab's name too.
        if sidebar.exists {
            sidebar.tap()
        } else {
            (tab.exists ? tab : named).tap()
        }
        return waitUntil("\(name) shows its content", in: app, file: file, line: line) {
            auditElement(list.landmark(in: language), in: app).exists
        }
    }

    /// Opens the detail of the Inbox's first fixture task.
    @MainActor
    func openTaskDetailForAudit(in app: XCUIApplication, language: AuditLanguage = .english) -> Bool {
        guard openForAudit(.inbox, in: app, language: language) else { return false }
        auditElement(language.row("buy-milk"), in: app).tap()
        return waitUntil("The task's detail opens", in: app) { auditElement("task-title-field", in: app).exists }
    }

    /// Opens Settings from the account button.
    @MainActor
    func openSettingsForAudit(in app: XCUIApplication) -> Bool {
        let account = app.buttons["account-button"].firstMatch
        guard waitUntil("The account button shows", in: app, { account.exists }) else { return false }
        account.tap()
        return waitUntil("Settings opens", in: app) { app.buttons["settings-close"].firstMatch.exists }
    }

    @MainActor
    func auditElement(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
#endif
