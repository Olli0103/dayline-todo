import XCTest

#if os(iOS)
/// Task trees on the iPhone (issue #148), English fixture data: completing the last open
/// subtask from a list offers to complete the parent too (Complete, Keep Open), and Delete
/// in the row's context menu and in the task detail, each with Undo.
final class TaskTreesTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testTodayOpensUndatedSubtask() {
        let app = launch()
        let toggle = element("subtasks-toggle-fixture-en-long-title", in: app)
        let child = element("task-row-fixture-en-label-boxes", in: app)
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        XCTAssertFalse(child.exists)
        toggle.tap()
        XCTAssertTrue(child.waitForExistence(timeout: 5))
        toggle.tap()
        XCTAssertTrue(child.waitForNonExistence(timeout: 5))
        toggle.tap()
        XCTAssertTrue(child.waitForExistence(timeout: 5))
        child.tap()
        let title = element("task-title-field", in: app)
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.value as? String, "Label the boxes")
    }

    @MainActor
    func testLastSubtaskOffersParentAndCompleteCompletesIt() {
        let app = launch()
        let (subtask, parent) = openHome(in: app)

        completeWithCheckmark(subtask)
        let complete = app.buttons["parent-offer-complete"].firstMatch
        checkTransientUI(complete, "Completing the last open subtask offers the parent") {
            let text = element("parent-offer-text", in: app)
            XCTAssertTrue(text.label.contains("Complete “Sort through the boxes"), text.label)
            XCTAssertTrue(app.buttons["parent-offer-keep-open"].firstMatch.exists, "Keep Open is offered too")
            XCTAssertTrue(parent.exists, "The parent is not completed by itself")
        }
        complete.tap()
        XCTAssertTrue(parent.waitForNonExistence(timeout: 5), "Complete completes the parent: it leaves Home")
        XCTAssertTrue(complete.waitForNonExistence(timeout: 5), "The offer goes away")
    }

    @MainActor
    func testKeepOpenLeavesParentOpen() {
        let app = launch()
        let (subtask, parent) = openHome(in: app)

        completeWithCheckmark(subtask)
        let keepOpen = app.buttons["parent-offer-keep-open"].firstMatch
        XCTAssertTrue(keepOpen.waitForExistence(timeout: 5), "The offer appears")
        keepOpen.tap()
        XCTAssertTrue(keepOpen.waitForNonExistence(timeout: 5), "Keep Open closes the offer")
        XCTAssertTrue(parent.exists, "The parent stays open")
    }

    @MainActor
    func testUndoOfSubtaskWithdrawsOffer() {
        let app = launch()
        let (subtask, _) = openHome(in: app)

        completeWithCheckmark(subtask)
        let complete = app.buttons["parent-offer-complete"].firstMatch
        let undo = app.buttons["undo-button"].firstMatch
        checkTransientUI(undo, "The subtask's completion can be undone") {
            XCTAssertTrue(complete.waitForExistence(timeout: 5), "The offer appears")
        }
        undo.tap()
        XCTAssertTrue(subtask.waitForExistence(timeout: 5), "Undo reopens the subtask")
        XCTAssertTrue(complete.waitForNonExistence(timeout: 5), "Its subtask is open again: no offer")
    }

    @MainActor
    func testDeleteFromContextMenuAndUndo() {
        let app = launch()
        tab("Inbox", in: app).tap()
        let row = element("task-row-fixture-en-buy-milk", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 10))

        row.press(forDuration: 1.2)
        let delete = button("row-action-delete", label: "Delete", in: app)
        XCTAssertTrue(delete.waitForExistence(timeout: 5), "The context menu offers Delete")
        delete.tap()

        let undo = app.buttons["undo-button"].firstMatch
        checkTransientUI(undo, "Deleting offers Undo") {
            XCTAssertTrue(
                app.descendants(matching: .any)
                    .matching(NSPredicate(format: "label BEGINSWITH %@", "Deleted: Buy milk")).firstMatch.exists,
                "The accessory says what was deleted")
            XCTAssertTrue(row.waitForNonExistence(timeout: 5), "No confirmation: the task is gone")
        }
        undo.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Undo brings the task back")
    }

    @MainActor
    func testDeleteFromDetailClosesItAndUndo() async throws {
        let app = XCUIApplication.launchWithFixtures(keepsTransientUI: false)
        let (_, parent) = openHome(in: app)
        parent.tap()
        XCTAssertTrue(element("task-title-field", in: app).waitForExistence(timeout: 5))

        let delete = element("task-delete-button", in: app)
        for _ in 0..<6 where !(delete.exists && delete.isHittable) {
            app.swipeUp()
        }
        XCTAssertTrue(delete.isHittable, "The detail ends with Delete")
        delete.tap()

        let undo = app.buttons["undo-button"].firstMatch
        checkTransientUI(undo, "Back on the list, the accessory offers Undo") {
            XCTAssertTrue(parent.waitForNonExistence(timeout: 5), "The task left Home")
            XCTAssertFalse(
                element("task-row-fixture-en-label-boxes", in: app).exists, "Its subtask was deleted with it")
        }
        // The tab bar may be minimised after scrolling the detail to Delete. Its
        // inline accessory has no visible status to wait on.
        try await Task.sleep(for: .seconds(7))
        XCTAssertTrue(undo.isHittable, "Undo is still available to assistive navigation")
        app.typeKey("z", modifierFlags: .command)
        // Resolve the new row after reinsertion instead of querying the deleted element.
        let restored = app.buttons.matching(identifier: "task-row-fixture-en-long-title").firstMatch
        XCTAssertTrue(restored.waitForExistence(timeout: 12), "Keyboard Undo brings the task back")
        XCTAssertTrue(
            element("task-row-fixture-en-label-boxes", in: app).waitForExistence(timeout: 5), "With its subtask")
    }

    @MainActor
    func testRestoreDeletedTaskTreeFromTrash() {
        let app = launch()
        let (subtask, parent) = openHome(in: app)
        parent.press(forDuration: 1.2)
        let delete = button("row-action-delete", label: "Delete", in: app)
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        delete.tap()
        XCTAssertTrue(parent.waitForNonExistence(timeout: 5))
        XCTAssertFalse(subtask.exists)

        goBack(in: app)
        let trash = element("projects-open-trash", in: app)
        XCTAssertTrue(trash.waitForExistence(timeout: 5))
        if !trash.isHittable { app.swipeUp() }
        trash.tap()
        let actions = element("trash-actions-task-fixture-en-long-title", in: app)
        XCTAssertTrue(actions.waitForExistence(timeout: 5))
        actions.tap()
        let restore = app.buttons["Restore"].firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout: 5))
        restore.tap()
        XCTAssertTrue(actions.waitForNonExistence(timeout: 5))

        goBack(in: app)
        let home = element("project-row-fixture-en-project-home", in: app)
        XCTAssertTrue(home.waitForExistence(timeout: 5))
        if !home.isHittable { app.swipeDown() }
        home.tap()
        // The restored rows belong to a new Home view. Query that view after the transition.
        waitUntil("Home shows the restored task", in: app) {
            app.buttons.matching(identifier: "task-row-fixture-en-long-title").firstMatch.exists
        }
        waitUntil("Home shows the restored subtask", in: app) {
            element("task-row-fixture-en-label-boxes", in: app).exists
        }
    }

    // MARK: - Helpers

    @MainActor
    private func launch() -> XCUIApplication {
        XCUIApplication.launchWithFixtures()
    }

    /// Opens the Home project: "Label the boxes" is the only subtask of "Sort through the
    /// boxes…". Returns their rows.
    @MainActor
    private func openHome(in app: XCUIApplication) -> (subtask: XCUIElement, parent: XCUIElement) {
        tab("Projects", in: app).tap()
        let home = element("project-row-fixture-en-project-home", in: app)
        XCTAssertTrue(home.waitForExistence(timeout: 10))
        home.tap()
        let toggle = element("subtasks-toggle-fixture-en-long-title", in: app)
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.tap()
        let subtask = element("task-row-fixture-en-label-boxes", in: app)
        let parent = element("task-row-fixture-en-long-title", in: app)
        XCTAssertTrue(subtask.waitForExistence(timeout: 5))
        XCTAssertTrue(parent.exists)
        return (subtask, parent)
    }

    /// Taps the row's checkmark: it sits at the leading edge of the row, 44 pt wide, inside
    /// the 16 pt row inset; the rest of the row opens the detail.
    @MainActor
    private func completeWithCheckmark(_ row: XCUIElement) {
        row.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 38, dy: 28)).tap()
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// A tab bar item; falls back to any button with the name.
    @MainActor
    private func tab(_ name: String, in app: XCUIApplication) -> XCUIElement {
        let tab = app.tabBars.buttons[name]
        if tab.waitForExistence(timeout: 5) { return tab }
        return app.buttons[name].firstMatch
    }

    /// A button by identifier, or by its label where the system drops the identifier
    /// (menu items).
    @MainActor
    private func button(_ identifier: String, label: String, in app: XCUIApplication) -> XCUIElement {
        let byID = app.buttons[identifier].firstMatch
        if byID.waitForExistence(timeout: 2) { return byID }
        let byLabel = app.buttons[label].firstMatch
        if byLabel.waitForExistence(timeout: 2) { return byLabel }
        return app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }
}
#endif
