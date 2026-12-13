import OpenTodoModel
import Testing
@testable import OpenTodoFeatures

/// Issue #123: after Access denied the identity of a re-login, "Sign in with another
/// account" runs the Access login again in a fresh session. The fake sign-in the UI tests
/// launch with (`--sign-in-scenario=signInAgainAccessDenied`) follows Access's rules: the
/// remembered identity stays denied, a fresh session can log in.
@MainActor
@Suite("Sign in again after access denied (issue #123)")
struct SignInAgainScenarioTests {
    static let account = SignedInAccount(
        server: try! ServerAddress(parsing: "opentodo.example.com"), connectionMode: .accessLogin)

    @Test("A fresh session has its own answers; without them it answers like any login")
    func freshSessionScript() async throws {
        let server = Self.account.server
        let denying = FakeSignInService(
            .init(
                accessLogin: [.failure(.accessDenied())],
                freshAccessLogin: [.success(.signedIn(FakeSignInService.loginCredential))]))
        await #expect(throws: AppError.accessDenied()) {
            try await denying.signInWithAccess(at: server, freshSession: false)
        }
        await #expect(throws: AppError.accessDenied()) {
            try await denying.signInWithAccess(at: server, freshSession: false)
        }
        let fresh = try await denying.signInWithAccess(at: server, freshSession: true)
        #expect(fresh == .signedIn(FakeSignInService.loginCredential))
        #expect(
            await denying.calls == [
                .accessLogin(server, freshSession: false), .accessLogin(server, freshSession: false),
                .accessLogin(server, freshSession: true),
            ])

        let plain = FakeSignInService(.init(accessLogin: [.failure(.offline), .success(.cancelled)]))
        await #expect(throws: AppError.offline) { try await plain.signInWithAccess(at: server, freshSession: true) }
        #expect(try await plain.signInWithAccess(at: server, freshSession: false) == .cancelled)
    }

    @Test("Only the re-login scenario starts signed in, with Sign in again for the Access session")
    func scenarioStartsSignedIn() {
        for scenario in SignInScenario.allCases {
            #expect(scenario.signInAgainReason == (scenario == .signInAgainAccessDenied ? .accessExpired : nil))
        }
        #expect(
            SignInScenario.from(arguments: ["app", "--sign-in-scenario=signInAgainAccessDenied"])
                == .signInAgainAccessDenied)
    }

    @Test("The fake gate: Sign in again is denied, Sign in with another account signs in")
    func deniedThenAnotherAccount() async {
        let gate = SignInGateModel.fake(scenario: .signInAgainAccessDenied, account: Self.account)
        #expect(gate.account == Self.account)
        #expect(gate.signIn == nil)
        #expect(gate.signInAgainReason == .accessExpired)

        await gate.signInAgain()
        #expect(gate.signInAgainError == .accessDenied(cfRay: SignInScenario.sampleRay))
        #expect(gate.signInAgainReason == .accessExpired)
        // Retry keeps the remembered identity, so Access keeps denying it.
        await gate.recoverSignInAgain(.retry)
        #expect(gate.signInAgainError == .accessDenied(cfRay: SignInScenario.sampleRay))

        await gate.recoverSignInAgain(.signInWithAnotherAccount)
        #expect(gate.signInAgainError == nil)
        #expect(gate.signInAgainReason == nil)
        #expect(gate.account == Self.account)
        #expect(!gate.isSigningInAgain)
        #expect(gate.signIn == nil)
    }

    @Test("Without an account the fake gate shows the scenario's sign-in flow, never Sign in again")
    func signedOut() async {
        let gate = SignInGateModel.fake(scenario: .signInAgainAccessDenied, account: nil)
        #expect(gate.account == nil)
        #expect(gate.signInAgainReason == nil)
        #expect(gate.signIn?.step == .server)
    }

    @Test("The other scenarios' fake gate: signed in without Sign in again")
    func otherScenarios() {
        let gate = SignInGateModel.fake(scenario: .accessDenied, account: Self.account)
        #expect(gate.account == Self.account)
        #expect(gate.signInAgainReason == nil)
        #expect(gate.onSignInAgain == nil)
    }

    @Test("Access denied at the first sign-in: retrying in the same session stays denied")
    func firstSignInDenied() async {
        let service = FakeSignInService(scenario: .accessDenied)
        let model = SignInModel(service: service, defaultServer: "opentodo.example.com")
        await model.submitServer()
        await model.signInWithCloudflare()
        #expect(model.error == .accessDenied(cfRay: SignInScenario.sampleRay))
        await model.signInWithCloudflare()
        #expect(model.error == .accessDenied(cfRay: SignInScenario.sampleRay))
        await model.recover(.signInWithAnotherAccount)
        #expect(model.error == nil)
        #expect(model.step == .apiToken)
    }
}
