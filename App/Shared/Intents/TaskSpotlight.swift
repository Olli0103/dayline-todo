import CoreSpotlight
import Foundation
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI
import UniformTypeIdentifiers

/// The app's open tasks in Spotlight (WP-50): one item per task with its title and its
/// project's name, nothing else (no notes). What goes in, and when, is
/// ``SpotlightTaskIndexer``'s (tested in OpenTodoFeatures); this is only the Core Spotlight
/// side. Every item is in one domain, so clearing removes exactly the app's tasks.
struct CoreSpotlightTaskIndex: SpotlightTaskIndex {
    static let domain = "tasks"

    func index(_ items: [TaskSummary]) async throws {
        let searchable = items.map { item in
            let attributes = CSSearchableItemAttributeSet(contentType: .text)
            attributes.title = item.title
            attributes.displayName = item.title
            // The project under the title, like a list row; the Inbox and planned tasks
            // without a project show only the title.
            attributes.contentDescription = item.projectName
            return CSSearchableItem(
                uniqueIdentifier: item.id.rawValue, domainIdentifier: Self.domain, attributeSet: attributes)
        }
        try await CSSearchableIndex.default().indexSearchableItems(searchable)
    }

    func remove(_ ids: [TaskID]) async throws {
        try await CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: ids.map(\.rawValue))
    }

    func removeAll() async throws {
        try await CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [Self.domain])
    }
}

extension View {
    /// Shows a task picked in Spotlight: the window that gets the activity asks
    /// ``AppIntentBridge`` to open it, like Open Today does.
    func opensSpotlightResults() -> some View {
        modifier(OpensSpotlightResults())
    }

    /// Shows what Open Today, Open Inbox and Spotlight ask for: `open` is called with each
    /// request this window takes, when it appears and whenever a new one arrives.
    func takesOpenRequests(_ open: @escaping @MainActor (OpenRequest) -> Void) -> some View {
        modifier(OpenRequestHost(open: open))
    }
}

/// Implements `View.opensSpotlightResults()`. The index holds the tasks of the owner the
/// window shows (it is cleared before another account's tasks go in), so the request is
/// made for that owner; a window of another owner does not open it (issue #54).
private struct OpensSpotlightResults: ViewModifier {
    @Environment(\.routeOwner) private var owner

    func body(content: Content) -> some View {
        content.onContinueUserActivity(CSSearchableItemActionType) { activity in
            guard let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String, !id.isEmpty else {
                return
            }
            AppIntentBridge.shared.request(.task(TaskID(id)), owner: owner)
        }
    }
}

/// Implements `View.takesOpenRequests(_:)`.
private struct OpenRequestHost: ViewModifier {
    let open: @MainActor (OpenRequest) -> Void

    @State private var bridge = AppIntentBridge.shared
    @Environment(\.routeOwner) private var owner

    func body(content: Content) -> some View {
        content
            .onAppear(perform: take)
            .onChange(of: bridge.openRequests.count) { _, _ in take() }
    }

    private func take() {
        guard let request = AppIntentBridge.shared.takeOpenRequest(for: owner) else { return }
        open(request)
    }
}
