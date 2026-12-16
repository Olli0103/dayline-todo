import Foundation
import OpenTodoDesignSystem
import OpenTodoModel
import Testing
@testable import OpenTodoFeatures

@MainActor
@Suite("SignInModel")
struct SignInModelTests {
    static let host = "opentodo.example.com"
    static let token = "ot_not-a-real-token"

    static func model(
        _ script: FakeSignInService.Script = .init(),
        server: String = host
    ) -> (SignInModel, FakeSignInService) {
        let service = FakeSignInService(script)
        let model = SignInModel(service: service, defaultServer: server)
        return (model, service)
    }

    static func model(_ scenario: SignInScenario) -> (SignInModel, FakeSignInService) {
        model(scenario.script)
    }

    static var address: ServerAddress { try! ServerAddress(parsing: host) }

    // MARK: Server step

    @Test("Starts on the server step with the default address")
    func initialState() {
        let (model, _) = Self.model(server: "  opentodo.example.com \n")
        #expect(model.step == .server)
        #expect(model.serverText == "opentodo.example.com")
        #expect(model.fieldToFocus == .server)
        #expect(!model.canGoBack)
        #expect(model.error == nil)
        #expect(model.result == nil)
    }

    @Test("An empty default leaves the field empty")
    func emptyDefault() {
        let (model, _) = Self.model(server: "")
        #expect(model.serverText.isEmpty)
    }

    @Test(
        "Bad addresses are rejected without asking the server",
        arguments: [
            ("", ServerAddress.Problem.empty),
            ("http://opentodo.example.com", .notHTTPS),
            ("ftp://opentodo.example.com", .invalid),
        ]
    )
    func badAddress(text: String, problem: ServerAddress.Problem) async {
        let (model, service) = Self.model(server: text)
        await model.submitServer()
        #expect(model.inputProblem == .server(problem))
        #expect(model.step == .server)
        #expect(model.fieldToFocus == .server)
        #expect(await service.calls.isEmpty)
    }

    @Test("The probed address is normalised and shown without the scheme")
    func normalisesAddress() async {
        let (model, service) = Self.model(server: "HTTPS://OpenTodo.Example.com/api/v1/")
        await model.submitServer()
        #expect(model.server == Self.address)
        #expect(model.serverText == "opentodo.example.com")
        #expect(await service.calls == [.probe(Self.address)])
    }

    // MARK: Happy paths

    @Test("Mode A: server, token, done")
    func modeA() async throws {
        let (model, service) = Self.model(.tunnelOnly)
        await model.submitServer()
        #expect(model.step == .apiToken)
        #expect(model.connectionMode == .tunnelOnly)
        #expect(model.fieldToFocus == .apiToken)
        #expect(model.accessMethods.isEmpty)

        await model.submitAPIToken()
        #expect(model.inputProblem == .emptyToken)
        #expect(model.step == .apiToken)

        model.apiToken = "  \(Self.token)\n"
        await model.submitAPIToken()
        #expect(model.step == .done)
        #expect(model.apiToken.isEmpty)
        let result = try #require(model.result)
        #expect(result.account.server == Self.address)
        #expect(result.account.connectionMode == .tunnelOnly)
        #expect(result.account.accountName == "Alex Example")
        #expect(result.account.serverVersion == "1.15.0")
        #expect(result.credentials.apiToken.revealedValue == Self.token)
        #expect(result.credentials.access == nil)
        #expect(await service.calls == [.probe(Self.address), .validateToken(Self.address, accessMode: nil)])
        #expect(!model.canGoBack)

        var finished: SignInResult?
        model.onFinish = { finished = $0 }
        model.finish()
        #expect(finished == result)
    }

