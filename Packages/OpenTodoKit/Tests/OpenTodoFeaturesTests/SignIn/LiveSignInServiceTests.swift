import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing
@testable import OpenTodoFeatures

@Suite("LiveSignInService")
struct LiveSignInServiceTests {
    private func service(_ transport: ScriptedTransport, presenter: ScriptedPresenter = ScriptedPresenter())
        -> LiveSignInService
    {
        LiveSignInService(transport: transport, presenter: presenter, environment: testEnvironment)
    }

    private func failure<T>(_ body: () async throws -> T) async -> AppError? {
        do {
            _ = try await body()
            return nil
        } catch {
            return error as? AppError
        }
    }

    // MARK: Probe

    @Test("Health JSON without credentials is mode A, with the server version")
    func probeTunnelOnly() async throws {
        let transport = ScriptedTransport()
        transport.on("/api/v1/health", Answer.health("1.15.0"))
        let probe = try await service(transport).probe(liveServer)
        #expect(probe == ServerProbe(protection: .tunnelOnly, serverVersion: "1.15.0"))
        let request = try #require(transport.requests.first)
        #expect(request.headers["Authorization"] == nil)
        #expect(request.headers["cf-access-token"] == nil)
    }

    @Test("The Access 302 to the same host's login path is mode B, login only (D4)")
    func probeAccess() async throws {
        let transport = ScriptedTransport()
        transport.on("/api/v1/health", Answer.accessGate)
        let probe = try await service(transport).probe(liveServer)
        #expect(probe == ServerProbe(protection: .cloudflareAccess(methods: [.login])))
        // The redirect was classified, not followed.
        #expect(transport.requests.map(\.url.path) == ["/api/v1/health"])
    }

    @Test(
        "Probe failures keep their taxonomy case",
        arguments: [
            (Answer.tunnelDown, AppError.tunnelUnavailable()),
            (Answer.accessDenied, .accessDenied()),
            (Answer.health("1.5.0"), .contract(serverVersion: "1.5.0", minimumVersion: "1.6.0")),
            (Answer.json(200, "not json"), .contract()),
            (Answer.openTodoError(404, "not_found"), .contract(minimumVersion: "1.6.0")),
        ])
    func probeFailures(answer: @escaping ScriptedTransport.Handler, expected: AppError) async {
        let transport = ScriptedTransport()
        transport.on("/api/v1/health", answer)
        #expect(await failure { try await service(transport).probe(liveServer) } == expected)
    }

    @Test("No network is offline")
    func probeOffline() async {
        #expect(await failure { try await service(ScriptedTransport()).probe(liveServer) } == .offline)
    }

    @Test("Local HTTP verifies the token at its origin without Access", arguments: [
        "http://192.168.1.10:3000", "http://nas.local", "http://localhost:8080",
    ])
    func localSignIn(input: String) async throws {
        let server = try ServerAddress(parsing: input)
        let transport = ScriptedTransport()
        transport.on("/api/v1/health", Answer.health())
        transport.on("/api/v1/me", Answer.me())
        let login = service(transport)
        #expect(try await login.probe(server).protection == .tunnelOnly)
        let info = try await login.validateToken(
            Secret(liveToken), at: server, access: .loginToken(Secret(liveAccessToken)))
        #expect(info.scope == .full)
        #expect(transport.requests.allSatisfy { Origin($0.url) == Origin(server.url) && $0.headers["cf-access-token"] == nil })
        #expect(transport.requests(to: "/api/v1/me").first?.headers["Authorization"] == "Bearer \(liveToken)")
    }

