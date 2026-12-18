// Tests, previews and the Debug launch arguments only: no Release build contains this file's
// code (audit I-14; scripts/release/verify_archive.py fails an app that does).
#if DEBUG
import OpenTodoModel

extension SignInGateModel {
    /// The gate on fake auth, for fixture data and the `--sign-in-scenario=<name>` and
    /// `--show-sign-in` launch arguments (the app's `SignInGateModel.forApp`). It makes no
    /// network requests.
    ///
    /// - Without `account`: the sign-in flow, scripted by `scenario`.
    /// - With `account` and a scenario that has a ``SignInScenario/signInAgainReason``:
    ///   signed in, with "Sign in again". For an ended Access session the re-login
    ///   (``onSignInAgain``) is the scenario's scripted Access login, in a fresh session
    ///   for "Sign in with another account" (issue #123).
    /// - With `account` otherwise: signed in. A sign-in after sign-out is scripted by
    ///   `scenario`.
    public static func fake(
        scenario: SignInScenario,
        account: SignedInAccount?,
        delay: Duration = .zero,
        defaultServer: String = ""
    ) -> SignInGateModel {
        let reason = account == nil ? nil : scenario.signInAgainReason
        let gate = SignInGateModel(account: account, signInAgainReason: reason) {
            SignInModel(service: FakeSignInService(scenario: scenario, delay: delay), defaultServer: defaultServer)
        }
        if let account, reason == .accessExpired {
            let service = FakeSignInService(scenario: scenario, delay: delay)
            gate.onSignInAgain = { (freshSession: Bool) async throws(AppError) -> Bool in
                let outcome = try await service.signInWithAccess(
                    at: account.server, freshSession: freshSession, route: account.accessLoginRoute ?? .webView)
                if case .signedIn = outcome { return true }
                return false
            }
        }
        return gate
    }
}
#endif
