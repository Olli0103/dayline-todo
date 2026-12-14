import SwiftUI
import os

/// The signpost of opening Quick Add, for Instruments and the performance tests
/// (docs/workflow.md, "Performance"), in the subsystem and category of ``LaunchSignpost``.
///
/// One interval, `QuickAddToEditor`, for the iPhone's sheet and the Mac's popover: from
/// the moment Quick Add is asked for (the model's `isPresented` turns `true`: the Add Task
/// control, ⌘N, a day's Add button) until its title field has the keyboard focus, so that
/// typed text arrives. A Quick Add that closes before it was focused ends the interval
/// too. The Mac's Quick Entry panel is its own window and is not measured.
///
/// On the Mac the popover's text view does not always report its focus
/// (``QuickAddTitleFocus``); the interval then ends only when Quick Add closes, and that
/// run is not a measurement. `PerformanceTests.testOpenQuickAdd` measures the iPhone.
///
/// The name carries no data: nothing about the account or the draft is logged.
@MainActor
enum QuickAddSignpost {
    /// Also in Tests/OpenTodoUITests/PerformanceTests.swift (`PerformanceRun`).
    static let name: StaticString = "QuickAddToEditor"

    private static let signposter = OSSignposter(
        subsystem: LaunchSignpost.subsystem, category: LaunchSignpost.category)
    private static var opening: OSSignpostIntervalState?

    /// Quick Add was asked for. A second call before the first ended keeps the first.
    static func requested() {
        guard opening == nil else { return }
        opening = signposter.beginInterval(name)
    }

    /// The title field has the keyboard focus, or Quick Add closed without it.
    static func finished() {
        guard let state = opening else { return }
        opening = nil
        signposter.endInterval(name, state)
    }
}

extension View {
    /// Begins ``QuickAddSignpost`` when `isPresented` turns `true` and ends it when it
    /// turns `false` before the title field was focused.
    func quickAddSignpost(isPresented: Bool) -> some View {
        onChange(of: isPresented) { _, isPresented in
            if isPresented {
                QuickAddSignpost.requested()
            } else {
                QuickAddSignpost.finished()
            }
        }
    }
}