    @Test("Mode B: server, Access login, token, done")
    func modeB() async throws {
        let (model, service) = Self.model(.accessLogin)
        await model.submitServer()
        #expect(model.step == .accessLogin)
        #expect(model.connectionMode == .accessLogin)
        #expect(model.accessMethods == [.login])
        #expect(!model.offersServiceTokenAlternative)

        await model.signInWithCloudflare()
        #expect(model.step == .apiToken)

        model.apiToken = Self.token
        await model.submitAPIToken()
        let result = try #require(model.result)
        #expect(result.account.connectionMode == .accessLogin)
        #expect(result.credentials.access == FakeSignInService.loginCredential)
        #expect(
            await service.calls == [
                .probe(Self.address), .accessLogin(Self.address, freshSession: false),
                .validateToken(Self.address, accessMode: .accessLogin),
            ])
    }

    @Test("Mode B: closing the login is not an error")
    func modeBCancelled() async {
        let (model, _) = Self.model(.init(probe: [.success(.init(protection: .cloudflareAccess(methods: [.login])))],
                                          accessLogin: [.success(.cancelled)]))
        await model.submitServer()
        await model.signInWithCloudflare()
        #expect(model.step == .accessLogin)
        #expect(model.error == nil)
        #expect(!model.isWorking)
    }

    @Test("Mode C: server, service token, token, done")
    func modeC() async throws {
        let (model, service) = Self.model(.serviceToken)
        await model.submitServer()
        #expect(model.step == .serviceToken)
        #expect(model.connectionMode == .accessServiceToken)
        #expect(model.fieldToFocus == .serviceTokenClientID)

        model.serviceTokenClientID = "client-id.access"
        await model.submitServiceToken()
        #expect(model.inputProblem == .incompleteServiceToken)
        #expect(model.fieldToFocus == .serviceTokenClientSecret)

        model.serviceTokenClientSecret = "not-a-real-secret"
        await model.submitServiceToken()
        #expect(model.step == .apiToken)
        #expect(model.serviceTokenClientID.isEmpty)
        #expect(model.serviceTokenClientSecret.isEmpty)

        model.apiToken = Self.token
        await model.submitAPIToken()
        let result = try #require(model.result)
        #expect(result.account.connectionMode == .accessServiceToken)
        guard case let .serviceToken(token) = result.credentials.access else {
            Issue.record("Expected a service token")
            return
        }
        #expect(token.clientID.revealedValue == "client-id.access")
        #expect(token.clientSecret.revealedValue == "not-a-real-secret")
        #expect(
            await service.calls == [
                .probe(Self.address), .verifyServiceToken(Self.address),
                .validateToken(Self.address, accessMode: .accessServiceToken),
            ])
    }

    @Test("Access allows both: the user chooses, and can switch")
    func accessChoice() async {
        let (model, _) = Self.model(.accessChoice)
        await model.submitServer()
        #expect(model.step == .accessChoice)
        #expect(model.connectionMode == nil)
        #expect(model.offersLoginAlternative)
        #expect(model.offersServiceTokenAlternative)

        model.choose(.serviceToken)
        #expect(model.step == .serviceToken)
        #expect(model.connectionMode == .accessServiceToken)

        model.goBack()
        #expect(model.step == .accessChoice)
        #expect(model.connectionMode == nil)

        model.choose(.login)
        #expect(model.step == .accessLogin)
        model.choose(.serviceToken)
        #expect(model.step == .serviceToken)
        #expect(model.history == [.server, .accessChoice, .accessLogin])
    }

    // MARK: Navigation

    @Test("Back returns to the server step and forgets the probe")
    func backToServer() async {
        let (model, _) = Self.model(.accessLogin)
        await model.submitServer()
        await model.signInWithCloudflare()
        #expect(model.step == .apiToken)

        model.goBack()
        #expect(model.step == .accessLogin)
        #expect(model.connectionMode == .accessLogin)
        model.goBack()
        #expect(model.step == .server)
        #expect(model.probe == nil)
        #expect(model.connectionMode == nil)
        #expect(model.fieldToFocus == .server)
        #expect(!model.canGoBack)
        model.goBack()
        #expect(model.step == .server)
    }

    @Test("Going back after the Access login asks for it again")
    func backDropsAccessCredential() async throws {
        let (model, service) = Self.model(.accessLogin)
        await model.submitServer()
        await model.signInWithCloudflare()
        model.goBack()
        await model.signInWithCloudflare()
        model.apiToken = Self.token
        await model.submitAPIToken()
        #expect(model.step == .done)
        #expect(await service.calls.filter { if case .accessLogin = $0 { true } else { false } }.count == 2)
    }

    @Test("Submitting while busy is ignored")
    func busy() async {
        var script = SignInScenario.tunnelOnly.script
        script.delay = .milliseconds(200)
        let (model, service) = Self.model(script)
        let first = Task { await model.submitServer() }
        while model.activity == nil { await Task.yield() }
        #expect(model.activity == .probing)
        #expect(model.isWorking)
        #expect(!model.canGoBack)
        await model.submitServer()
        await first.value
        #expect(await service.calls.count == 1)
        #expect(model.activity == nil)
        #expect(model.step == .apiToken)
    }

    @Test("Actions for the wrong step are ignored")
    func wrongStep() async {
        let (model, service) = Self.model(.tunnelOnly)
        await model.signInWithCloudflare()
        await model.submitServiceToken()
        await model.submitAPIToken()
        model.choose(.login)
        model.finish()
        #expect(model.step == .server)
        #expect(await service.calls.isEmpty)
    }

    // MARK: Errors

    struct ErrorCase: Sendable, CustomTestStringConvertible {
        var scenario: SignInScenario
        var error: AppError
        var step: SignInModel.Step
        var recoveries: [SignInModel.Recovery]
        var testDescription: String { scenario.rawValue }
    }

    nonisolated static let ray = SignInScenario.sampleRay

    /// Every ``AppError`` case, at the step where it happens during sign-in.
    nonisolated static let errorCases: [ErrorCase] = [
        ErrorCase(scenario: .offline, error: .offline, step: .server, recoveries: [.retry]),
        ErrorCase(scenario: .tunnelUnavailable, error: .tunnelUnavailable(cfRay: ray), step: .server, recoveries: [.retry]),
        ErrorCase(scenario: .timeout, error: .timeout(cfRay: ray), step: .server, recoveries: [.retry]),
        ErrorCase(scenario: .challenge, error: .challenge(cfRay: ray), step: .server, recoveries: [.retry]),
        ErrorCase(scenario: .rateLimited, error: .rateLimited(retryAfter: 30), step: .server, recoveries: [.retry]),
        ErrorCase(
            scenario: .unsupportedVersion, error: .contract(serverVersion: "1.5.0", minimumVersion: "1.6.0"),
            step: .server, recoveries: []),
        ErrorCase(scenario: .unreadableResponse, error: .contract(), step: .server, recoveries: []),
        ErrorCase(
            scenario: .accessDenied, error: .accessDenied(cfRay: ray), step: .accessLogin,
            recoveries: [.signInWithAnotherAccount]),
        ErrorCase(scenario: .accessGate, error: .accessGate, step: .apiToken, recoveries: [.signIn, .useServiceToken]),
        ErrorCase(scenario: .accessExpired, error: .accessExpired, step: .apiToken, recoveries: [.signIn]),
        ErrorCase(scenario: .invalidToken, error: .unauthorized, step: .apiToken, recoveries: [.pasteTokenAgain]),
        ErrorCase(scenario: .expiredToken, error: .expired, step: .apiToken, recoveries: [.signIn]),
        ErrorCase(scenario: .serverError, error: .server(statusCode: 500), step: .apiToken, recoveries: [.retry]),
    ]

    /// Runs the flow of `scenario` until its first failure.
    static func runUntilError(_ scenario: SignInScenario) async -> (SignInModel, FakeSignInService) {
        let (model, service) = model(scenario)
        await model.submitServer()
        if model.step == .accessLogin { await model.signInWithCloudflare() }
        if model.step == .apiToken {
            model.apiToken = token
            await model.submitAPIToken()
        }
        return (model, service)
    }

    @Test("Every error is shown on its step with its recoveries", arguments: errorCases)
    func errorOutcome(_ errorCase: ErrorCase) async {
        let (model, _) = await Self.runUntilError(errorCase.scenario)
        #expect(model.error == errorCase.error)
        #expect(model.step == errorCase.step)
        #expect(model.recoveries == errorCase.recoveries)
        #expect(!model.isWorking)
        #expect(model.result == nil)
        #expect(model.fieldToFocus == nil)
    }

    @Test("Every AppError case is covered by a scenario")
    func everyCaseCovered() {
        let covered = Set(Self.errorCases.map { String(describing: $0.error).prefix { $0 != "(" } })
        let all = [
            AppError.offline, .tunnelUnavailable(), .timeout(), .accessGate, .accessExpired, .accessDenied(), .challenge(),
            .unauthorized, .expired, .rateLimited(), .server(statusCode: 500), .contract(),
        ]
        for error in all {
            #expect(covered.contains(String(describing: error).prefix { $0 != "(" }), "\(error)")
        }
    }

    @Test(
        "Recoveries match the design system's error actions",
        arguments: [
            AppError.offline, .certificate, .tunnelUnavailable(), .timeout(), .accessGate, .accessExpired, .accessDenied(), .challenge(),
            .unauthorized, .expired, .rateLimited(), .server(statusCode: 503), .contract(),
            .contract(serverVersion: "1.0.0", minimumVersion: "1.6.0"),
        ]
    )
    func recoveriesMatchDesignSystem(error: AppError) {
        let actions = ErrorPresentation(error, locale: Locale(identifier: "en_US")).actions
        let expected: [SignInModel.Recovery] = actions.map {
            switch $0 {
            case .retry: .retry
            case .signIn: .signIn
            case .useServiceToken: .useServiceToken
            case .signInWithAnotherAccount: .signInWithAnotherAccount
            case .pasteTokenAgain: .pasteTokenAgain
            }
        }
        #expect(SignInModel.recoveries(for: error) == expected)
    }

    @Test(
        "Retry after a probe failure continues the flow",
        arguments: [SignInScenario.offline, .tunnelUnavailable, .timeout, .challenge, .rateLimited]
    )
    func retryProbe(_ scenario: SignInScenario) async {
        let (model, service) = await Self.runUntilError(scenario)
        await model.recover(.retry)
        #expect(model.error == nil)
        #expect(model.step == .apiToken)
        #expect(await service.calls == [.probe(Self.address), .probe(Self.address)])
    }

    @Test(
        "An authentication error during the probe cannot open an unconfigured token form",
        arguments: [AppError.unauthorized, .expired, .insufficientScope]
    )
    func tokenRecoveryDuringProbe(_ error: AppError) async throws {
        let probe = ServerProbe(protection: .tunnelOnly)
        let (model, service) = Self.model(.init(probe: [.failure(error), .success(probe)]))
        await model.submitServer()
        #expect(model.step == .server)
        #expect(model.connectionMode == nil)
        let recovery = try #require(model.recoveries.first)
        await model.recover(recovery)
        #expect(model.step == .apiToken)
        #expect(model.connectionMode == .tunnelOnly)
        #expect(await service.calls == [.probe(Self.address), .probe(Self.address)])

        model.apiToken = Self.token
        await model.submitAPIToken()
        #expect(model.step == .done)
        #expect(model.apiToken.isEmpty)
    }

    @Test("Retry after a server error during the token check finishes")
    func retryToken() async {
        let (model, _) = await Self.runUntilError(.serverError)
        #expect(model.apiToken == Self.token)
        await model.recover(.retry)
        #expect(model.step == .done)
    }

    @Test("An unsupported version stays until the address changes")
    func unsupportedVersion() async {
        let (model, service) = await Self.runUntilError(.unsupportedVersion)
        await model.recover(.retry)
        #expect(model.error == .contract(serverVersion: "1.5.0", minimumVersion: "1.6.0"))
        model.serverText = "opentodo-new.example.com"
        await model.submitServer()
        #expect(model.error == .contract(serverVersion: "1.5.0", minimumVersion: "1.6.0"))
        #expect(await service.calls.count == 2)
        model.dismissError()
        #expect(model.error == nil)
    }

    @Test("Access denied: sign in with another account starts a fresh login")
    func accessDenied() async {
        let (model, service) = await Self.runUntilError(.accessDenied)
        await model.recover(.signInWithAnotherAccount)
        #expect(model.error == nil)
        #expect(model.step == .apiToken)
        #expect(
            await service.calls == [
                .probe(Self.address), .accessLogin(Self.address, freshSession: false),
                .accessLogin(Self.address, freshSession: true),
            ])
    }

    @Test("Access login required at the token check: Sign in goes back to the login", arguments: [
        SignInScenario.accessGate, .accessExpired,
    ])
    func accessSignInAgain(_ scenario: SignInScenario) async {
        let (model, service) = await Self.runUntilError(scenario)
        await model.recover(.signIn)
        #expect(model.step == .apiToken)
        #expect(model.history == [.server, .accessLogin])
        #expect(model.error == nil)
        model.apiToken = Self.token
        await model.submitAPIToken()
        #expect(model.step == .done)
        #expect(await service.calls.filter { if case .accessLogin = $0 { true } else { false } }.count == 2)
    }

    @Test("Access login required: the user can switch to a service token")
    func accessGateUseServiceToken() async {
        let (model, _) = await Self.runUntilError(.accessGate)
        await model.recover(.useServiceToken)
        #expect(model.step == .serviceToken)
        #expect(model.connectionMode == .accessServiceToken)
        #expect(model.fieldToFocus == .serviceTokenClientID)
        #expect(model.error == nil)
    }

    @Test("Access asked for at the token check after a tunnel-only probe: Back goes through the login, not past it")
    func accessLoginAfterTunnelProbe() async {
        let (model, service) = Self.model(
            .init(tokenValidation: [.failure(.accessGate), .success(FakeSignInService.fullToken)]))
        await model.submitServer()
        model.apiToken = Self.token
        await model.submitAPIToken()
        #expect(model.error == .accessGate)

        await model.recover(.signIn)
        #expect(model.step == .apiToken)
        #expect(model.connectionMode == .accessLogin)
        #expect(model.history == [.server, .accessLogin], "The token step is not an earlier step of the login")
        model.goBack()
        #expect(model.step == .accessLogin)
        model.goBack()
        #expect(model.step == .server)
        #expect(!model.canGoBack)
        #expect(await service.calls.filter { if case .accessLogin = $0 { true } else { false } }.count == 1)
    }

    @Test("Access asked for at the token check after a tunnel-only probe: the token goes with the login")
    func accessLoginAfterTunnelProbeFinishes() async throws {
        let (model, service) = Self.model(
            .init(tokenValidation: [.failure(.accessGate), .success(FakeSignInService.fullToken)]))
        await model.submitServer()
        model.apiToken = Self.token
        await model.submitAPIToken()
        await model.recover(.signIn)
        await model.submitAPIToken()
        #expect(model.step == .done)
        let result = try #require(model.result)
        #expect(result.account.connectionMode == .accessLogin)
        #expect(await service.calls.last == .validateToken(Self.address, accessMode: .accessLogin))
    }

    @Test("Switching from the Access login to a service token at the token check: Back skips the dropped steps")
    func serviceTokenFromTokenStepGoesBackToServer() async {
        let (model, _) = await Self.runUntilError(.accessGate)
        #expect(model.history == [.server, .accessLogin])
        await model.recover(.useServiceToken)
        #expect(model.step == .serviceToken)
        #expect(model.history == [.server], "Neither the left login nor the token step comes back")
        model.goBack()
        #expect(model.step == .server)
        #expect(model.fieldToFocus == .server)
    }

    @Test("Token rejected or expired: paste again clears the field and focuses it", arguments: [
        (SignInScenario.invalidToken, SignInModel.Recovery.pasteTokenAgain), (.expiredToken, .signIn),
    ])
    func pasteAgain(scenario: SignInScenario, recovery: SignInModel.Recovery) async {
        let (model, _) = await Self.runUntilError(scenario)
        await model.recover(recovery)
        #expect(model.step == .apiToken)
        #expect(model.apiToken.isEmpty)
        #expect(model.fieldToFocus == .apiToken)
        #expect(model.error == nil)
        model.apiToken = Self.token
        await model.submitAPIToken()
        #expect(model.step == .done)
    }

    @Test("A read-only token is refused: sync needs a Full token")
    func readOnlyToken() async {
        let (model, _) = await Self.runUntilError(.readOnlyToken)
        #expect(model.inputProblem == .tokenCannotSync(.read))
        #expect(model.error == nil)
        #expect(model.step == .apiToken)
        #expect(model.apiToken.isEmpty)
        #expect(model.fieldToFocus == .apiToken)
        model.apiToken = Self.token
        await model.submitAPIToken()
        #expect(model.step == .done)
    }

    @Test("A service token that Access refuses shows the error on the service token step")
    func serviceTokenRefused() async {
        let (model, _) = Self.model(
            .init(
                probe: [.success(.init(protection: .cloudflareAccess(methods: [.serviceToken])))],
                serviceToken: [.failure(.accessGate), .success(())]))
        await model.submitServer()
        model.serviceTokenClientID = "id"
        model.serviceTokenClientSecret = "secret"
        await model.submitServiceToken()
        #expect(model.step == .serviceToken)
        #expect(model.error == .accessGate)
        #expect(model.serviceTokenClientSecret == "secret")
        await model.recover(.retry)
        #expect(model.error == .accessGate, "Retry is not offered for accessGate")
        await model.recover(.useServiceToken)
        #expect(model.step == .serviceToken)
        #expect(model.error == nil)
        #expect(model.fieldToFocus == .serviceTokenClientID)
        await model.submitServiceToken()
        #expect(model.step == .apiToken)
    }

    @Test("A new attempt hides the previous error")
    func newAttemptClearsError() async {
        var script = SignInScenario.offline.script
        script.delay = .milliseconds(100)
        let (model, _) = Self.model(script)
        await model.submitServer()
        #expect(model.error == .offline)
        let retry = Task { await model.recover(.retry) }
        while model.activity == nil { await Task.yield() }
        #expect(model.error == nil)
        await retry.value
    }
}
