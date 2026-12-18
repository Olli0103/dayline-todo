#if DEBUG
import OpenTodoDesignSystem
import OpenTodoFeatures
import SwiftUI

/// The sign-in flow on a scripted ``SignInScenario``, driven automatically to the
/// screen that scenario is about: its first error, or the first step of its mode.
struct SignInScenarioPreview: View {
    let scenario: SignInScenario
    @State private var model: SignInModel

    init(_ scenario: SignInScenario) {
        self.scenario = scenario
        _model = State(
            initialValue: SignInModel(
                service: FakeSignInService(scenario: scenario), defaultServer: "opentodo.example.com"))
    }

    var body: some View {
        SignInFlowView(model: model)
            .task { await drive() }
    }

    private func drive() async {
        guard model.step == .server, model.history.isEmpty else { return }
        await model.submitServer()
        switch scenario {
        case .tunnelOnly, .accessLogin, .serviceToken, .accessChoice: return
        default: break
        }
        if model.step == .accessLogin { await model.signInWithCloudflare() }
        if model.step == .apiToken, model.error == nil {
            model.apiToken = "ot_preview-not-a-token"
            await model.submitAPIToken()
        }
    }
}

#Preview("Server address") {
    SignInFlowView(model: SignInModel(service: FakeSignInService()))
}

#Preview("Mode A: token") { SignInScenarioPreview(.tunnelOnly) }
#Preview("Encrypted account") { SignInScenarioPreview(.encryptedAccount) }
#Preview("Mode B: Access login") { SignInScenarioPreview(.accessLogin) }
#Preview("Mode C: service token") { SignInScenarioPreview(.serviceToken) }
#Preview("Access: choose") { SignInScenarioPreview(.accessChoice) }

#Preview("Error: offline") { SignInScenarioPreview(.offline) }
#Preview("Error: tunnel down") { SignInScenarioPreview(.tunnelUnavailable) }
#Preview("Error: timeout") { SignInScenarioPreview(.timeout) }
#Preview("Error: challenge") { SignInScenarioPreview(.challenge) }
#Preview("Error: rate limited") { SignInScenarioPreview(.rateLimited) }
#Preview("Error: unsupported version") { SignInScenarioPreview(.unsupportedVersion) }
#Preview("Error: unreadable response") { SignInScenarioPreview(.unreadableResponse) }
#Preview("Error: Access denied") { SignInScenarioPreview(.accessDenied) }
#Preview("Error: Access login required") { SignInScenarioPreview(.accessGate) }
#Preview("Error: Access expired") { SignInScenarioPreview(.accessExpired) }
#Preview("Error: invalid token") { SignInScenarioPreview(.invalidToken) }
#Preview("Error: token expired") { SignInScenarioPreview(.expiredToken) }
#Preview("Error: server error") { SignInScenarioPreview(.serverError) }
#Preview("Problem: read-only token") { SignInScenarioPreview(.readOnlyToken) }

#Preview("German: Access denied") {
    SignInScenarioPreview(.accessDenied)
        .environment(\.locale, Locale(identifier: "de_DE"))
}

#Preview("Extremes: Access login required") {
    PreviewMatrix(PreviewVariant.extremes, width: 390) {
        SignInScenarioPreview(.accessGate)
            .frame(height: 900)
    }
}

#Preview("Extremes: Access choice") {
    PreviewMatrix(PreviewVariant.extremes, width: 390) {
        SignInScenarioPreview(.accessChoice)
            .frame(height: 1200)
    }
}
#endif
