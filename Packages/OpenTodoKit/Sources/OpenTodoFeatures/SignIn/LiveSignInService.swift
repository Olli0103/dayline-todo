import Foundation
import OpenTodoAPI
import OpenTodoModel

/// The real ``SignInService`` (WP-21) over the API client.
///
/// - **Probe:** `GET /api/v1/health` without any credential. OpenTodo's health JSON means
///   mode A (tunnel only, or WARP); the server version is checked against the supported
///   minimum. `accessGate` (the test server's `302` to its `/cdn-cgi/access/login/…` path
///   with `WWW-Authenticate: Cloudflare-Access`) means Cloudflare Access: the login (mode B)
///   is the only way offered (decision D4). If the owner lets Access bypass the health
///   path, the probe sees mode A, and the token check then meets `accessGate`; the flow's
///   "Sign in" recovery runs the Access login, so sign-in works either way.
/// - **Access login:** the ``AccessLoginPresenter`` of the chosen ``AccessLoginRoute`` (the
///   app's web view, or the system browser of ``BrowserAccessLogin``), then the health probe
///   again **with** the new credential: OpenTodo's JSON proves it gets through. When the
///   user leaves the web view for the browser (``AccessLoginOutcome/continueInBrowser``),
///   the sign-in flow starts the browser login; without one, that ends the login like
///   Cancel.
/// - **Token:** `GET /api/v1/me` with the token and the Access credential. The scope must
///   be `full` (or `admin`/`app`, which act as `full`); a workspace-limited token (`otw_…`,
///   or a 403 `token_restricted`) and a 403 `insufficient_scope` are `insufficientScope`.
///   Then the health version once more, because behind Access the probe could not read it.
///
/// Every failure is an ``AppError``; OpenTodo refusals outside the taxonomy become
/// `contract`. Requests are not retried here: the user has Retry, and the screen should
/// not hang.
public struct LiveSignInService: SignInService {
    private let transport: any HTTPTransport
    private let presenter: any AccessLoginPresenter
    private let browserPresenter: (any AccessLoginPresenter)?
    private let environment: ClientEnvironment
    private let retryPolicy: RetryPolicy

    /// - Parameters:
    ///   - presenter: the Access login in the app's web view.
    ///   - browserPresenter: the Access login in the system browser (``BrowserAccessLogin``);
    ///     `nil` offers only the web view.
    public init(
        transport: any HTTPTransport,
        presenter: any AccessLoginPresenter,
        browserPresenter: (any AccessLoginPresenter)? = nil,
        environment: ClientEnvironment = .live,
        retryPolicy: RetryPolicy = .never
    ) {
        self.transport = transport
        self.presenter = presenter
        self.browserPresenter = browserPresenter
        self.environment = environment
        self.retryPolicy = retryPolicy
    }

    public var offersBrowserAccessLogin: Bool { browserPresenter != nil }

    public func probe(_ server: ServerAddress) async throws(AppError) -> ServerProbe {
        let client = try makeClient(server, auth: NoAuth())
        do {
            let health = try await client.health()
            _ = try ServerCompatibility.evaluate(reported: health.version)
            return ServerProbe(protection: .tunnelOnly, serverVersion: health.version)
        } catch AppError.accessGate, AppError.accessExpired {
            return ServerProbe(protection: .cloudflareAccess(methods: [.login]))
        } catch {
            throw Self.appError(error)
        }
    }

    public func signInWithAccess(
        at server: ServerAddress, freshSession: Bool, route: AccessLoginRoute
    ) async throws(AppError) -> AccessLoginOutcome {
        guard !server.usesHTTP else { throw .contract() }
        let token: Secret
        let chosen = route == .systemBrowser ? browserPresenter ?? presenter : presenter
        switch await chosen.logIn(at: server, freshSession: freshSession) {
        case let .token(value): token = value
        case .cancelled: return .cancelled
        case .continueInBrowser: return browserPresenter == nil ? .cancelled : .continueInBrowser
        case let .failed(error): throw error
        }
        let credential = AccessCredential.loginToken(token)
        let client = try makeClient(server, auth: Self.auth(token: nil, access: credential))
        do {
            let health = try await client.health()
            _ = try ServerCompatibility.evaluate(reported: health.version)
        } catch {
            throw Self.appError(error)
        }
        return .signedIn(credential)
    }

    /// Mode C is designed but not built (decision D4: the test server has no Service Auth
    /// policy). A service token would meet the Access login there, so this answers what
    /// the server would: `accessGate`.
    public func verifyServiceToken(_ token: ServiceToken, at server: ServerAddress) async throws(AppError) {
        throw server.usesHTTP ? .contract() : .accessGate
    }

    public func validateToken(
        _ token: Secret, at server: ServerAddress, access: AccessCredential?
    ) async throws(AppError) -> TokenInfo {
        // "Such a token's secret starts with otw_" (upstream API, "Tokens limited to
        // workspaces"): it can never sync, so it is refused before it is sent anywhere.
        if token.revealedValue.hasPrefix("otw_") { throw .insufficientScope }
        let client = try makeClient(server, auth: Self.auth(token: token, access: access))
        let me: MeResponse
        do {
            me = try await client.me()
        } catch {
            throw Self.appError(error)
        }
        var version: String?
        do {
            version = try await client.health().version
            _ = try ServerCompatibility.evaluate(reported: version)
        } catch AppError.contract(let reported?, let minimum) {
            throw AppError.contract(serverVersion: reported, minimumVersion: minimum)
        } catch {
            // The token works; a missing version only means "unknown".
        }
        return TokenInfo(
            scope: TokenScope(serverValue: me.auth?.scope ?? ""),
            tokenName: me.auth?.tokenName,
            accountName: me.user?.name,
            serverVersion: version,
            userID: me.user?.id,
            encryptionEnabled: me.encryptionEnabled)
    }

    // MARK: - Helpers

    private func makeClient(_ server: ServerAddress, auth: any AuthProvider) throws(AppError) -> OpenTodoClient {
        guard let configuration = ServerConfiguration(baseURL: server.url) else { throw .contract() }
        return OpenTodoClient(
            server: configuration, transport: transport, auth: auth, retryPolicy: retryPolicy,
            environment: environment)
    }

    /// The providers for a sign-in request: nothing has been accepted yet.
    static func auth(token: Secret?, access: AccessCredential?) -> any AuthProvider {
        var providers: [any AuthProvider] = []
        if let token { providers.append(OpenTodoTokenAuth(token: OpenTodoAPI.Secret(token.revealedValue))) }
        if let access { providers.append(CloudflareAccessAuth(access.apiCredential)) }
        return ComposedAuth(providers)
    }

    /// The taxonomy case for anything the client threw.
    static func appError(_ error: any Error) -> AppError {
        switch error {
        case let error as AppError:
            return error
        case let refusal as OpenTodoRefusal where refusal.isScopeProblem:
            return .insufficientScope
        default:
            // Another OpenTodo refusal, a cancellation or an unexpected error: nothing the
            // sign-in flow can act on except showing that the answer was not understood.
            return .contract()
        }
    }
}

extension AccessCredential {
    /// The API client's form of this credential.
    var apiCredential: CloudflareAccessCredential {
        switch self {
        case let .loginToken(token):
            .accessToken(OpenTodoAPI.Secret(token.revealedValue))
        case let .serviceToken(token):
            .serviceToken(
                clientID: OpenTodoAPI.Secret(token.clientID.revealedValue),
                clientSecret: OpenTodoAPI.Secret(token.clientSecret.revealedValue))
        }
    }
}
