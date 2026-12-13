import SwiftUI

/// OpenTodo DesignLab: a design prototype on static fixture data (docs/ux-concept.md).
///
/// It is not the app. It has no repository, no network and no persistence; every
/// change lives in memory until the app quits. It opens directly on the screen named by
/// `--screen=<name>` (see ``LabScreen``), so each concept screen can be rendered and
/// screenshotted on its own. `--dark` forces dark mode, `--ax5` the largest text size,
/// `--contrast` Increase Contrast; the language follows `-AppleLanguages (de)`.
@main
struct DesignLabApp: App {
    @State private var store = LabStore(
        language: LaunchOptions.current.language,
        empty: LaunchOptions.current.screen == .iphoneEmpty)

    var body: some Scene {
        #if os(iOS)
        WindowGroup {
            PhoneShell(store: store, screen: LaunchOptions.current.screen)
                .labEnvironment(.current)
        }
        #else
        WindowGroup(id: MacWindowID.main) {
            MacLaunchRouter(store: store, screen: LaunchOptions.current.screen)
                .labEnvironment(.current)
        }
        .defaultSize(width: 1200, height: 760)
        .defaultLaunchBehavior(LaunchOptions.current.screen == .macQuickEntry ? .suppressed : .automatic)

        // Quick Entry: a floating glass panel over whatever app is in front. In the app
        // it opens from the "Open Quick Add" App Shortcut, which the user binds to a
        // global key in the Shortcuts app (docs/ux-concept.md, Mac).
        Window(Text(lab: "Quick Entry"), id: MacWindowID.quickEntry) {
            MacQuickEntryPanel(store: store)
                .labEnvironment(.current)
        }
        .windowStyle(.plain)
        .windowLevel(.floating)
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(LaunchOptions.current.screen == .macQuickEntry ? .presented : .suppressed)

        Settings {
            MacSettingsView(store: store)
                .labEnvironment(.current)
        }
        #endif
    }
}

extension View {
    /// The fixed clock, calendar, appearance and accessibility overrides of a launch.
    func labEnvironment(_ options: LaunchOptions) -> some View {
        self
            .environment(\.calendar, LabStore.calendar)
            .environment(\.timeZone, LabStore.calendar.timeZone)
            .preferredColorScheme(options.colorScheme)
            .dynamicTypeSize(options.dynamicTypeSize)
            .environment(\._colorSchemeContrast, options.increasedContrast ? .increased : .standard)
            .tint(.iris)
    }
}
