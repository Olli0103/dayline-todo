import XCTest

#if os(iOS)
/// The system's accessibility audit on the main iPhone screens (WP-61, issue #32), on the
/// English fixture data: every element VoiceOver reaches has a description, so no button
/// reads only "button" and no image only its file name (docs/design.md, "Design
/// acceptance"). The audit runs on what is on screen; the device checklist in
/// docs/acceptance/m6.md covers the full VoiceOver walk-through, contrast and the largest
/// text size by hand.
///
/// The lists are opened through the shell the device shows (issue #413): a tab on every
/// iPhone and the folded iPhone Duo, a row of the system sidebar at regular width (the
/// open Duo, an iPad). Before, the tests looked for a tab for five seconds and then tapped
/// any button with the tab's name, whether or not one was there, and on a busy simulator
/// the first tab was looked for before the shell was up. Each audit also checks that the app is still in front before and after it runs,
/// so a lost app is reported as that, with the screen it was lost on.
final class AccessibilityAuditTests: XCTestCase {
    override func setUp() {
        // Every issue of a screen is listed, not only the first.
        continueAfterFailure = true
    }

    @MainActor
    func testTodayAndInboxAreDescribed() throws {
        let app = XCUIApplication.launchWithFixtures()
        waitForToday(in: app)
        try audit(app, "Today")

        guard open(.inbox, in: app) != nil else { return }
        waitUntil("Inbox shows its tasks", in: app) { element("task-row-fixture-en-buy-milk", in: app).exists }
        try audit(app, "Inbox")
    }

    @MainActor
    func testUpcomingAndProjectsAreDescribed() throws {
        let app = XCUIApplication.launchWithFixtures()
        // The shell is up once Today shows its rows; only then is a tab or a sidebar row
        // looked for.
        waitForToday(in: app)
        guard open(.upcoming, in: app) != nil else { return }
        waitUntil("Upcoming shows its week strip", in: app) { element("upcoming-week-strip", in: app).exists }
        try audit(app, "Upcoming")

        guard open(.projects, in: app) != nil else { return }
        waitUntil("Projects shows Completed", in: app) { element("projects-completed-row", in: app).exists }
        try audit(app, "Projects")
    }

    @MainActor
    func testTaskDetailIsDescribed() throws {
        let app = XCUIApplication.launchWithFixtures()
        waitForToday(in: app)
        guard open(.inbox, in: app) != nil else { return }
        let row = element("task-row-fixture-en-buy-milk", in: app)
        waitUntil("Inbox shows its tasks", in: app) { row.exists }
        row.tap()
        XCTAssertTrue(element("task-title-field", in: app).waitForExistence(timeout: 5))
        try audit(app, "Task detail")
    }

