import XCTest

#if os(iOS)
final class LaunchTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testLaunchShowsToday() {
        let app = XCUIApplication.launchWithFixtures()
        XCTAssertTrue(app.staticTexts["Today"].firstMatch.waitForExistence(timeout: 10))
    }

    /// The launch helper can retry a launch the simulator couldn't hold (issue #302) only
    /// while the bundle's principal class follows the running test (UITestObserver.swift).
    @MainActor
    func testLaunchHelperKnowsTheRunningTest() {
        XCTAssertTrue(UITestObserver.current === self, "NSPrincipalClass is OpenTodoUITestObserver (project.yml)")
    }
}
#endif
