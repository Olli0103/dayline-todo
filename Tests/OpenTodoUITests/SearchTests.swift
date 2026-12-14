import XCTest

#if os(iOS)
/// iPhone Search (WP-36) on the English fixture data: "Go to" and the on-device line
/// for a blank query; the search field shown as soon as the tab opens (#129); results
/// grouped as tasks, then projects; and the last row,
/// "Add '…' as Task", opening Quick Add with the query as the title.
final class SearchTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testGroupsAndAddAsTaskPrefillsQuickAdd() throws {
        let draftCleanup = addQuickAddDraftCleanup()
        let app = launch()
        openSearchTab(in: app)

        // Blank query: projects to go to, and what Search sends (nothing).
        XCTAssertTrue(element("search-go-to", in: app).waitForExistence(timeout: 10), "A blank query offers Go to")
        XCTAssertTrue(element("search-project-fixture-en-project-home", in: app).exists)
        XCTAssertTrue(element("search-on-device", in: app).exists, "The on-device line is shown")

        // The field is there when the tab opens: no tapping the tab again, no pulling the
        // list down (issue #129).
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "The Search tab shows its search field")
        XCTAssertTrue(field.isHittable, "The search field is visible without pulling the list down")
        if !hasKeyboardFocus(field) { field.tap() }
        // Key delivery and rendering the groups are separate. On a busy runner
        // the first accessibility query after typing took over 20 seconds.
        app.typeText("garden")
        waitForValue("garden", of: field, timeout: 30, "The search field received the complete query")

        // A single accessibility query took 27 s on CI. Read each result state
        // once so labels and positions come from the same layout.
        var results: [String: any XCUIElementSnapshot] = [:]
        waitUntil("The matching task, project and Add as Task row appear together", in: app, timeout: 30) {
            guard let screen = try? app.snapshot() else { return false }
            results = self.searchElements(in: screen)
            return results["search-group-tasks"] != nil && results["search-group-projects"] != nil
                && results["task-row-fixture-en-paint-shed"] != nil
                && results["search-project-fixture-en-project-garden"] != nil
                && results["search-add-task"] != nil
        }
        let tasks = try XCTUnwrap(results["search-group-tasks"])
        let projects = try XCTUnwrap(results["search-group-projects"])
        let add = try XCTUnwrap(results["search-add-task"])
        XCTAssertEqual(tasks.label, "Tasks", "VoiceOver reads the group's name")
        XCTAssertEqual(projects.label, "Projects")
        XCTAssertLessThan(tasks.frame.minY, projects.frame.minY, "Tasks come before projects")
        XCTAssertEqual(add.elementType, .button)
        XCTAssertEqual(add.label, "Add “garden” as Task")
        XCTAssertLessThan(projects.frame.minY, add.frame.minY, "Add as task is the last row")
        app.buttons["search-add-task"].firstMatch.tap()

        let title = element("quick-add-title", in: app)
        XCTAssertTrue(title.waitForExistence(timeout: 5), "Quick Add opens")
        waitForValue("garden", of: title, "The title is the query")

        // Leave nothing behind: the prefilled draft counts as edited.
        app.buttons["quick-add-cancel"].tap()
        let discard = app.buttons["Discard"].firstMatch
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        discard.tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 5))
        draftCleanup.draftWasDiscarded()
    }

    // MARK: - Helpers

    /// Keep the first match for each identifier, as in the live element queries.
    @MainActor
    private func searchElements(in screen: any XCUIElementSnapshot) -> [String: any XCUIElementSnapshot] {
        var elements: [String: any XCUIElementSnapshot] = [:]
        var pending = [screen]
        while let node = pending.popLast() {
            if !node.identifier.isEmpty, elements[node.identifier] == nil {
                elements[node.identifier] = node
            }
            pending.append(contentsOf: node.children.reversed())
        }
        return elements
    }

    /// English fixture data on Today, with no search text or draft from an earlier run.
    @MainActor
    private func launch() -> XCUIApplication {
        .launchWithFixtures()
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// Selects the Search tab: its tab bar button, the search field the system may show
    /// in the tab bar in its place, or the Search button beside the bar (iPhone Duo
    /// folded) and the sidebar's Search row (regular width), which are buttons outside a
    /// tab bar.
    @MainActor
    private func openSearchTab(in app: XCUIApplication) {
        let tab = app.tabBars.buttons["Search"]
        if tab.waitForExistence(timeout: 10) {
            tab.tap()
        } else if app.searchFields.firstMatch.exists {
            app.searchFields.firstMatch.tap()
        } else {
            app.buttons["Search"].firstMatch.tap()
        }
    }

    @MainActor
    private func hasKeyboardFocus(_ element: XCUIElement) -> Bool {
        (element.value(forKey: "hasKeyboardFocus") as? Bool) ?? false
    }
}
#endif