    @MainActor
    func testQuickAddIsDescribed() throws {
        let draftCleanup = addQuickAddDraftCleanup()
        let app = XCUIApplication.launchWithFixtures()
        let title = tapAddTask(in: app)
        try audit(app, "Quick Add")

        app.buttons["quick-add-cancel"].firstMatch.tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 5), "An unedited draft closes at once")
        draftCleanup.draftWasDiscarded()
    }

    @MainActor
    func testSettingsIsDescribed() throws {
        let app = XCUIApplication.launchWithFixtures()
        let account = app.buttons["account-button"].firstMatch
        XCTAssertTrue(account.waitForExistence(timeout: 10))
        account.tap()
        XCTAssertTrue(app.buttons["settings-close"].firstMatch.waitForExistence(timeout: 5), "Settings opens")
        try audit(app, "Settings")
    }

    // MARK: - Helpers

    /// Runs the audit for missing descriptions on what `app` shows, as an activity named
    /// after the screen; the audit fails the test for each issue, naming the element.
    ///
    /// Issues of the system keyboard are not the app's (issue #319): on some simulator
    /// clones the keyboard's QuickType suggestion cells (`TUIPredictionViewCell`) have no
    /// description while Quick Add shows the keyboard. Such an issue is attached to the
    /// activity and ignored; every issue of the app's own elements still fails the test.
    ///
    /// The app has to be in front before and after the audit (issue #413): an audit that
    /// loses the app (a crash, or the app leaving the foreground) fails as that, naming the
    /// screen and the app's state, and an audit that could not run attaches its error.
    @MainActor
    private func audit(_ app: XCUIApplication, _ screen: String) throws {
        try XCTContext.runActivity(named: "Accessibility audit: \(screen)") { activity in
            XCTAssertEqual(
                app.state, .runningForeground,
                "The app is in front before the audit of \(screen) (state \(app.state.rawValue))")
            do {
                try app.performAccessibilityAudit(for: [.sufficientElementDescription]) { issue in
                    guard Self.belongsToSystemKeyboard(issue, in: app) else { return false }
                    let note = XCTAttachment(
                        string: "\(issue.compactDescription)\n\(issue.detailedDescription)\n"
                            + (issue.element?.debugDescription ?? "no element"))
                    note.name = "Ignored: an issue of the system keyboard (issue #319)"
                    note.lifetime = .keepAlways
                    activity.add(note)
                    return true
                }
            } catch {
                let note = XCTAttachment(
                    string: "The audit of \(screen) could not run: \(error)\nApp state: \(app.state.rawValue)")
                note.name = "Audit error: \(screen)"
                note.lifetime = .keepAlways
                activity.add(note)
                throw error
            }
            XCTAssertEqual(
                app.state, .runningForeground,
                "The app is still in front after the audit of \(screen) (state \(app.state.rawValue))")
        }
    }

    /// Waits until Today, where every launch starts, shows its first fixture row: the
    /// shell is up and its lists have loaded.
    @MainActor
    private func waitForToday(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        waitUntil("Today shows its tasks after the launch", in: app, file: file, line: line) {
            element("task-row-fixture-en-call-plumber", in: app).exists
        }
    }

    /// A list the shell opens from its tab bar, or from its sidebar in the wide layout.
    private enum ShellList {
        case inbox, upcoming, projects

        /// The tab's name.
        var tab: String {
            switch self {
            case .inbox: "Inbox"
            case .upcoming: "Upcoming"
            case .projects: "Projects"
            }
        }

        /// The identifier of the list's tab in the regular-width layout
        /// (`WideSidebarLayout`), in its sidebar or, with the sidebar hidden, its tab bar.
        var sidebarRow: String {
            switch self {
            case .inbox: "wide-sidebar-inbox"
            case .upcoming: "wide-sidebar-upcoming"
            case .projects: "wide-sidebar-projects"
            }
        }
    }

    /// The shell the app shows: the iPhone's tab bar, or the regular-width layout with its
    /// sidebar.
    private enum Shell {
        case tabs, sidebar
    }

    /// Opens `list` through the shell on screen: taps its row of the regular-width layout,
    /// or else its tab. A tab
    /// is looked for in the tab bar first and then, as before, as any button with its name.
    /// Waits until one of them shows and fails, with the screen attached, when none does.
    /// - Returns: The shell, or `nil` (with a recorded failure) when nothing to tap showed.
    @MainActor
    private func open(
        _ list: ShellList, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) -> Shell? {
        let tab = app.tabBars.buttons[list.tab]
        let named = app.buttons[list.tab].firstMatch
        let sidebar = element(list.sidebarRow, in: app)
        guard
            waitUntil("The \(list.tab) tab or the sidebar shows", in: app, file: file, line: line, {
                sidebar.exists || tab.exists || named.exists
            })
        else { return nil }
        // The sidebar first: its rows can be buttons with a tab's name too.
        if sidebar.exists {
            sidebar.tap()
            return .sidebar
        }
        (tab.exists ? tab : named).tap()
        return .tabs
    }

    /// Class names of the system keyboard's views as they appear in an audit issue's
    /// description (the QuickType bar's `TUIPredictionView…`, the keyboard's `UIKeyboard…`
    /// and `UIKB…`); no element of the app has such a name.
    private static let keyboardClassPrefixes = ["TUIPrediction", "UIKeyboard", "UIKB"]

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

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
#endif
