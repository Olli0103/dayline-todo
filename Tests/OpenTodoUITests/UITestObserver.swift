import XCTest

/// The UI test bundle's principal class (`NSPrincipalClass` = `OpenTodoUITestObserver`,
/// set in project.yml): XCTest creates one instance when it loads the bundle, on the main
/// thread and before the first test, and this instance follows which test is running.
/// Helpers that are not methods of a test reach the running test through ``current``: the
/// launch helper (AppLaunch.swift) turns `continueAfterFailure` on for the length of a
/// launch it may retry (issue #302).
@objc(OpenTodoUITestObserver)
final class UITestObserver: NSObject, XCTestObservation {
    /// The test that is running, from `testCaseWillStart` to `testCaseDidFinish`. XCTest
    /// calls both on the main thread, where the tests run and read it.
    nonisolated(unsafe) private static var running: XCTestCase?
    /// Keeps the observer for the bundle's lifetime.
    nonisolated(unsafe) private static var installed: UITestObserver?

    /// The running test; `nil` outside a test, or if XCTest didn't create the principal
    /// class.
    @MainActor static var current: XCTestCase? { running }

    override init() {
        super.init()
        nonisolated(unsafe) let observer = self
        MainActor.assumeIsolated {
            Self.installed = observer
            XCTestObservationCenter.shared.addTestObserver(observer)
        }
    }

    func testCaseWillStart(_ testCase: XCTestCase) {
        Self.running = testCase
    }

    func testCaseDidFinish(_ testCase: XCTestCase) {
        if Self.running === testCase { Self.running = nil }
    }
}
