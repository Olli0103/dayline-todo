import Accessibility
import OpenTodoDesignSystem
import OpenTodoModel
import SwiftUI

/// The full-screen state for "offline without cache" (docs/design.md, "States every
/// screen must handle"): the server can't be reached, or needs a new sign-in, and this
/// device has no copy of the tasks yet. Offers Retry and Sign in. Any list screen shows
/// this instead of an empty list, so the user never sees a misleading empty Inbox.
///
/// The headline names the cause with the design system's wording for `error`
/// ("You're offline", "Your server isn't reachable right now", "Sign in again", …).
struct NoCachedDataView: View {
    let error: AppError
    let onRetry: () -> Void
    let onSignIn: () -> Void

    @Environment(\.locale) private var locale

    var body: some View {
        let presentation = ErrorPresentation(error, locale: locale)
        ContentUnavailableView {
            Label(presentation.title, systemImage: presentation.symbolName)
        } description: {
            VStack(spacing: 8) {
                message(presentation)
                ForEach(presentation.details, id: \.self) { detail in
                    Text(verbatim: detail)
                        .font(.footnote)
                        .foregroundStyle(.secondaryText)
                }
            }
        } actions: {
            if error.requiresSignIn {
                signInButton(prominent: true).buttonStyle(.borderedProminent)
                retryButton(prominent: false).buttonStyle(.bordered)
            } else {
                retryButton(prominent: true).buttonStyle(.borderedProminent)
                signInButton(prominent: false).buttonStyle(.bordered)
            }
        }
        .accessibilityIdentifier("noCachedData")
        .onAppear {
            AccessibilityNotification.Announcement(presentation.title).post()
        }
    }

    @ViewBuilder
    private func message(_ presentation: ErrorPresentation) -> some View {
        if error.requiresSignIn, let message = presentation.message {
            Text(verbatim: message)
        } else {
            Text(
                "There's no copy of your tasks on this device yet. They appear as soon as your server can be reached.",
                tableName: "SignIn")
        }
    }

    /// `prominent`: on the accent fill, so the label is ``SwiftUI/View/onAccentLabel()``.
    private func retryButton(prominent: Bool) -> some View {
        Button(action: onRetry) {
            label(ErrorAction.retry, prominent: prominent)
        }
        .accessibilityIdentifier("noCachedData.retry")
    }

    private func signInButton(prominent: Bool) -> some View {
        Button(action: onSignIn) {
            label(ErrorAction.signIn, prominent: prominent)
        }
        .accessibilityIdentifier("noCachedData.signIn")
    }

    @ViewBuilder
    private func label(_ action: ErrorAction, prominent: Bool) -> some View {
        if prominent {
            Text(action.title(locale: locale)).onAccentLabel()
        } else {
            Text(action.title(locale: locale))
        }
    }
}

#if DEBUG
#Preview("Offline without cache") {
    NoCachedDataView(error: .offline, onRetry: {}, onSignIn: {})
}

#Preview("Tunnel down without cache") {
    NoCachedDataView(error: .tunnelUnavailable(cfRay: "0000000000000000-AAA"), onRetry: {}, onSignIn: {})
}

#Preview("Access expired without cache, largest text") {
    NoCachedDataView(error: .accessExpired, onRetry: {}, onSignIn: {})
        .previewVariant(PreviewVariant(dynamicTypeSize: .accessibility5))
}

#Preview("Offline without cache, German") {
    NoCachedDataView(error: .offline, onRetry: {}, onSignIn: {})
        .environment(\.locale, Locale(identifier: "de_DE"))
}
#endif
