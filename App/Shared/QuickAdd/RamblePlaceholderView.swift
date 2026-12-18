#if DEBUG
import OpenTodoDesignSystem
import SwiftUI

/// Stands in for Ramble (voice capture of several tasks, WP-52) behind the
/// `--ramble-available` launch argument, so the owner can judge where the Ramble
/// button sits in Quick Add. It says plainly that Ramble isn't there yet; it records
/// nothing and sends nothing. Debug builds only, like the launch argument: a Release build
/// contains neither this view nor its presentation (U7; scripts/release/verify_archive.py
/// checks the archive). Its texts stay in the QuickAdd String Catalog.
struct RamblePlaceholderView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ContentUnavailableView {
                Label {
                    Text("Ramble is coming", tableName: "QuickAdd")
                } icon: {
                    Image(systemName: "mic")
                }
            } description: {
                Text(
                    "Speak several tasks at once and review them before they're saved. This placeholder only shows where Ramble will start.",
                    tableName: "QuickAdd")
            }
            .accessibilityIdentifier("ramble-placeholder")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    ConfirmingBarButton(title: Text("Close", tableName: "QuickAdd"), systemImage: "xmark") {
                        dismiss()
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 280)
        #endif
    }
}

#Preview("Ramble placeholder") {
    RamblePlaceholderView()
}
#endif
