#if os(iOS)
import SwiftUI

/// Edit › Find… (⌘F) asks for the search field. The request waits until Search is on screen.
@Observable
@MainActor
final class SearchFieldRequest {
    private(set) var isWaiting = false

    func request() { isWaiting = true }

    /// Takes the request, once.
    /// - Returns: `false` when there was none.
    func take() -> Bool {
        defer { isWaiting = false }
        return isWaiting
    }
}

extension EnvironmentValues {
    /// The window's Find… request; `nil` outside the shell.
    @Entry var searchFieldRequest: SearchFieldRequest? = nil
}
#endif
