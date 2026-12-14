#if os(macOS)
import OpenTodoFeatures
import OpenTodoDesignSystem
import SwiftUI

/// The Quick Entry panel's content (docs/ux-concept.md §3.3): the app's Quick Add
/// form, 560 pt wide, on system glass. Return saves and Esc cancels through the form's
/// own Add and Cancel buttons; when the form closes (saved or discarded) the panel
/// closes.
struct QuickEntryView: View {
    static let width: CGFloat = 560

    @Bindable var model: QuickAddModel
    let onClose: @MainActor () -> Void

    var body: some View {
        QuickAddView(model: model, style: .popover)
            .frame(width: Self.width)
            // Glass; opaque with Reduce Transparency, outlined with Increase Contrast (#413).
            .controlSurface(in: .rect(cornerRadius: Radius.large))
            // The panel's title bar is hidden and transparent; the glass fills it too.
            .ignoresSafeArea()
            .onChange(of: model.isPresented) { _, isPresented in
                guard !isPresented else { return }
                // Close after this update: the panel removes this view.
                Task { @MainActor in onClose() }
            }
    }
}
#endif
