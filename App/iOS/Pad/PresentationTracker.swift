#if os(iOS)
import SwiftUI

/// Whether a sheet, a dialog or an alert covers a window, wherever in the window it was
/// presented: a task detail's When sheet, a row's Move to Project, Select mode's pickers,
/// Help, the project editor (audit E-1).
///
/// The menu bar's commands are dimmed while one does (docs/help/ipad-keyboard.md): they act on
/// the list and the task under it, which the user can't see. The environment only flows down,
/// so each presentation reports itself here (``SwiftUI/View/coversWindow(while:)``), and the
/// window, which owns the tracker, reads it.
@Observable
@MainActor
final class PresentationTracker {
    private var covers: Set<ObjectIdentifier> = []

    /// Something covers the window.
    var isCovered: Bool { !covers.isEmpty }

    fileprivate func cover(_ cover: PresentationCover, isPresented: Bool) {
        let id = ObjectIdentifier(cover)
        guard covers.contains(id) != isPresented else { return }
        if isPresented { covers.insert(id) } else { covers.remove(id) }
    }
}

extension EnvironmentValues {
    /// The window's presentations; `nil` outside the shell and a task's own window.
    @Entry var presentationTracker: PresentationTracker?
}

extension View {
    /// Reports to the window's ``PresentationTracker`` that a presentation of this view covers
    /// it, while `isPresented` is `true` and this view is on screen.
    func coversWindow(while isPresented: Bool) -> some View {
        modifier(CoversWindow(isPresented: isPresented))
    }
}

/// One presentation's entry in the tracker.
private final class PresentationCover {}

private struct CoversWindow: ViewModifier {
    let isPresented: Bool

    @State private var cover = PresentationCover()
    @Environment(\.presentationTracker) private var tracker

    func body(content: Content) -> some View {
        content
            .onChange(of: isPresented) { _, presented in tracker?.cover(cover, isPresented: presented) }
            .onAppear { tracker?.cover(cover, isPresented: isPresented) }
            .onDisappear { tracker?.cover(cover, isPresented: false) }
    }
}
#endif
