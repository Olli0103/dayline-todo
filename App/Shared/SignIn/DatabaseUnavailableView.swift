import Accessibility
import OpenTodoDesignSystem
import OpenTodoModel
import SwiftUI

/// The full-screen state while the signed-in account's database cannot be used (issue
/// #28): it could not be opened, could not be brought to this version, or was written by a
/// newer version of the app. Shown instead of the account's content, so a database that did
/// not open never looks like an empty account.
///
/// The words are the design system's (``ErrorPresentation``): what is wrong, that the user
/// is still signed in and nothing was deleted, and the unsent changes when the database
/// itself reported them. The only action is Retry, which opens the same database again;
/// nothing here deletes or resets it.
struct DatabaseUnavailableView: View {
    let unavailable: DatabaseUnavailable
    /// `true` while a try runs: Retry waits for it.
    let isRetrying: Bool
    let onRetry: () -> Void

    @Environment(\.locale) private var locale

    var body: some View {
        let presentation = ErrorPresentation(unavailable, locale: locale)
        ContentUnavailableView {
            Label(presentation.title, systemImage: presentation.symbolName)
        } description: {
            VStack(spacing: 8) {
                if let message = presentation.message {
                    Text(verbatim: message)
                }
                ForEach(presentation.details, id: \.self) { detail in
                    Text(verbatim: detail)
                        .font(.footnote)
                        .foregroundStyle(.secondaryText)
                }
            }
        } actions: {
            Button(action: onRetry) {
                Text(ErrorAction.retry.title(locale: locale)).onAccentLabel()
            }
            .buttonStyle(.borderedProminent)
            .disabled(isRetrying)
            .accessibilityIdentifier("databaseUnavailable.retry")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("databaseUnavailable")
        .onAppear {
            AccessibilityNotification.Announcement(presentation.title).post()
        }
    }
}

#if DEBUG
#Preview("Database can't be opened") {
    DatabaseUnavailableView(unavailable: DatabaseUnavailable(.openFailed), isRetrying: false, onRetry: {})
}

#Preview("Migration failed, 3 unsent changes") {
    DatabaseUnavailableView(
        unavailable: DatabaseUnavailable(.migrationFailed, unsentChangeCount: 3), isRetrying: false, onRetry: {})
}

#Preview("Newer version, German") {
    DatabaseUnavailableView(unavailable: DatabaseUnavailable(.newerSchema), isRetrying: false, onRetry: {})
        .environment(\.locale, Locale(identifier: "de_DE"))
}
#endif
