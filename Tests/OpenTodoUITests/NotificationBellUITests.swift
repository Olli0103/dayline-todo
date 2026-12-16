import XCTest

/// Fixtures have no live account. Even after a real account used the device, the
/// bell must show an empty inbox with no action available to change read marks.
@MainActor
private func checkEmptyInbox(_ app: XCUIApplication) throws {
    let bell = app.buttons["notification-bell"].firstMatch
    guard bell.wait(for: \.isHittable, toEqual: true, timeout: 15) else {
        return XCTFail("The notifications bell is not reachable")
    }
    bell.tap()
    let markAll = app.buttons["notifications-mark-all-read"].firstMatch
    XCTAssertTrue(markAll.waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts["No notifications"].firstMatch.waitForExistence(timeout: 10))
    XCTAssertFalse(markAll.isEnabled)
    #if os(macOS)
    app.typeKey(.escape, modifierFlags: [])
    #else
    app.buttons["notifications-close"].firstMatch.tap()
    #endif
    XCTAssertTrue(markAll.waitForNonExistence(timeout: 5))
}

#if os(macOS)
@MainActor
final class MacNotificationBellUITests: XCTestCase {
    func testEmptyInbox() throws {
        let app = XCUIApplication.launchMac()
        moveClearOfSystemAlert(app.windows.firstMatch, in: app)
        let bell = app.buttons["notification-bell"].firstMatch
        XCTAssertTrue(bell.wait(for: \.isHittable, toEqual: true, timeout: 15))
        bell.click()
        let markAll = app.buttons["notifications-mark-all-read"].firstMatch
        guard waitUntil("The bell opens the empty inbox", in: app, { markAll.exists }) else { return }
        XCTAssertFalse(markAll.isEnabled)
        XCTAssertTrue(app.staticTexts["No notifications"].firstMatch.exists)
        app.pressKey(.escape, modifierFlags: [])
        XCTAssertTrue(markAll.waitForNonExistence(timeout: 5))
    }
}
#endif

#if os(iOS)
@MainActor
final class NotificationBellUITests: XCTestCase {
    func testEmptyInbox() throws {
        try checkEmptyInbox(.launchWithFixtures())
    }
}
#endif
