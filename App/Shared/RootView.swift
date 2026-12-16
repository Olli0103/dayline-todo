import OpenTodoExtensionBridge
import OpenTodoRepository
import SwiftUI

/// Picks the platform shell. Each platform has its own navigation
/// (docs/design.md › Platform layouts); this is only the switch.
struct RootView: View {
    var body: some View {
        Group {
            #if os(iOS)
            PhoneRootView()
                // One clock for the due texts of every row.
                .minuteClock()
            #elseif os(macOS)
            MacRootView()
            #endif
        }
        // The accent chosen in Settings › Appearance (WP-42).
        .appAccent()
        // A task picked in Spotlight opens in this window (WP-50).
        .opensSpotlightResults()
        // A tapped widget: Today, one of its tasks, or Quick Add (WP-51).
        .onOpenURL { url in _ = AppExtensionLink.open(url) }
        #if os(macOS)
        // Into a window that is open rather than a new one.
        .handlesExternalEvents(preferring: [ExtensionLink.scheme], allowing: ["*"])
        #endif
    }
}

extension EnvironmentValues {
    /// The app's only data source (docs/architecture.md, "Data flow"), set at the app
    /// root. A `FixtureRepository` until the live repository exists (WP-23/24).
    @Entry var repository: any Repository = FixtureRepository.placeholder
}
