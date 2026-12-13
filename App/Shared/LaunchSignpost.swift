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
/// - `LaunchAccounts`: `AppAccounts.make()`: the account list, the Keychain, and for a
///   stored account opening and migrating its database.
/// - `LaunchConnect`: `AppAccounts.connect()`: notifications, App Intents, Spotlight, the
///   widgets' link, the Watch link, the network path and the background tasks.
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
