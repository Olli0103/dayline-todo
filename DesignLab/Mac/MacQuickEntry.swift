#if os(macOS)
import OpenTodoFixtures
import OpenTodoModel
import SwiftUI

/// The Quick Entry panel: a floating glass window over any app (docs/ux-concept.md §2
/// Mac). Return saves and closes, Esc closes; focus goes back to the app the user was
/// in. Opened by the "Open Quick Add" App Shortcut, which the user binds to a global
/// key in the Shortcuts app; also by ⌘N inside the app as a popover.
struct MacQuickEntryPanel: View {
    let store: LabStore

    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        MacQuickEntryContent(store: store, isPopover: false) {
            dismissWindow(id: MacWindowID.quickEntry)
        }
        .frame(width: 560)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .padding(Spacing.large)
    }
}

/// The capture form shared by the panel and the ⌘N popover.
struct MacQuickEntryContent: View {
    let store: LabStore
    let isPopover: Bool
    let onClose: () -> Void

    @State private var title = ""
    @State private var notes = ""
    @FocusState private var focused: Bool

    var body: some View {
        let german = store.language == .german
        let home = store.project(Fixtures.SampleProject.home.id(store.language))
        VStack(alignment: .leading, spacing: Spacing.medium) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.small) {
                Image(systemName: "circle")
                    .font(.title2.weight(.light))
                    .foregroundStyle(.red)
                TextField(text: $title) { Text(lab: "New task") }
                    .textFieldStyle(.plain)
                    .font(.title2)
                    .focused($focused)
                    .onSubmit(onClose)
            }
            TextField(text: $notes, axis: .vertical) { Text(lab: "Notes") }
                .textFieldStyle(.plain)
                .foregroundStyle(.secondary)
                .lineLimit(1...4)
                .padding(.leading, 30)

            HStack(spacing: Spacing.small) {
                MacChip(symbol: "calendar", title: Text(verbatim: german ? "Morgen, 09:00" : "Tomorrow, 9:00"), tint: .iris)
                MacChip(symbol: "flag.fill", title: Text(verbatim: german ? "Priorität 1" : "Priority 1"), tint: .red)
                MacChip(symbol: Symbol.labels, title: Text(lab: "Labels"), tint: .secondary)
                Spacer()
                HStack(spacing: 6) {
                    ColorDot(color: home?.color)
                    Text(verbatim: home?.name ?? "")
                }
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
            }
            .padding(.leading, 30)

            if !isPopover {
                Divider()
                HStack {
                    Text(lab: "Return to save · Esc to close")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(action: onClose) {
                        Text(lab: "Add Task")
                    }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(Spacing.large)
        .onAppear {
            focused = true
            if title.isEmpty {
                title = german ? "Klempner anrufen" : "Call the plumber"
            }
        }
        .onExitCommand(perform: onClose)
    }
}

struct MacChip: View {
    let symbol: String
    let title: Text
    let tint: Color

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
            title
        }
        .font(.callout.weight(.medium))
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(tint.opacity(0.14)))
    }
}
#endif
