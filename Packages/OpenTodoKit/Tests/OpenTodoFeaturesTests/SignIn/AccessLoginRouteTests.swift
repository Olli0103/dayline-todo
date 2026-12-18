import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel
import Testing
@testable import OpenTodoFeatures

/// Where the Access login runs (issue #115): the app's web view or the system browser. The
/// sign-in flow passes the choice on, the account remembers it, and "Sign in again" uses it.
@MainActor
@Suite("Access login route")
struct AccessLoginRouteTests {
    static var address: ServerAddress { SignInModelTests.address }

    static func accessModel(_ script: FakeSignInService.Script) async -> (SignInModel, FakeSignInService) {
        let (model, service) = SignInModelTests.model(script)
        await model.submitServer()
        return (model, service)
    }

    static let accessProbe: [Result<ServerProbe, AppError>] = [
        .success(.init(protection: .cloudflareAccess(methods: [.login]), serverVersion: "1.15.0"))
    ]

    // MARK: Sign-in flow

    @Test("Continue in the browser: the login runs there and the account remembers it")
    func browserSignIn() async throws {
        let (model, service) = await Self.accessModel(.init(probe: Self.accessProbe))
        #expect(model.offersBrowserLogin)
        await model.signInWithCloudflare(route: .systemBrowser)
        #expect(model.accessLoginRoute == .systemBrowser)
        #expect(model.step == .apiToken)
        model.apiToken = SignInModelTests.token
        await model.submitAPIToken()
        let result = try #require(model.result)
        #expect(result.account.accessLoginRoute == .systemBrowser)
        #expect(result.credentials.access == FakeSignInService.loginCredential)
        #expect(
            await service.calls == [
                .probe(Self.address), .browserAccessLogin(Self.address, freshSession: false),
                .validateToken(Self.address, accessMode: .accessLogin),
            ])
    }

    @Test("The web view stays the default, and is remembered too")
    func webViewSignIn() async throws {
        let (model, _) = await Self.accessModel(.init(probe: Self.accessProbe))
        await model.signInWithCloudflare()
        model.apiToken = SignInModelTests.token
        await model.submitAPIToken()
        #expect(try #require(model.result).account.accessLoginRoute == .webView)
    }

    @Test("Mode A records no route")
    func modeANoRoute() async throws {
        let (model, _) = SignInModelTests.model(.tunnelOnly)
        await model.submitServer()
        model.apiToken = SignInModelTests.token
        await model.submitAPIToken()
        #expect(try #require(model.result).account.accessLoginRoute == nil)
    }

    @Test("Without a browser login, asking for it does nothing")
    func browserNotOffered() async {
        let (model, service) = await Self.accessModel(.init(probe: Self.accessProbe, offersBrowserLogin: false))
        #expect(!model.offersBrowserLogin)
        await model.signInWithCloudflare(route: .systemBrowser)
        #expect(model.step == .accessLogin)
        #expect(model.accessLoginRoute == nil)
        #expect(await service.calls == [.probe(Self.address)])
    }

    @Test("Retry, and Sign in with another account, stay in the browser")
    func recoveriesKeepRoute() async {
        let (model, service) = await Self.accessModel(
            .init(
                probe: Self.accessProbe,
                browserAccessLogin: [
                    .failure(.timeout()), .failure(.accessDenied()), .success(.signedIn(FakeSignInService.loginCredential)),
                ]))
        await model.signInWithCloudflare(route: .systemBrowser)
        #expect(model.error == .timeout())
        await model.recover(.retry)
        #expect(model.error == .accessDenied())
        await model.recover(.signInWithAnotherAccount)
        #expect(model.error == nil)
        #expect(model.step == .apiToken)
        #expect(
            await service.calls == [
                .probe(Self.address), .browserAccessLogin(Self.address, freshSession: false),
                .browserAccessLogin(Self.address, freshSession: false),
                .browserAccessLogin(Self.address, freshSession: true),
            ])
    }

    @Test("Back to the server forgets the route")
    func backForgetsRoute() async {
        let (model, _) = await Self.accessModel(
            .init(probe: Self.accessProbe, browserAccessLogin: [.success(.cancelled)]))
        await model.signInWithCloudflare(route: .systemBrowser)
        #expect(model.accessLoginRoute == .systemBrowser)
        model.goBack()
        #expect(model.step == .server)
        #expect(model.accessLoginRoute == nil)
    }

    @Test("Continue in Browser on the web view's notice: the login goes on in the browser, which the account remembers")
    func webViewHandsOverToBrowser() async throws {
        let (model, service) = await Self.accessModel(
            .init(
                probe: Self.accessProbe, accessLogin: [.success(.continueInBrowser)],
                browserAccessLogin: [.success(.signedIn(FakeSignInService.loginCredential))]))
        await model.signInWithCloudflare()
        #expect(model.error == nil)
        #expect(model.step == .apiToken)
        #expect(model.accessLoginRoute == .systemBrowser)
        model.apiToken = SignInModelTests.token
        await model.submitAPIToken()
        #expect(try #require(model.result).account.accessLoginRoute == .systemBrowser)
        #expect(
            await service.calls == [
                .probe(Self.address), .accessLogin(Self.address, freshSession: false),
                .browserAccessLogin(Self.address, freshSession: false),
                .validateToken(Self.address, accessMode: .accessLogin),
            ])
    }

    @Test("Without a browser login, the web view's hand-over ends the login like Cancel")
    func handOverWithoutBrowser() async {
        let (model, service) = await Self.accessModel(
            .init(probe: Self.accessProbe, accessLogin: [.success(.continueInBrowser)], offersBrowserLogin: false))
        await model.signInWithCloudflare()
        #expect(model.step == .accessLogin)
        #expect(model.error == nil)
        #expect(await service.calls == [.probe(Self.address), .accessLogin(Self.address, freshSession: false)])
    }

    // MARK: Live service

    @Test("The live service passes the web view's hand-over on, and only where it offers the browser")
    nonisolated func liveServiceHandOver() async throws {
        let transport = ScriptedTransport()
        let webView = ScriptedPresenter(.continueInBrowser)
        let browser = ScriptedPresenter(.token(Secret(liveAccessToken)))
        let service = LiveSignInService(
            transport: transport, presenter: webView, browserPresenter: browser, environment: testEnvironment)
        #expect(try await service.signInWithAccess(at: liveServer, freshSession: true) == .continueInBrowser)
        #expect(browser.calls.isEmpty, "the sign-in flow starts the browser, remembering it")

        let alone = LiveSignInService(transport: transport, presenter: webView, environment: testEnvironment)
        #expect(try await alone.signInWithAccess(at: liveServer, freshSession: false) == .cancelled)
        #expect(transport.requests.isEmpty, "nothing was checked with the server")
    }

    @Test("The live service runs the browser presenter for the browser route, the web view otherwise")
    nonisolated func liveService() async throws {
        let transport = ScriptedTransport()
        transport.on("/api/v1/health", Answer.health())
        let webView = ScriptedPresenter(.token(Secret(liveAccessToken)))
        let browser = ScriptedPresenter(.token(Secret(liveAccessToken)))
        let service = LiveSignInService(
            transport: transport, presenter: webView, browserPresenter: browser, environment: testEnvironment)
        #expect(service.offersBrowserAccessLogin)
        _ = try await service.signInWithAccess(at: liveServer, freshSession: true, route: .systemBrowser)
        #expect(browser.calls == [.logIn(liveServer, freshSession: true)])
        #expect(webView.calls.isEmpty)
        _ = try await service.signInWithAccess(at: liveServer, freshSession: false)
        #expect(webView.calls == [.logIn(liveServer, freshSession: false)])
        // The token from the browser is checked against the server like the web view's.
        let check = try #require(transport.requests(to: "/api/v1/health").first)
        #expect(check.headers["cf-access-token"] == liveAccessToken)
    }

    @Test("Without a browser presenter the live service offers only the web view")
    nonisolated func liveServiceWithoutBrowser() async throws {
        let transport = ScriptedTransport()
        transport.on("/api/v1/health", Answer.health())
        let webView = ScriptedPresenter(.token(Secret(liveAccessToken)))
        let service = LiveSignInService(transport: transport, presenter: webView, environment: testEnvironment)
        #expect(!service.offersBrowserAccessLogin)
        _ = try await service.signInWithAccess(at: liveServer, freshSession: false, route: .systemBrowser)
        #expect(webView.calls == [.logIn(liveServer, freshSession: false)])
    }

    // MARK: Sign in again

    @Test("Sign in again runs where the account last signed in", arguments: [AccessLoginRoute.systemBrowser, .webView])
    nonisolated func reauthenticateRoute(_ route: AccessLoginRoute) async throws {
        let browser = ScriptedPresenter(.token(Secret(accessJWT(exp: 1_765_200_000))))
        let fixture = AccountFixture(presenter: ScriptedPresenter(.token(Secret(accessJWT(exp: 1_765_200_000)))))
        fixture.transport.on("/api/v1/me", Answer.me())
        let manager = AccountManager(
            registry: fixture.registry, credentials: fixture.credentials, presenter: fixture.presenter,
            browserPresenter: browser, transport: fixture.transport, environment: testEnvironment,
            dataDirectory: fixture.directory)
        var result = signInResult()
        result.account.accessLoginRoute = route
        let id = manager.store(result).account.id
        manager.markNeedsSignIn(id, because: .accessExpired)
        #expect(try await manager.reauthenticateAccess(id, freshSession: true))
        let used = route == .systemBrowser ? browser : fixture.presenter
        let unused = route == .systemBrowser ? fixture.presenter : browser
        #expect(used.calls == [.logIn(liveServer, freshSession: true)])
        #expect(unused.calls.isEmpty)
        #expect(manager.currentAccount?.account.accessLoginRoute == route)
    }

    @Test("Sign in again: Continue in Browser on the web view's notice goes on in the browser, from then on")
    nonisolated func reauthenticateHandsOverToBrowser() async throws {
        let browser = ScriptedPresenter(.token(Secret(accessJWT(exp: 1_765_200_000))))
        let fixture = AccountFixture(presenter: ScriptedPresenter(.continueInBrowser))
        fixture.transport.on("/api/v1/me", Answer.me())
        let manager = AccountManager(
            registry: fixture.registry, credentials: fixture.credentials, presenter: fixture.presenter,
            browserPresenter: browser, transport: fixture.transport, environment: testEnvironment,
            dataDirectory: fixture.directory)
        var result = signInResult()
        result.account.accessLoginRoute = .webView
        let id = manager.store(result).account.id
        manager.markNeedsSignIn(id, because: .accessExpired)

        #expect(try await manager.reauthenticateAccess(id, freshSession: true))
        #expect(fixture.presenter.calls == [.logIn(liveServer, freshSession: true)])
        #expect(browser.calls == [.logIn(liveServer, freshSession: true)])
        #expect(manager.currentAccount?.status == .active)
        #expect(manager.currentAccount?.account.accessLoginRoute == .systemBrowser)
        #expect(try fixture.registry.load()[id]?.account.accessLoginRoute == .systemBrowser)
    }

    @Test("Sign in again without a browser login: the web view's hand-over ends it like Cancel")
    nonisolated func reauthenticateHandOverWithoutBrowser() async throws {
        let fixture = AccountFixture(presenter: ScriptedPresenter(.continueInBrowser))
        let manager = fixture.manager()
        let id = manager.store(signInResult()).account.id
        manager.markNeedsSignIn(id, because: .accessExpired)
        #expect(try await manager.reauthenticateAccess(id) == false)
        #expect(manager.currentAccount?.status == .accessExpired)
    }

    @Test("A new sign-in without a route keeps the stored one; a new route replaces it")
    nonisolated func storeKeepsRoute() throws {
        let fixture = AccountFixture()
        let manager = fixture.manager()
        var first = signInResult()
        first.account.accessLoginRoute = .systemBrowser
        manager.store(first)
        manager.store(signInResult())
        #expect(manager.currentAccount?.account.accessLoginRoute == .systemBrowser)
        var second = signInResult()
        second.account.accessLoginRoute = .webView
        manager.store(second)
        #expect(manager.currentAccount?.account.accessLoginRoute == .webView)
        let id = try #require(manager.currentAccount?.id)
        #expect(try fixture.registry.load()[id]?.account.accessLoginRoute == .webView)
    }

    @Test("Accounts stored before the route existed decode without one")
    nonisolated func decodesOldAccounts() throws {
        let old = Data(
            #"{"server":{"url":"https://\#(liveHost)"},"connectionMode":"accessLogin","accountName":"Alex Example"}"#.utf8)
        let account = try JSONDecoder().decode(SignedInAccount.self, from: old)
        #expect(account.accessLoginRoute == nil)
        var browser = account
        browser.accessLoginRoute = .systemBrowser
        let again = try JSONDecoder().decode(SignedInAccount.self, from: JSONEncoder().encode(browser))
        #expect(again.accessLoginRoute == .systemBrowser)
    }
}
