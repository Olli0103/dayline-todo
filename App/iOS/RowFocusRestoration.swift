#if os(iOS)
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The row a list asks VoiceOver to continue on (issue #411). A new value for each
/// answer, so the same row can be asked for again.
struct RowFocusTarget: Hashable {
    let row: String
    let serial: Int
}

extension EnvironmentValues {
    /// The shell's focus requests (``RowFocusModel``); `nil` outside the shell.
    @Entry var rowFocus: RowFocusModel? = nil
    /// The row the enclosing list wants focused right now; rows compare it with their own
    /// ID (``TaskListRow``).
    @Entry var rowFocusTarget: RowFocusTarget? = nil
}

extension View {
    /// Gives the focus back to a row of this list (issue #411): when a task's detail
    /// closes, VoiceOver continues on the row it was opened from, scrolled into view; when
    /// that task was completed, deleted or moved away meanwhile, or from a row's sheet or
    /// menu, on the row that took its place.
    ///
    /// - Parameter rowIDs: The list's task rows in display order, by `TaskID.rawValue`,
    ///   which is also each row's view ID.
    func restoresRowFocus(rowIDs: [String]) -> some View {
        modifier(RowFocusRestoration(rowIDs: rowIDs))
    }
}

/// See ``SwiftUI/View/restoresRowFocus(rowIDs:)``.
private struct RowFocusRestoration: ViewModifier {
    let rowIDs: [String]

    @Environment(\.rowFocus) private var model
    @State private var history = RowFocusHistory()
    @State private var target: RowFocusTarget?
    @State private var pendingInsetRequest: Int?
    @State private var serial = 0
    /// Only the list on screen answers: a list under a pushed screen or in another tab
    /// leaves the request alone.
    @State private var isOnScreen = false

    /// How long rows may take the target: long enough for a row that the scroll brings
    /// in, short enough that a row scrolled in later by hand never takes the focus.
    private static let targetDuration = Duration.milliseconds(1_500)

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content
                .environment(\.rowFocusTarget, target)
                .onChange(of: rowIDs) { old, new in
                    var changed = history
                    changed.rowsChanged(from: old, to: new)
                    history = changed
                    // The row left (or came back) by itself: the focus follows, the list
                    // stays where the user has scrolled it meanwhile.
                    if isOnScreen { answer(history: changed, rows: new, proxy: nil) }
                }
                .onChange(of: model?.request) {
                    if isOnScreen { answer(history: history, rows: rowIDs, proxy: proxy) }
                }
                // Returning from detail on iOS 26.1 restores the tab accessory after
                // the list appears. Its new inset can cover the row we just revealed.
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    geometry.contentInsets.bottom
                } action: { previous, current in
                    guard current > previous, isOnScreen, let target,
                        let pendingInsetRequest, pendingInsetRequest == model?.request?.serial
                    else { return }
                    self.pendingInsetRequest = nil
                    proxy.scrollTo(target.row)
                }
                .onAppear {
                    isOnScreen = true
                    answer(history: history, rows: rowIDs, proxy: proxy)
                }
                .onDisappear {
                    isOnScreen = false
                    pendingInsetRequest = nil
                }
        }
    }

    private func answer(history: RowFocusHistory, rows: [String], proxy: ScrollViewProxy?) {
        guard let row = model?.row(history: history, rows: rows) else { return }
        pendingInsetRequest = proxy == nil ? nil : model?.request?.serial
        // Without an anchor the list scrolls only as far as the row needs to show.
        proxy?.scrollTo(row)
        let current = serial + 1
        serial = current
        target = RowFocusTarget(row: row, serial: current)
        Task {
            try? await Task.sleep(for: Self.targetDuration)
            if target?.serial == current { target = nil }
        }
    }
}

/// Puts VoiceOver (and Switch Control) on a task row when its list asks for it
/// (``RowFocusTarget``).
struct RowFocusReceiver: ViewModifier {
    let row: String

    @Environment(\.rowFocusTarget) private var target
    @AccessibilityFocusState private var isFocused: Bool

    /// After a screen closes, the system first puts VoiceOver on the screen it returns to;
    /// a focus set before that is overwritten.
    private static let settleTime = Duration.milliseconds(450)

    func body(content: Content) -> some View {
        content
            .accessibilityFocused($isFocused)
            // `initial`: a row the scroll has just brought in finds the target waiting.
            .onChange(of: target, initial: true) { _, target in
                guard let target, target.row == row else { return }
                Task {
                    try? await Task.sleep(for: Self.settleTime)
                    isFocused = true
                }
            }
    }
}
#endif
