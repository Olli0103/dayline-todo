import XCTest

#if os(iOS)
/// Settings › Help on iPhone: the list, an article, its links and the search.
final class HelpUITests: XCTestCase {
    @MainActor
    func testReadAndSearchHelp() {
        continueAfterFailure = false
        let app = XCUIApplication.launchWithFixtures()
        let account = app.buttons["account-button"].firstMatch
        XCTAssertTrue(account.waitForExistence(timeout: 12))
        account.tap()

        let help = app.buttons["settings-help"].firstMatch
        XCTAssertTrue(app.buttons["settings-page-sync"].firstMatch.waitForExistence(timeout: 5))
        for _ in 0..<4 where !(help.exists && help.isHittable) {
            app.buttons["settings-page-sync"].firstMatch.exists
                ? app.buttons["settings-page-sync"].firstMatch.swipeUp() : app.swipeUp()
        }
        waitUntil("Help can be tapped", in: app) { help.exists && help.isHittable }
        help.tap()

        let first = app.descendants(matching: .any)["help-row-first-steps"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 5), "Help lists its articles")
        first.tap()
        let title = app.staticTexts["help-article-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5), "The article opens")
        XCTAssertEqual(title.label, "First steps with Dayline")
        XCTAssertTrue(app.buttons["settings-close"].firstMatch.exists, "Settings can be closed from an article")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("recurring")
        waitForScreen("The search finds the article by a word it doesn't use", in: app) { screen in
            screen["help-row-repeating-tasks"] != nil && screen["help-row-first-steps"] == nil
        }
    }
}
#endif

#if os(macOS)
/// Help › Dayline Help (⌘?) on the Mac: its own window with a list, articles and Back.
final class MacHelpUITests: XCTestCase {
    @MainActor
    func testHelpMenuOpensTheGuide() {
        continueAfterFailure = false
        let app = XCUIApplication.launchMac()
        app.menuBars.menuBarItems["Help"].click()
        let command = app.menuItems["Dayline Help"].firstMatch
        XCTAssertTrue(command.waitForExistence(timeout: 5), "The Help menu has Dayline Help")
        command.click()

        let window = app.windows["Dayline Help"].firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 5), "The help has its own window")
        moveClearOfSystemAlert(window, in: app)
        let title = window.staticTexts["help-article-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        let first = title.value as? String
        XCTAssertFalse(window.buttons["help-back"].firstMatch.isEnabled, "Nothing to go back to yet")

        window.descendants(matching: .any)["help-row-connect-server"].firstMatch.click()
        waitUntil("The chosen article is shown", in: app) { title.exists && title.value as? String != first }
        window.buttons["help-back"].firstMatch.click()
        waitUntil("Back shows the first article again", in: app) { title.exists && title.value as? String == first }
    }
}
#endif
