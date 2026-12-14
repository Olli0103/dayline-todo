import XCTest

#if os(iOS)
final class LabsAccessUITests: XCTestCase {
    @MainActor
    func testVersionRevealsSwitchAndSampleServers() {
        continueAfterFailure = false
        let app = XCUIApplication.launchWithFixtures(defaults: ["LabsAccess.revealed": "NO"])
        let account = app.buttons["account-button"].firstMatch
        XCTAssertTrue(account.waitForExistence(timeout: 12))
        account.tap()
        let about = app.buttons["settings-page-about"].firstMatch
        for _ in 0..<3 where !about.exists { app.buttons["settings-page-sync"].firstMatch.swipeUp() }
        XCTAssertTrue(about.waitForExistence(timeout: 5))
        about.tap()
        let version = app.descendants(matching: .any)["settings-app-version"].firstMatch
        XCTAssertTrue(version.waitForExistence(timeout: 5))
        let toggle = app.switches["labs-multi-server-toggle"].firstMatch
        XCTAssertFalse(toggle.exists)
        version.tap(withNumberOfTaps: 5, numberOfTouches: 1)
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        let open = app.buttons["labs-multi-server-open"].firstMatch
        XCTAssertFalse(open.exists)
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()
        let samples = app.buttons["Try two sample servers"].firstMatch
        XCTAssertTrue(samples.waitForExistence(timeout: 6))
        samples.tap()
        let today = app.buttons["labs-today"].firstMatch
        XCTAssertTrue(today.waitForExistence(timeout: 5))
        today.tap()
        XCTAssertTrue(app.staticTexts["Alpha · Launch"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Beta · Launch"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["labs-multi-server-done"].firstMatch.tap()
        let hide = app.buttons["labs-hide"].firstMatch
        XCTAssertTrue(hide.waitForExistence(timeout: 5))
        hide.tap()
        XCTAssertTrue(toggle.waitForNonExistence(timeout: 5))
    }
}
#endif
