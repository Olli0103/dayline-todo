import XCTest

/// Quick Add keeps an edited draft across launches. A test that leaves one behind must
/// not hand it to the next test, so it resets the draft in its teardown, with one more
/// launch of the app. A test that discards its draft itself (and asserts that the sheet
/// closed) needs no such launch: it marks the cleanup done at its end, and only a failed
/// run pays for the relaunch (issue #151).
@MainActor
final class QuickAddDraftCleanup {
    fileprivate var isNeeded = true

    /// The test discarded its draft itself: the teardown launches nothing.
    func draftWasDiscarded() {
        isNeeded = false
    }
}

extension XCTestCase {
    /// Resets Quick Add's stored draft after this test unless the test calls
    /// ``QuickAddDraftCleanup/draftWasDiscarded()`` on the result.
    @MainActor
    func addQuickAddDraftCleanup() -> QuickAddDraftCleanup {
        let cleanup = QuickAddDraftCleanup()
        addTeardownBlock { @MainActor in
            guard cleanup.isNeeded else { return }
            // Never leave a draft behind for other tests.
            let app = XCUIApplication.launchWithFixtures(defaults: ["OpenTodoResetQuickAddDraft": "YES"])
            app.terminate()
        }
        return cleanup
    }
}
