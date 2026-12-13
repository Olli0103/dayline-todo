#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// Placeholder rows for the first load (docs/design.md "Loading"): redacted task rows
/// with the anatomy and size of real rows (``TaskRowPlaceholder``), in the list style
/// and insets of the real list, so nothing moves when the tasks arrive. Later updates
/// never blank a list. VoiceOver hears "Loading" once.
struct LoadingList: View {
    var kind = ListKind.tasks

    var body: some View {
        List {
            ForEach(0..<8, id: \.self) { index in
                TaskRowPlaceholder(index)
                    .taskListRowInsets()
            }
        }
        .listKind(kind)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Loading", tableName: "Status"))
        .accessibilityIdentifier("loading-list")
    }
}

/// No local copy and no server: says why, with the actions that can help: Retry, or
/// Sign in where the error needs a new sign-in (``UnavailableActions``, issue #126). Never
/// an empty list that looks like "nothing to do". The system's `ContentUnavailableView`
/// on the screen background: no glass, no card.
struct UnavailableView: View {
    let error: AppError
    let retry: @MainActor () async -> Void

    @Environment(\.locale) private var locale

    var body: some View {
        let presentation = ErrorPresentation(error, locale: locale)
        ContentUnavailableView {
            Label(presentation.title, systemImage: presentation.symbolName)
        } description: {
            if let message = presentation.message {
                Text(verbatim: message)
            }
        } actions: {
            UnavailableActions(error: error, retry: retry)
        }
        .accessibilityIdentifier("unavailable-view")
    }
}
#endif
