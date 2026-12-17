import OpenTodoExtensionBridge
import OpenTodoFeatures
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
        .windowRoot()
    }
}

#if os(iOS)
/// One task in a window of its own, on iPad.
struct TaskWindowRootView: View {
    let ref: TaskRef?

    var body: some View {
        TaskWindow(ref: ref)
            .windowRoot()
    }
}
#endif

extension View {
    /// What every window of the app has at its root.
    fileprivate func windowRoot() -> some View {
        // The accent chosen in Settings › Appearance (WP-42).
        appAccent()
        // Which of several windows takes a reminder, a Spotlight result or a tapped widget.
        .tracksRequestWindow()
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

/// `nil` where nobody gave the views a repository.
private struct RepositoryKey: EnvironmentKey {
    static let defaultValue: (any Repository)? = nil
}

extension EnvironmentValues {
    /// The app's only data source (docs/architecture.md, "Data flow"), set at the app root
    /// with `.environment(\.repository, …)`. A view hierarchy of its own (an `NSPanel`'s
    /// hosting controller) inherits nothing from there and has to be given it as well.
    ///
    /// Without one, a Debug build stops here: the sample data a view would otherwise get
    /// looks like the account's and hides the mistake. Release shows the sample data, as
    /// previews and the test runner do, which draw single views.
    ///
    /// Read-only, because SwiftUI reads a writable value before it sets it, and that read
    /// looks like a missing repository.
    var repository: any Repository {
        if let injectedRepository { return injectedRepository }
        assert(
            RepositoryInjection.isOptional,
            "No repository in this view's environment: add .environment(\\.repository, …) where its hierarchy starts.")
        return FixtureRepository.placeholder
    }

    fileprivate var injectedRepository: (any Repository)? {
        get { self[RepositoryKey.self] }
        set { self[RepositoryKey.self] = newValue }
    }
}

extension View {
    /// Gives this hierarchy its ``EnvironmentValues/repository``. SwiftUI's own
    /// `environment(_:_:)` needs a writable value, which that one is not.
    func environment(
        _: KeyPath<EnvironmentValues, any Repository>, _ repository: any Repository
    ) -> some View {
        environment(\.injectedRepository, repository)
    }
}

private enum RepositoryInjection {
    /// Xcode's previews and the unit and snapshot tests draw views without the app's root.
    /// UI tests run the real app in a process of its own and are not exempt.
    static let isOptional =
        ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
        || NSClassFromString("XCTestCase") != nil
}