    @Test("An encrypted account can be declined before handing credentials to the gate")
    @MainActor
    func encryptedAccount() async throws {
        let transport = ScriptedTransport()
        transport.on("/api/v1/health", Answer.health())
        transport.on(
            "/api/v1/me",
            Answer.json(
                200,
                #"{"user":{"id":"a"},"auth":{"scope":"full"},"encryption":{"enabled":true,"keyVersion":2}}"#),
            Answer.me(id: "b"))
        let model = SignInModel(service: service(transport), defaultServer: liveHost)
        var accepted: [String?] = []
        model.onFinish = { accepted.append($0.account.userID) }
        await model.submitServer()
        model.apiToken = liveToken
        await model.submitAPIToken()
        try #require(model.step == .done)
        #expect(model.showsEncryptionNotice)
        try #require(model.canGoBack)
        model.goBack()
        model.finish()
        #expect(accepted.isEmpty)
        #expect(model.step == .apiToken)
        #expect(model.apiToken.isEmpty)
        #expect(model.result == nil)
        #expect(!model.showsEncryptionNotice)

        model.apiToken = "ot_test_other_account"
        await model.submitAPIToken()
        #expect(model.step == .done)
        #expect(!model.showsEncryptionNotice)
        #expect(!model.canGoBack)
        model.finish()
        #expect(accepted == ["b"])
        #expect(transport.requests(to: "/api/v1/me").count == 2)
    }

    @Test("Start on the encryption notice hands off the account exactly once")
    @MainActor
    func encryptedAccountHandoff() async throws {
        let transport = ScriptedTransport()
        transport.on("/api/v1/health", Answer.health())
        transport.on("/api/v1/me", Answer.json(200, #"{"auth":{"scope":"full"},"encryption":{"enabled":true}}"#))
        let model = SignInModel(service: service(transport), defaultServer: liveHost)
        var accepted = 0
        model.onFinish = { _ in accepted += 1 }
        await model.submitServer()
        model.apiToken = liveToken
        await model.submitAPIToken()
        try #require(model.showsEncryptionNotice)
        #expect(accepted == 0)
        model.finish()
        model.finish()
        model.goBack()
        #expect(accepted == 1)
        #expect(!model.canGoBack)
        #expect(model.step == .done)
    }

    @Test("HTTP rejects Access and never follows a redirect off origin")
    func localRefusesAccess() async throws {
        let server = try ServerAddress(parsing: "http://nas.local")
        let transport = ScriptedTransport()
        let presenter = ScriptedPresenter()
        let login = service(transport, presenter: presenter)
        transport.on("/api/v1/health", Answer.accessGate)
        transport.on("/api/v1/me") { request in
            HTTPResponse(statusCode: 307, headers: ["location": "http://other.local/me"], url: request.url)
        }
        #expect(await failure { try await login.probe(server) } == .contract())
        #expect(await failure { try await login.validateToken(Secret(liveToken), at: server, access: nil) } == .contract())
        for route in [AccessLoginRoute.webView, .systemBrowser] {
            #expect(await failure { try await login.signInWithAccess(at: server, freshSession: false, route: route) } == .contract())
        }
        #expect(presenter.calls.isEmpty)
        #expect(transport.requests.map(\.url.path) == ["/api/v1/health", "/api/v1/me"])
    }

    // MARK: Access login

    @Test("The login's token is checked against the server and returned as mode B")
    func accessLogin() async throws {
        let transport = ScriptedTransport()
        transport.on("/api/v1/health", Answer.health())
        let presenter = ScriptedPresenter()
        let outcome = try await service(transport, presenter: presenter).signInWithAccess(
            at: liveServer, freshSession: true)
        #expect(outcome == .signedIn(.loginToken(Secret(liveAccessToken))))
        #expect(presenter.calls == [.logIn(liveServer, freshSession: true)])
        let check = try #require(transport.requests.first)
        #expect(check.url.host() == liveHost)
        #expect(check.headers["cf-access-token"] == liveAccessToken)
        #expect(check.headers["Authorization"] == nil)
    }

    @Test("A closed login is cancelled, and nothing is sent")
    func accessLoginCancelled() async throws {
        let transport = ScriptedTransport()
        let outcome = try await service(transport, presenter: ScriptedPresenter(.cancelled)).signInWithAccess(
            at: liveServer, freshSession: false)
        #expect(outcome == .cancelled)
        #expect(transport.requests.isEmpty)
    }

    @Test(
        "Access login failures",
        arguments: [
            (Answer.accessGate, AppError.accessGate),
            (Answer.accessDenied, .accessDenied()),
            (Answer.tunnelDown, .tunnelUnavailable()),
        ])
    func accessLoginFailures(answer: @escaping ScriptedTransport.Handler, expected: AppError) async {
        let transport = ScriptedTransport()
        transport.on("/api/v1/health", answer)
        #expect(
            await failure { try await service(transport).signInWithAccess(at: liveServer, freshSession: false) }
                == expected)
    }

    @Test("A web view that could not load reports its error")
    func accessLoginWebFailure() async {
        let presenter = ScriptedPresenter(.failed(.offline))
        #expect(
            await failure {
                try await service(ScriptedTransport(), presenter: presenter).signInWithAccess(
                    at: liveServer, freshSession: false)
            } == .offline)
    }

    @Test("Mode C is not built (D4): a service token meets the Access gate")
    func serviceToken() async {
        let token = ServiceToken(clientID: Secret("id"), clientSecret: Secret("secret"))
        #expect(await failure { try await service(ScriptedTransport()).verifyServiceToken(token, at: liveServer) } == .accessGate)
    }

    // MARK: Token

    @Test("A Full token is accepted; both credentials go to the configured host")
    func validateFullToken() async throws {
        let transport = ScriptedTransport()
        transport.on("/api/v1/me", Answer.me())
        transport.on("/api/v1/health", Answer.health("1.15.0"))
        let info = try await service(transport).validateToken(
            Secret(liveToken), at: liveServer, access: .loginToken(Secret(liveAccessToken)))
        #expect(info.scope == .full)
        #expect(info.accountName == "Alex Example")
        #expect(info.tokenName == "iPhone")
        #expect(info.userID == "user-1")
        #expect(info.serverVersion == "1.15.0")
        for request in transport.requests {
            #expect(request.url.host() == liveHost)
            #expect(request.headers["cf-access-token"] == liveAccessToken)
        }
        #expect(transport.requests(to: "/api/v1/me").first?.headers["Authorization"] == "Bearer \(liveToken)")
        // Health needs no token.
        #expect(transport.requests(to: "/api/v1/health").first?.headers["Authorization"] == nil)
    }

    @Test("A read token is reported with its scope (the model asks for a Full token)")
    func validateReadToken() async throws {
        let transport = ScriptedTransport()
        transport.on("/api/v1/me", Answer.me(scope: "read"))
        transport.on("/api/v1/health", Answer.health())
        let info = try await service(transport).validateToken(Secret(liveToken), at: liveServer, access: nil)
        #expect(info.scope == .read)
        #expect(!info.scope.canSync)
    }

    @Test("A workspace-limited token (otw_) is refused before it is sent")
    func workspaceToken() async {
        let transport = ScriptedTransport()
        #expect(
            await failure {
                try await service(transport).validateToken(Secret("otw_limited"), at: liveServer, access: nil)
            } == .insufficientScope)
        #expect(transport.requests.isEmpty)
    }

