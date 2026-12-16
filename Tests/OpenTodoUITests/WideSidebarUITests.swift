import XCTest

#if os(iOS)
/// The shell's regular-width layout (`WideSidebarLayout`, issue #314) on a device that
/// shows it: an open iPhone Duo. On the English fixture data: the sidebar keeps its rows
/// while it scrolls, a hidden sidebar leaves the five tabs of the iPhone in the tab bar,
/// a list's rows and a task's detail stand beside the sidebar, and the circle completes a
/// task there.
///
/// XCUITest cannot open a folded iPhone Duo, so a test that finds the tab bar turns the
/// device to landscape, where the largest iPhones have regular width too, and is skipped
/// when the layout still is not on screen (an iPhone that is compact both ways, the Duo
/// folded): `PhoneShellUITests` covers the tab bar's layout.
final class WideSidebarUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    override func tearDown() async throws {
        XCUIDevice.shared.orientation = .portrait
    }

    /// The footer is pinned independently of the groups and their open state.
    @MainActor
    func testSidebarKeepsItsRowsWhileItScrolls() throws {
        let app = try launchWide()
        let home = element("wide-sidebar-project-fixture-en-project-home", in: app)
        XCTAssertTrue(home.waitForExistence(timeout: 10))
        let trash = element("wide-sidebar-trash", in: app)
        XCTAssertTrue(trash.isHittable)
        let bottom = trash.frame.midY
        let point = sidebarPoint(in: app)
        let archive = element("wide-group-archived", in: app)
        let inbox = element("wide-sidebar-inbox", in: app)
        for _ in 0..<8 where !archive.isHittable { drag(from: point, by: -160) }
        XCTAssertTrue(archive.exists)
        XCTAssertTrue(element("wide-sidebar-completed", in: app).isHittable)
        XCTAssertTrue(element("sidebar-help", in: app).isHittable)
        XCTAssertEqual(trash.frame.midY, bottom, accuracy: 1)
        for _ in 0..<8 where !inbox.isHittable { drag(from: point, by: 160) }
        XCTAssertTrue(inbox.isHittable)
        XCTAssertTrue(home.exists)
        trash.tap()
        waitUntil("Trash opens", in: app) { trash.isSelected }
    }

    /// With the sidebar hidden, its rows are gone and the list stays; where the system
    /// then shows a tab bar, it has the five tabs of the iPhone, not one per project and
    /// label. Showing the sidebar again brings every row back.
    @MainActor
    func testHidingTheSidebarKeepsTheListAndBringsTheRowsBack() throws {
        let app = try launchWide()
        let home = element("wide-sidebar-project-fixture-en-project-home", in: app)
        XCTAssertTrue(home.waitForExistence(timeout: 10), "The sidebar lists the projects")
        let row = element("task-row-fixture-en-electricity-bill", in: app)

        try sidebarToggle(in: app).tap()
        waitUntil("The sidebar goes away", in: app) { !home.exists }
        XCTAssertTrue(row.exists, "Today stays in the list column")
        let tabBar = app.tabBars.firstMatch
        if tabBar.waitForExistence(timeout: 2) {
            let tabs = tabBar.buttons.allElementsBoundByIndex.map(\.label)
            attach(tabs.joined(separator: " | "), named: "Tabs with the sidebar hidden")
            for name in ["Inbox", "Today", "Upcoming", "Projects", "Search"] {
                XCTAssertTrue(tabs.contains { $0.hasPrefix(name) }, "\(name) is a tab; the tab bar has \(tabs)")
            }
            XCTAssertEqual(tabs.count, 5, "Only the iPhone's five tabs; the tab bar has \(tabs)")
        }

        try sidebarToggle(in: app).tap()
        waitUntil("The sidebar comes back with its projects", in: app) { home.exists }
        let inbox = element("wide-sidebar-inbox", in: app)
        XCTAssertTrue(inbox.waitForExistence(timeout: 5), "The Inbox is back in the sidebar")
        // The sidebar creates rows lazily. Reveal the second project on a short landscape screen.
        let work = element("wide-sidebar-project-fixture-en-project-work", in: app)
        let point = sidebarPoint(in: app)
        for _ in 0..<4 where !isOnScreen(work, in: app) { drag(from: point, by: -160) }
        XCTAssertTrue(isOnScreen(work, in: app), "Work is back in the sidebar")
    }

    /// A list's rows start after the sidebar, and the circle completes the task: the row
    /// leaves and Undo brings it back.
    @MainActor
    func testRowsStandBesideTheSidebarAndCompleteFromTheCircle() throws {
        let app = try launchWide()
        let sidebarRow = element("wide-sidebar-today", in: app)
        let row = element("task-row-fixture-en-electricity-bill", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        let circle = row.buttons.matching(identifier: "completion-button").firstMatch
        let title = row.staticTexts["Pay the electricity bill"].firstMatch

        // The row's cell reaches under the floating sidebar (its background does); what
        // the row shows starts after the sidebar's rows.
        attach(
            "sidebar row \(sidebarRow.frame), task row \(row.frame), circle \(circle.frame), title \(title.frame)",
            named: "Frames beside the sidebar")
        // A flush circle still clears the sidebar row by its own 16–20 pt inset.
        // Measure the centre so the button's larger hit target doesn't affect the gap.
        // Allow 16 pt on either side of the divider plus the 12 pt circle radius.
        XCTAssertGreaterThanOrEqual(
            circle.frame.midX - sidebarRow.frame.maxX, 44,
            "The completion circle needs a margin inside the list column")
        XCTAssertTrue(circle.isHittable, "The circle can be tapped")

        circle.tap()
        let undo = app.buttons["undo-button"].firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 5), "Completing offers Undo in the Add Task bar")
        XCTAssertTrue(row.waitForNonExistence(timeout: 5), "The completed task leaves Today")
        XCTAssertTrue(sidebarRow.exists, "The sidebar stays")

        undo.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Undo brings the task back")
    }

    /// Changing lists keeps the completion circles in the same column, including
    /// under Upcoming's week strip. Compare centres to ignore the expanded hit areas.
    @MainActor
    func testCompletionCirclesStayAlignedAcrossLists() throws {
        let app = try launchWide()
        func circle(_ task: String) -> XCUIElement {
            element("task-row-fixture-en-\(task)", in: app)
                .buttons.matching(identifier: "completion-button").firstMatch
        }

        let today = circle("electricity-bill")
        XCTAssertTrue(today.waitForExistence(timeout: 10))
        let centre = today.frame.midX
        for (list, task) in [("inbox", "buy-milk"), ("upcoming", "prepare-slides")] {
            let tab = element("wide-sidebar-\(list)", in: app)
            waitUntil("The \(list) sidebar row is ready", in: app) { tab.isHittable }
            tab.tap()
            let button = circle(task)
            waitUntil("The \(list) circle lines up with Today", in: app) {
                button.exists && abs(button.frame.midX - centre) <= 1
            }
        }
    }

    /// A task's detail opens in the list column, beside the sidebar and no narrower than
    /// the space there allows, and Back returns to the list.
    @MainActor
    func testTaskDetailOpensBesideTheSidebar() throws {
        let app = try launchWide()
        let sidebarRow = element("wide-sidebar-today", in: app)
        let row = element("task-row-fixture-en-electricity-bill", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        // Measure the list between its first control and the trailing toolbar item.
        // Window edges include the landscape safe area beyond the trailing control.
        let circle = row.buttons.matching(identifier: "completion-button").firstMatch
        XCTAssertTrue(circle.waitForExistence(timeout: 5))
        let contentStart = circle.frame.minX
        XCTAssertGreaterThan(contentStart, sidebarRow.frame.maxX)
        let account = app.buttons["account-button"].firstMatch
        XCTAssertTrue(account.waitForExistence(timeout: 5))
        let trailing = account.frame
        let column = trailing.maxX - contentStart
        XCTAssertGreaterThan(column, app.frame.width / 2, "The list has the wider column")
        row.staticTexts["Pay the electricity bill"].firstMatch.tap()

        let title = element("task-title-field", in: app)
        waitUntil("The detail opens", in: app) { title.exists }
        attach(
            "window \(app.frame), sidebar \(sidebarRow.frame), start \(contentStart), end \(trailing), title \(title.frame)",
            named: "Detail frames beside the sidebar")
        XCTAssertTrue(sidebarRow.exists, "The sidebar stays beside the detail")
        XCTAssertGreaterThan(
            title.frame.minX, sidebarRow.frame.maxX,
            "The title (\(title.frame)) starts after the sidebar's row (\(sidebarRow.frame))")
        XCTAssertGreaterThan(title.frame.minX, contentStart, "The title leaves room for the completion circle")
        // The form is at most 672 pt wide (its readable width) and otherwise fills the
        // column but for its margins and the circle before the title.
        XCTAssertGreaterThan(
            title.frame.width, min(column, 672) - 160,
            "The title (\(title.frame)) uses the space beside the sidebar (\(Int(column)) pt)")

        if column <= 672 {
            XCTAssertGreaterThanOrEqual(title.frame.maxX, trailing.minX, "The title reaches the trailing toolbar item")
        }
        goBack(in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Back returns to Today")
    }

    /// A label chosen in the sidebar is the stored list of the next launch. The sidebar's
    /// labels load after the first layout, so for a moment the chosen tab is one the tab
    /// view does not have yet: the app starts all the same and shows the label's list.
    @MainActor
    func testRelaunchKeepsTheLabelChosenInTheSidebar() throws {
        let app = try launchWide()
        let label = element("wide-sidebar-label-fixture-en-label-errands", in: app)
        let home = element("wide-sidebar-project-fixture-en-project-home", in: app)
        XCTAssertTrue(home.waitForExistence(timeout: 10), "The sidebar lists the projects")
        let sidebar = sidebarPoint(in: app)
        let group = element("wide-group-labels", in: app)
        for _ in 0..<8 where !group.isHittable { drag(from: sidebar, by: -160) }
        XCTAssertTrue(group.isHittable)
        XCTAssertFalse(label.exists)
        group.tap()
        XCTAssertTrue(label.waitForExistence(timeout: 5))
        XCTAssertTrue(home.exists)
        for _ in 0..<8 where !label.isHittable { drag(from: sidebar, by: -160) }
        XCTAssertTrue(isOnScreen(label, in: app), "The sidebar lists the labels")
        label.tap()
        let title = app.navigationBars["Errands"].firstMatch
        waitUntil("The label's list opens", in: app) { title.exists || app.staticTexts["Errands"].exists }
        let today = element("task-row-fixture-en-electricity-bill", in: app)
        XCTAssertTrue(today.waitForNonExistence(timeout: 5), "Today left the list column")

        // As when the user swipes the app away: it leaves the foreground, then it is killed.
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(
            app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended,
            "The app went to the background")
        app.terminate()
        let relaunched = XCUIApplication.launchWithFixtures(resetsNavigation: false)

        let restored = element("wide-sidebar-label-fixture-en-label-errands", in: relaunched)
        waitUntil("The sidebar comes back with the label", in: relaunched) {
            restored.exists || element("wide-sidebar-today", in: relaunched).exists
        }
        XCTAssertEqual(relaunched.state, .runningForeground, "The app keeps running")
        XCTAssertFalse(
            element("task-row-fixture-en-electricity-bill", in: relaunched).waitForExistence(timeout: 3),
            "The label's list is restored, not Today")
    }

    /// Switching the workspace beside an open detail closes it and keeps Today; the Inbox's
    /// detail, out of sight, closes too, and switching back reopens neither.
    @MainActor
    func testWorkspaceSwitchClosesDetailsAndKeepsToday() throws {
        let app = try launchWide(defaults: ["OpenTodoFixtureScenario": "workspaces"])
        let title = element("task-title-field", in: app)
        let today = element("wide-sidebar-today", in: app)
        let inbox = element("wide-sidebar-inbox", in: app)
        let home = element("wide-sidebar-project-fixture-en-project-home", in: app)
        let work = element("wide-sidebar-project-fixture-en-project-work", in: app)
        for (list, task) in [(inbox, "buy-milk"), (today, "electricity-bill")] {
            waitUntil("The sidebar row above \(task) is ready", in: app) { list.isHittable }
            list.tap()
            let row = element("task-row-fixture-en-\(task)", in: app)
            waitUntil("The list shows \(task)", in: app) { row.exists && row.isHittable }
            row.staticTexts.firstMatch.tap()
            waitUntil("The detail of \(task) opens", in: app) { title.exists && !row.exists }
        }
        XCTAssertTrue(home.exists)

        switchWorkspace(to: "team", named: "Team", in: app)
        let report = element("task-row-fixture-en-expense-report", in: app)
        waitUntil("Today stays, at its root and with Team's tasks", in: app) {
            report.exists && !title.exists && work.exists && !home.exists
        }
        XCTAssertTrue(today.isSelected, "Every workspace has Today")
        inbox.tap()
        let offsite = element("task-row-fixture-en-plan-offsite", in: app)
        waitUntil("The Inbox is Team's", in: app) { offsite.exists }
        XCTAssertFalse(title.exists, "The Inbox doesn't reopen the previous workspace's detail")

        switchWorkspace(to: "personal", named: "Personal", in: app)
        for (list, task) in [(inbox, "buy-milk"), (today, "electricity-bill")] {
            list.tap()
            let row = element("task-row-fixture-en-\(task)", in: app)
            waitUntil("The list shows \(task) again", in: app) { row.exists }
            XCTAssertFalse(title.exists, "Switching back doesn't reopen \(task)")
        }
    }

    /// A project belongs to one workspace: switching away from it opens the Inbox, and the
    /// Projects row then starts at its own list.
    @MainActor
    func testWorkspaceSwitchLeavesTheOpenProjectForTheInbox() throws {
        let app = try launchWide(defaults: ["OpenTodoFixtureScenario": "workspaces"])
        let home = element("wide-sidebar-project-fixture-en-project-home", in: app)
        let inbox = element("wide-sidebar-inbox", in: app)
        let sidebar = sidebarPoint(in: app)
        XCTAssertTrue(home.waitForExistence(timeout: 10), "The sidebar lists the projects")
        for _ in 0..<8 where !home.isHittable { drag(from: sidebar, by: -160) }
        home.tap()
        waitUntil("Home is open", in: app) { home.isSelected }
        let switcher = element("workspace-switcher", in: app)
        for _ in 0..<8 where !switcher.isHittable { drag(from: sidebar, by: 160) }

        switchWorkspace(to: "team", named: "Team", in: app)
        let offsite = element("task-row-fixture-en-plan-offsite", in: app)
        waitUntil("The Inbox opens with Team's task", in: app) { offsite.exists && inbox.isSelected }
        XCTAssertFalse(home.exists, "Home isn't in Team")

        let projects = element("wide-sidebar-projects", in: app)
        for _ in 0..<8 where !projects.isHittable { drag(from: sidebar, by: -160) }
        projects.tap()
        waitUntil("Projects starts at its own list", in: app) {
            projects.isSelected && element("project-row-fixture-en-project-work", in: app).exists
        }
    }

    // MARK: - Helpers

    /// Launches on the fixtures and skips the test unless the regular-width layout shows.
    @MainActor
    private func launchWide(defaults: KeyValuePairs<String, String> = [:]) throws -> XCUIApplication {
        let app = XCUIApplication.launchWithFixtures(defaults: defaults)
        XCTAssertTrue(
            element("task-row-fixture-en-call-plumber", in: app).waitForExistence(timeout: 15),
            "Today shows its tasks after the launch")
        let sidebarRow = element("wide-sidebar-today", in: app)
        if !sidebarRow.waitForExistence(timeout: 3) {
            XCUIDevice.shared.orientation = .landscapeLeft
        }
        guard sidebarRow.waitForExistence(timeout: 5) else {
            throw XCTSkip("The regular-width layout is not on screen (compact width)")
        }
        return app
    }

    @MainActor
    private func sidebarToggle(in app: XCUIApplication) throws -> XCUIElement {
        let toggle = app.buttons["wide-sidebar-toggle"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        return toggle
    }

    /// A point of the sidebar that stays on screen while its rows scroll: the middle of
    /// the Today row as it stands after the launch.
    @MainActor
    private func sidebarPoint(in app: XCUIApplication) -> XCUICoordinate {
        let frame = element("wide-sidebar-today", in: app).frame
        return app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY))
    }

    /// Drags the sidebar's rows by `dy` points (negative: up), holding at the end so they
    /// do not glide on.
    @MainActor
    private func drag(from point: XCUICoordinate, by dy: CGFloat) {
        // An upward drag starts lower, so that it ends inside the sidebar too.
        let start = dy < 0 ? point.withOffset(CGVector(dx: 0, dy: 140)) : point
        start.press(
            forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: dy)), withVelocity: .slow,
            thenHoldForDuration: 0.3)
    }

    /// Whether `element` is in the hierarchy with its middle inside the window. The
    /// sidebar builds its rows lazily, so a row that is scrolled away may not exist.
    @MainActor
    private func isOnScreen(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        guard element.exists else { return false }
        let frame = element.frame
        return frame.height > 0 && frame.midY > app.frame.minY && frame.midY < app.frame.maxY
    }

    @MainActor
    private func attach(_ text: String, named name: String) {
        let attachment = XCTAttachment(string: text)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}

extension XCTestCase {
    /// Chooses a workspace of the `workspaces` fixtures in the switcher on screen (the
    /// sidebar's, or the Projects tab's) and waits for the menu to close. The caller checks
    /// the lists, which show whether the switch happened.
    @MainActor
    func switchWorkspace(
        to id: String, named name: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        let switcher = app.descendants(matching: .any).matching(identifier: "workspace-switcher").firstMatch
        waitUntil("The workspace switcher can be tapped", in: app, file: file, line: line) {
            switcher.exists && switcher.isHittable
        }
        switcher.tap()
        let item = app.buttons.matching(
            NSPredicate(
                format: "identifier == %@ OR label BEGINSWITH %@", "workspace-fixture-en-workspace-\(id)", "\(name),")
        ).firstMatch
        waitUntil("The menu lists \(name)", in: app, file: file, line: line) { item.exists && item.isHittable }
        item.tap()
        waitUntil("The menu closes after choosing \(name)", in: app, file: file, line: line) { !item.exists }
    }
}
#endif
