import OpenTodoModel

/// Everything the sign-in flow needs from the network and the Access login.
///
/// Every failure is already classified into an ``AppError`` (docs/architecture.md,
/// "Error taxonomy"); ``SignInModel`` only decides what to show and offer. The real
/// implementation comes with the API client (WP-20) and the Access login web view and
/// Keychain (WP-21). Tests, previews and the Debug launch arguments use the scripted
/// `FakeSignInService`, which Release builds don't contain.
public protocol SignInService: Sendable {
    /// Finds out whether the server answers and what protects it.
    ///
    /// Real implementation: `GET /api/v1/health` (then `/healthz`) without credentials,
    /// redirects not followed. A redirect to the Access login or an Access login page
    /// means Cloudflare Access (returned as a probe result, not as `accessGate`).
    /// A server below the minimum version throws `contract`.
    func probe(_ server: ServerAddress) async throws(AppError) -> ServerProbe

    /// Runs the Cloudflare Access login (mode B) and returns the Access credential.
    ///
    /// Real implementation: the app's own web view with a non-persistent data store
    /// per server profile (WP-21). It never reads cookies of Safari or another browser.
    /// With `freshSession`, the web view's data store is emptied first, so the user can
    /// sign in with another account ("Sign in with another account" after `accessDenied`).
    ///
    /// `route` picks the app's web view or the system browser ("mode T", issue #115);
    /// both return the same kind of credential.
    func signInWithAccess(
        at server: ServerAddress, freshSession: Bool, route: AccessLoginRoute
    ) async throws(AppError) -> AccessLoginOutcome

    /// Whether ``signInWithAccess(at:freshSession:route:)`` can run in the system browser.
    var offersBrowserAccessLogin: Bool { get }

    /// Checks that Cloudflare Access lets the service token through (mode C).
    func verifyServiceToken(_ token: ServiceToken, at server: ServerAddress) async throws(AppError)

    /// Checks the pasted OpenTodo API token (`GET /api/v1/me`), sending the Access
    /// credential too when there is one.
    func validateToken(
        _ token: Secret,
        at server: ServerAddress,
        access: AccessCredential?
    ) async throws(AppError) -> TokenInfo
}

extension SignInService {
    /// The Access login in the app's web view.
    public func signInWithAccess(at server: ServerAddress, freshSession: Bool) async throws(AppError) -> AccessLoginOutcome {
        try await signInWithAccess(at: server, freshSession: freshSession, route: .webView)
    }
}
