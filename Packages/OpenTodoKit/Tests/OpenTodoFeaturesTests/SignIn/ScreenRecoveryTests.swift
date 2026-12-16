import Foundation
import OpenTodoDesignSystem
import OpenTodoModel
import Testing
@testable import OpenTodoFeatures

/// The actions of a list without a local copy (`UnavailableView`, `MacUnavailableView`)
/// and how the sign-in gate carries them out (issue #126).
@MainActor
@Suite("Sign in from a screen (gate)")
struct ScreenRecoveryTests {
    static let account = SignedInAccount(server: liveServer, connectionMode: .accessLogin)

    nonisolated static let allErrors: [AppError] = [
        .offline, .certificate, .tunnelUnavailable(), .timeout(), .accessGate, .accessExpired, .accessDenied(), .challenge(),
        .unauthorized, .expired, .insufficientScope, .rateLimited(), .server(statusCode: 503), .contract(),
        .contract(serverVersion: "1.0.0", minimumVersion: "1.6.0"),
    ]

    static func gate(account: SignedInAccount? = account) -> SignInGateModel {
        SignInGateModel(account: account) {
            SignInModel(service: FakeSignInService(scenario: .tunnelOnly))
        } makeSignInAgain: { account in
            SignInModel(service: FakeSignInService(scenario: .tunnelOnly), defaultServer: account.server.displayName)
        }
    }

    @Test(
        "Each error offers the action that helps: Retry, or Sign in where the error needs it",
        arguments: [
            (AppError.offline, [SignInModel.Recovery.retry]),
            (.certificate, [.retry]),
            (.tunnelUnavailable(), [.retry]),
            (.timeout(), [.retry]),
            (.challenge(), [.retry]),
            (.rateLimited(), [.retry]),
            (.server(statusCode: 503), [.retry]),
            // "Use service token" belongs to the first sign-in, not to a list.
            (.accessGate, [.signIn]),
            (.accessExpired, [.signIn]),
            (.expired, [.signIn]),
            (.accessDenied(), [.signInWithAnotherAccount]),
            (.unauthorized, [.pasteTokenAgain]),
            (.insufficientScope, [.pasteTokenAgain]),
            (.contract(), []),
        ]
    )
    func actionPerError(error: AppError, expected: [SignInModel.Recovery]) {
        #expect(SignInGateModel.screenRecoveries(for: error, signedIn: true) == expected)
        #expect(Self.gate().screenRecoveries(for: error) == expected)
    }

    @Test("Without an account only Retry is offered", arguments: allErrors)
    func signedOut(error: AppError) {
        let expected: [SignInModel.Recovery] = SignInModel.recoveries(for: error).contains(.retry) ? [.retry] : []
        #expect(SignInGateModel.screenRecoveries(for: error, signedIn: false) == expected)
        #expect(Self.gate(account: nil).screenRecoveries(for: error) == expected)
    }

    @Test("Every action is one of the design system's actions for the error, in its order", arguments: allErrors)
    func matchesDesignSystem(error: AppError) {
        let designActions = ErrorPresentation(error, locale: Locale(identifier: "en_US")).actions
        let offered = SignInGateModel.screenRecoveries(for: error, signedIn: true).map(\.designAction)
        #expect(offered == designActions.filter { offered.contains($0) })
        // An error with a sign-in action never ends up with Retry only, or nothing.
        let needsSignIn = designActions.contains { $0 != .retry && $0 != .useServiceToken }
        #expect(needsSignIn == offered.contains { $0 != .retry })
    }

    @Test("Sign in for an ended Access session runs the Access login; success clears it")
    func signInAccess() async {
        let gate = Self.gate()
        var sessions: [Bool] = []
        gate.onSignInAgain = { (freshSession: Bool) async throws(AppError) -> Bool in
            sessions.append(freshSession)
            return true
        }
        await gate.recover(.signIn, from: .accessExpired)
        #expect(sessions == [false])
        #expect(gate.signInAgainReason == nil)
        #expect(gate.signIn == nil)
        #expect(gate.account == Self.account)
    }

    @Test("A closed Access login keeps the gate's Sign in again")
    func signInAccessCancelled() async {
        let gate = Self.gate()
        gate.onSignInAgain = { (_: Bool) async throws(AppError) -> Bool in false }
        await gate.recover(.signIn, from: .accessGate)
        #expect(gate.signInAgainReason == .accessExpired)
    }

    @Test(
        "Sign in or Paste token again for a rejected token opens the token flow for the same server",
        arguments: [
            (SignInModel.Recovery.signIn, AppError.expired), (.pasteTokenAgain, .unauthorized),
            (.pasteTokenAgain, .insufficientScope),
        ]
    )
    func tokenFlow(recovery: SignInModel.Recovery, error: AppError) async {
        let gate = Self.gate()
        await gate.recover(recovery, from: error)
        #expect(gate.signInAgainReason == .tokenRejected)
        #expect(gate.isRenewingSignIn)
        #expect(gate.signIn?.serverText == liveHost)
        #expect(gate.account == Self.account)
    }

    @Test("Sign in with another account runs the Access login in a fresh session")
    func anotherAccount() async {
        let gate = Self.gate()
        var sessions: [Bool] = []
        gate.onSignInAgain = { (freshSession: Bool) async throws(AppError) -> Bool in
            sessions.append(freshSession)
            return true
        }
        await gate.recover(.signInWithAnotherAccount, from: .accessDenied())
        #expect(sessions == [true])
        #expect(gate.signInAgainReason == nil)
    }

    @Test("Retry and Use service token are not the gate's; without an account nothing happens")
    func nothingToDo() async {
        let gate = Self.gate()
        gate.onSignInAgain = { (_: Bool) async throws(AppError) -> Bool in
            Issue.record("no login expected")
            return true
        }
        await gate.recover(.retry, from: .offline)
        await gate.recover(.useServiceToken, from: .accessGate)
        #expect(gate.signInAgainReason == nil)
        #expect(gate.signIn == nil)

        let signedOut = Self.gate(account: nil)
        let flow = signedOut.signIn
        await signedOut.recover(.signIn, from: .accessExpired)
        #expect(signedOut.signIn === flow)
        #expect(signedOut.signInAgainReason == nil)
    }
}

extension SignInModel.Recovery {
    /// The design system's action for this recovery (the app's `ErrorAction(_:)`).
    fileprivate var designAction: ErrorAction {
        switch self {
        case .retry: .retry
        case .signIn: .signIn
        case .useServiceToken: .useServiceToken
        case .signInWithAnotherAccount: .signInWithAnotherAccount
        case .pasteTokenAgain: .pasteTokenAgain
        }
    }
}
