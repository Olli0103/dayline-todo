#if os(macOS)
import XCTest

/// The Mac UI tests' launch: ``AppLaunchArguments`` (every `-key value` default first, the
/// bare flags such as `--fixtures` and `--show-sign-in` last, issue #160) plus one fresh
/// window.
///
/// At launch AppKit reads the arguments as `-key value` pairs and takes every argument
/// left over as a file to open. A bare flag counts as a key and takes the next argument
/// as its value: `--fixtures -AppleLanguages (en) …` leaves `(en)` over. The app is then
/// launched to open a file instead of plainly, and SwiftUI opens no window for the
/// `WindowGroup`: the app has its menu bar and no window, XCUITest reports it as
/// disabled and not in the foreground, and the first wait for a row times out. Flags
/// after the last pair leave nothing over. (Foundation's `UserDefaults` pairs the
/// arguments differently and still reads `-AppleLanguages (en)`, so only the window is
/// missing.) On iPhone UIKit opens no files from the arguments, so the iPhone tests are
/// not affected.
enum MacLaunchArguments {
    /// One fresh window, whatever an earlier run left behind (with the shared defaults
    /// and `OpenTodoResetNavigation`, ``AppLaunchArguments``).
    static let standardDefaults: KeyValuePairs<String, String> = [
        "ApplePersistenceIgnoreState": "YES"
    ]
}

extension XCUIApplication {
    /// Launches the Mac app with
    /// ``XCUIApplication/launchWithFixtures(defaults:flags:resetsNavigation:keepsTransientUI:)``
    /// (so on fixture data, with transient UI kept a minute; `--fixtures` and
    /// `--transient-ui-seconds` last with the other flags) and
    /// ``MacLaunchArguments/standardDefaults``, brings it to the front and, unless
    /// `waitsForWindow` is `false`, waits for its main window, so a launch without one fails
    /// here with that reason instead of at the test's first wait for a row.
    @MainActor
    @discardableResult
    static func launchMac(
        defaults: KeyValuePairs<String, String> = [:], flags: [String] = [], resetsNavigation: Bool = true,
        waitsForWindow: Bool = true, file: StaticString = #filePath, line: UInt = #line
    ) -> XCUIApplication {
        let app = launchWithFixtures(
            defaultPairs: Array(MacLaunchArguments.standardDefaults) + Array(defaults), flags: flags,
            resetsNavigation: resetsNavigation)
        app.activate()
        if waitsForWindow {
            XCTAssertTrue(
                app.windows.firstMatch.waitForExistence(timeout: 10),
                "The main window opens (issue #160: arguments \(app.launchArguments))", file: file, line: line)
        }
        return app
    }
}

extension XCUIApplication {
    /// Presses a key in the app (issue #386): as `typeKey`, but sent through the app's
    /// first window instead of the application element.
    ///
    /// Every key press of the Mac UI tests went to the application element. To post the
    /// event XCUITest looks up the display that holds the element's frame
    /// (`-[XCElementSnapshot displayID]`), and on the QA Mac's display setup that lookup
    /// aborted the test runner inside SkyLight (`SLSGetDisplaysWithRect`) in four tests,
    /// while the same tests passed on the CI Mac. A window has a frame on a display; the
    /// application element's frame is whatever the system reports for the whole app. The
    /// key reaches the app's key window either way, also while a sheet, a popover or the
    /// Quick Entry panel is open. Without a window (a launch that opens none) the key goes
    /// to the application element as before.
    ///
    /// `typeText` stays on the application element: XCUITest wants the element it types
    /// into, or one inside it, to have the keyboard focus, which a window behind a sheet
    /// has not.
    @MainActor
    func pressKey(_ key: String, modifierFlags: XCUIElement.KeyModifierFlags) {
        keyTarget.typeKey(key, modifierFlags: modifierFlags)
    }

    /// The same for a named key (Return, Escape, an arrow).
    @MainActor
    func pressKey(_ key: XCUIKeyboardKey, modifierFlags: XCUIElement.KeyModifierFlags) {
        keyTarget.typeKey(key, modifierFlags: modifierFlags)
    }

    /// The element key presses are sent through: an open panel (the Quick Entry panel,
    /// which XCUITest reports as a dialog), else the first window with a frame, else the
    /// application. A key sent through the main window while the panel is open makes
    /// XCUITest take the panel for an interrupting dialog: its interruption monitor then
    /// clicks one of the panel's buttons (Cancel) instead of pressing the key.
    @MainActor
    private var keyTarget: XCUIElement {
        let panel = dialogs.firstMatch
        if panel.exists, !panel.frame.isEmpty { return panel }
        let window = windows.firstMatch
        return window.exists && !window.frame.isEmpty ? window : self
    }
}
#endif
