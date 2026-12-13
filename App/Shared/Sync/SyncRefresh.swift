import SwiftUI

/// Runs a full sync and waits for it: pull to refresh on iPhone, View › Refresh (⌘R) on
/// the Mac. Set at the app root while there is something to sync (a live account is
/// open); `nil` on fixture data and while signed out.
struct SyncRefreshAction: Sendable {
    let run: @MainActor @Sendable () async -> Void

    @MainActor
    func callAsFunction() async {
        await run()
    }
}

extension EnvironmentValues {
    /// The app's refresh, if there is something to sync (``SyncRefreshAction``).
    @Entry var syncRefresh: SyncRefreshAction? = nil
}

extension View {
    /// Pull to refresh with the app's ``SyncRefreshAction``; nothing without one. The
    /// list keeps its rows while the sync runs and shows what it brought when the
    /// repository reports it; if it fails, the status banner says so with the last sync.
    func syncRefreshable() -> some View {
        modifier(SyncRefreshable())
    }
}

/// Implements `View.syncRefreshable()`.
private struct SyncRefreshable: ViewModifier {
    @Environment(\.syncRefresh) private var refresh

    @ViewBuilder
    func body(content: Content) -> some View {
        if let refresh {
            content.refreshable { await refresh() }
        } else {
            content
        }
    }
}

#if os(macOS)
/// View › Refresh (⌘R): a full sync of the live account (docs/help/mac-commands.md).
/// Disabled on fixture data and while signed out.
struct MacRefreshCommand: Commands {
    let refresh: SyncRefreshAction?

    var body: some Commands {
        CommandGroup(after: .sidebar) {
            Button {
                guard let refresh else { return }
                Task { await refresh() }
            } label: {
                Text("Refresh", tableName: "Sync")
            }
            .keyboardShortcut("r")
            .disabled(refresh == nil)
        }
    }
}
#endif
