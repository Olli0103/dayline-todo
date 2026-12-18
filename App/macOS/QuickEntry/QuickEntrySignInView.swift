#if os(macOS)
import OpenTodoDesignSystem
import SwiftUI

/// What Quick Entry shows while there is no account to save to (signed out, or no
/// window has opened yet): a short message and Open Dayline, where the user can sign
/// in. Return opens the app, Esc closes the panel.
struct QuickEntrySignInView: View {
    /// How large the message may get on the panel's screen.
    let room: QuickEntryRoom
    let openApp: @MainActor () -> Void
    let onClose: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label {
                Text("Sign in to OpenTodo first", tableName: "QuickEntry")
                    .font(.title3.weight(.medium))
                    .accessibilityAddTraits(.isHeader)
            } icon: {
                Image(systemName: "person.crop.circle.badge.exclamationmark")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }

            Text("Quick Entry adds tasks to your OpenTodo account.", tableName: "QuickEntry")
                .foregroundStyle(.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button {
                    onClose()
                } label: {
                    Text("Close", tableName: "QuickEntry")
                }
                .buttonStyle(.bordered)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("quick-entry-close")

                Button {
                    openApp()
                } label: {
                    Text("Open Dayline", tableName: "QuickEntry")
                        .onAccentLabel()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("quick-entry-open-app")
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("quick-entry-sign-in")
        // The form's surface: inside the screen's visible frame too (U4).
        .quickEntrySurface(room)
    }
}
#endif
