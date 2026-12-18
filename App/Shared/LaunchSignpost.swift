import SwiftUI
import os

/// Signposts of the app's launch, for Instruments and the performance tests (issue #414;
/// docs/workflow.md, "Performance").
///
/// Three intervals, subsystem ``subsystem``, category ``category``:
///
/// - `LaunchToFirstList`: from the start of the app's `init()` until the window's Today
///   list has its first rows (``firstListLoaded()``). What comes before `init()` (loading
///   the binary) is not in it; `XCTApplicationLaunchMetric` and the App Launch template
///   measure that.
/// - `LaunchAccounts`: `AppAccounts.make()`: the account list and the Keychain. A stored
///   account's database opens and migrates in the background from here on; its time is in
///   `LaunchToFirstList`, not in this interval. OpenTodoKit splits it with intervals of its
///   own in the same subsystem and category (`AccountLaunchSteps`, audit R8):
///   `AccountsRegistry`, `AccountsBackupExclusion`, `AccountsCredentials` (the check of the
///   stored account, and again for its client) and `AccountsCleanup`. The background
///   opening of the database is `OpenDatabase`.
/// - `LaunchConnect`: `AppAccounts.connect()`: notifications, App Intents, Spotlight, the
///   widgets' link, the Watch link, the network path and the background tasks. Inside it,
///   so that a trace says which of them takes the time: `LaunchReminders` (the
///   notification categories and delegate, the location monitor, registering the
///   background tasks), `LaunchFollowAccount` (what follows the account: the intents,
///   Spotlight, the reminders and the badge, the widgets' shared folder, the Watch link)
///   and `LaunchBackgroundSync` (the first background requests, the Mac's poll).
///
/// And one event, `LaunchFirstWindow`: the first window's content appeared, or the state
/// shown while the database opens (`DatabaseOpeningView`). It splits
/// `LaunchToFirstList` into the time until SwiftUI showed the window and the time the
/// first list then took to get its rows.
///
/// A launch without a window (an App Intent, a Watch command, a background refresh) begins
/// `LaunchToFirstList` and never ends it. The names carry no data: nothing about the
/// account or its tasks is logged.
@MainActor
enum LaunchSignpost {
    /// Also in Tests/OpenTodoUITests/PerformanceTests.swift (`PerformanceRun`).
    static let subsystem = "OpenTodo"
    static let category = "Performance"

    private static let signposter = OSSignposter(subsystem: subsystem, category: category)
    private static var launch: OSSignpostIntervalState?
    private static var hasBegun = false
    private static var hasShownWindow = false

    /// The start of the launch; only the first call counts.
    static func begin() {
        guard !hasBegun else { return }
        hasBegun = true
        launch = signposter.beginInterval("LaunchToFirstList")
    }

    /// The first list has its rows; only the first call after ``begin()`` counts (a second
    /// window, or a sign-in later on, is not a launch).
    static func firstListLoaded() {
        guard let state = launch else { return }
        launch = nil
        signposter.endInterval("LaunchToFirstList", state)
    }

    /// The first window's content appeared; only the first call counts.
    static func firstWindowAppeared() {
        guard !hasShownWindow else { return }
        hasShownWindow = true
        signposter.emitEvent("LaunchFirstWindow")
    }

    /// Runs `work` inside an interval named `name`.
    static func interval<T>(_ name: StaticString, _ work: () -> T) -> T {
        let state = signposter.beginInterval(name)
        defer { signposter.endInterval(name, state) }
        return work()
    }
}

extension View {
    /// Ends the launch's `LaunchToFirstList` signpost once `isLoaded` is `true`: the
    /// window's first list has its first snapshot (``LaunchSignpost``).
    func endsLaunchSignpost(when isLoaded: Bool) -> some View {
        onChange(of: isLoaded, initial: true) { _, isLoaded in
            if isLoaded { LaunchSignpost.firstListLoaded() }
        }
    }
}
