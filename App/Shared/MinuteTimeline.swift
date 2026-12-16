import OpenTodoFeatures
import SwiftUI

extension EnvironmentValues {
    /// The window's one clock for the due texts of its rows (``SwiftUI/View/minuteClock()``);
    /// `nil` outside a window that runs one.
    @Entry var minuteClock: MinuteClock? = nil
}

extension View {
    /// Runs one ``MinuteClock`` for every row inside this window, while it is not in the
    /// background. Back from there it steps at once.
    func minuteClock() -> some View {
        modifier(MinuteClockHost())
    }
}

private struct MinuteClockHost: ViewModifier {
    @State private var clock = MinuteClock()
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .environment(\.minuteClock, clock)
            .task(id: scenePhase == .background) {
                guard scenePhase != .background else { return }
                await clock.run()
            }
    }
}

/// Content that names dates from the current time, drawn again once a minute, so "Today"
/// becomes "Overdue since yesterday" at the day start. Rows use it instead of a
/// `TimelineView` each: all of them follow the window's ``MinuteClock``, and only this view
/// reads it, so a step does not draw the list again.
///
/// Without a clock (a preview, a window that runs none) it falls back to a timer of its own.
struct MinuteTimeline<Content: View>: View {
    @ViewBuilder let content: (Date) -> Content

    @Environment(\.minuteClock) private var clock
    /// The snapshot tests' fixed time (issue #252); `nil` in the app.
    @Environment(\.fixedNow) private var fixedNow

    var body: some View {
        if let fixedNow {
            content(fixedNow)
        } else if let clock {
            content(clock.now)
        } else {
            TimelineView(.everyMinute) { content($0.date) }
        }
    }
}
