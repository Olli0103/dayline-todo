import OpenTodoFeatures
import SwiftUI

extension EnvironmentValues {
    /// This window may take what something outside it asks to show: a tapped reminder, a
    /// Spotlight result, Open Today (``SwiftUI/View/tracksRequestWindow()``). Always `true`
    /// on the Mac, whose windows are not tracked.
    @Entry var takesRequests = true
    /// Leaves the next request to another window, until the user turns to this one again.
    /// Returns `false` when no other window is on screen.
    @Entry var passRequestsOn: @MainActor () -> Bool = { false }
}

extension View {
    /// On iPad several windows can be on screen. Only the one the user worked in last takes
    /// a request (``WindowOrder``), and only while it is active, so a tapped reminder never
    /// changes a window beside it. On iPhone this is the only window.
    func tracksRequestWindow() -> some View {
        #if os(iOS)
        modifier(TracksRequestWindow())
        #else
        self
        #endif
    }
}

#if os(iOS)
/// The order of the app's windows, shared by all of them.
@Observable
@MainActor
final class RequestWindows {
    static let shared = RequestWindows()

    private(set) var order = WindowOrder<UUID>()

    func activated(_ window: UUID) {
        guard order.front != window else { return }
        order.activated(window)
    }

    func left(_ window: UUID) { order.left(window) }
}

private struct TracksRequestWindow: ViewModifier {
    @State private var id = UUID()
    @State private var windows = RequestWindows.shared
    @Environment(\.scenePhase) private var scenePhase
    /// The window the keyboard and the menu bar act on, among those side by side.
    @Environment(\.appearsActive) private var appearsActive

    func body(content: Content) -> some View {
        content
            .environment(\.takesRequests, scenePhase == .active && windows.order.front == id)
            .environment(\.passRequestsOn) {
                windows.left(id)
                return windows.order.front != nil
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                switch phase {
                case .active: windows.activated(id)
                case .background: windows.left(id)
                default: break
                }
            }
            .onChange(of: appearsActive) { _, isActive in
                if isActive, scenePhase == .active { windows.activated(id) }
            }
            .onDisappear { windows.left(id) }
    }
}
#endif