    @Test(
        "Token failures",
        arguments: [
            (Answer.openTodoError(401, "unauthorized"), AppError.unauthorized),
            (Answer.openTodoError(403, "token_restricted"), .insufficientScope),
            (Answer.openTodoError(403, "insufficient_scope"), .insufficientScope),
            (Answer.openTodoError(403, "forbidden"), .contract()),
            (Answer.accessGate, .accessGate),
            (Answer.openTodoError(500, "internal"), .server(statusCode: 500)),
        ])
    func tokenFailures(answer: @escaping ScriptedTransport.Handler, expected: AppError) async {
        let transport = ScriptedTransport()
        transport.on("/api/v1/me", answer)
        #expect(
            await failure { try await service(transport).validateToken(Secret(liveToken), at: liveServer, access: nil) }
                == expected)
    }

    @Test("A server below the minimum version is refused even when the token works")
    func tooOldAfterToken() async {
        let transport = ScriptedTransport()
        transport.on("/api/v1/me", Answer.me())
        transport.on("/api/v1/health", Answer.health("1.5.0"))
        #expect(
            await failure { try await service(transport).validateToken(Secret(liveToken), at: liveServer, access: nil) }
                == .contract(serverVersion: "1.5.0", minimumVersion: "1.6.0"))
    }

    @Test("An unreadable version after a working token is unknown, not a failure")
    func versionUnknown() async throws {
        let transport = ScriptedTransport()
        transport.on("/api/v1/me", Answer.me())
        let info = try await service(transport).validateToken(Secret(liveToken), at: liveServer, access: nil)
        #expect(info.serverVersion == nil)
    }

    // MARK: The whole flow

    @MainActor
    @Test("Mode B end to end through SignInModel: probe, Access login, token, done")
    func flowModeB() async throws {
        let transport = ScriptedTransport()
        transport.on("/api/v1/health", Answer.accessGate, Answer.health("1.15.0"))
        transport.on("/api/v1/me", Answer.me())
        let model = SignInModel(service: service(transport), defaultServer: liveHost)
        await model.submitServer()
        #expect(model.step == .accessLogin)
        await model.signInWithCloudflare()
        #expect(model.step == .apiToken)
        model.apiToken = liveToken
        await model.submitAPIToken()
        #expect(model.step == .done)
        let result = try #require(model.result)
        #expect(result.account.connectionMode == .accessLogin)
        #expect(result.account.serverVersion == "1.15.0")
        #expect(result.account.userID == "user-1")
        #expect(result.credentials.access == .loginToken(Secret(liveAccessToken)))
        #expect(transport.requests.allSatisfy { $0.url.host() == liveHost })
    }

    @MainActor
    @Test("Health bypassed by Access: the token step meets the gate and the Sign in recovery logs in")
    func flowHealthBypassed() async throws {
        let transport = ScriptedTransport()
        transport.on("/api/v1/health", Answer.health("1.15.0"))
        transport.on("/api/v1/me", Answer.accessGate, Answer.me())
        let model = SignInModel(service: service(transport), defaultServer: liveHost)
        await model.submitServer()
        #expect(model.step == .apiToken)
        model.apiToken = liveToken
        await model.submitAPIToken()
        #expect(model.error == .accessGate)
        await model.recover(.signIn)
        #expect(model.step == .apiToken)
        model.apiToken = liveToken
        await model.submitAPIToken()
        #expect(model.step == .done)
        #expect(model.result?.account.connectionMode == .accessLogin)
    }
}
