import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The buttons of a list without a local copy (`ListPhase.unavailable`; iPhone
/// `UnavailableView`, Mac `MacUnavailableView`), issue #126: the actions that help with
/// `error` (``SignInGateModel/screenRecoveries(for:)``), the first one prominent. Retry
/// retries the sync; Sign in, "Paste token again" and "Sign in with another account" go to
/// the sign-in gate, as its "Sign in again" banner does (``SignInGateModel/recover(_:from:)``).
/// Without a gate (previews) only Retry is offered.
struct UnavailableActions: View {
    let error: AppError
    let retry: @MainActor () async -> Void

    @Environment(\.locale) private var locale
    @Environment(SignInGateModel.self) private var gate: SignInGateModel?

    var body: some View {
        let recoveries =
            gate?.screenRecoveries(for: error)
            ?? SignInGateModel.screenRecoveries(for: error, signedIn: false)
        ForEach(Array(recoveries.enumerated()), id: \.element) { index, recovery in
            let action = ErrorAction(recovery)
            if index == 0 {
                Button {
                    Task { await perform(recovery) }
                } label: {
                    Text(action.title(locale: locale)).onAccentLabel()
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("unavailable-\(action.rawValue)")
            } else {
                Button(action.title(locale: locale)) {
                    Task { await perform(recovery) }
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("unavailable-\(action.rawValue)")
            }
        }
    }

    private func perform(_ recovery: SignInModel.Recovery) async {
        if recovery == .retry {
            await retry()
        } else {
            await gate?.recover(recovery, from: error)
        }
    }
}
