import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoFeatures

@MainActor
@Suite("SignInGateModel")
struct SignInGateModelTests {
    static let account = SignedInAccount(
        server: try! ServerAddress(parsing: "opentodo.example.com"), connectionMode: .accessLogin)

    static func gate(account: SignedInAccount? = nil) -> SignInGateModel {
        SignInGateModel(account: account) {
            SignInModel(service: FakeSignInService(scenario: .tunnelOnly), defaultServer: "opentodo.example.com")
        }
    }

    @Test("Without an account the sign-in flow is shown")
    func noAccount() {
        let gate = Self.gate()
        #expect(gate.account == nil)
        #expect(gate.signIn?.step == .server)
    }

    @Test("With an account the content is shown")
    func withAccount() {
        let gate = Self.gate(account: Self.account)
        #expect(gate.account == Self.account)
        #expect(gate.signIn == nil)
    }

    @Test("A finished sign-in shows the content")
    func finishSignIn() async throws {
        let gate = Self.gate()
        var signedIn: SignInResult?
        gate.onSignedIn = { signedIn = $0 }
        let flow = try #require(gate.signIn)
        await flow.submitServer()
        flow.apiToken = "ot_not-a-real-token"
        await flow.submitAPIToken()
        #expect(gate.account == nil)
        flow.finish()
        #expect(gate.account?.server.displayName == "opentodo.example.com")
        #expect(gate.account?.connectionMode == .tunnelOnly)
        #expect(gate.signIn == nil)
        #expect(signedIn?.credentials.apiToken.revealedValue == "ot_not-a-real-token")
    }

    @Test("Sign-out warns about unsent changes", arguments: [(0, false), (1, true), (12, true), (-3, false)])
    func signOutWarning(count: Int, warns: Bool) {
        let gate = Self.gate(account: Self.account)
        gate.requestSignOut(unsentChangeCount: count)
        #expect(gate.signOutRequest?.warnsAboutUnsentChanges == warns)
        #expect(gate.signOutRequest?.unsentChangeCount == max(0, count))
    }

    @Test("Cancelling sign-out keeps the account")
    func cancelSignOut() {
        let gate = Self.gate(account: Self.account)
        gate.requestSignOut(unsentChangeCount: 2)
        gate.cancelSignOut()
        #expect(gate.signOutRequest == nil)
        #expect(gate.account == Self.account)
        gate.confirmSignOut()
        #expect(gate.account == Self.account)
    }

    @Test("Confirmed sign-out forgets the account and starts a new sign-in")
    func confirmSignOut() {
        let gate = Self.gate(account: Self.account)
        var signedOut: SignedInAccount?
        gate.onSignedOut = { signedOut = $0 }
        gate.requestSignOut(unsentChangeCount: 3)
        gate.confirmSignOut()
        #expect(gate.account == nil)
        #expect(gate.signOutRequest == nil)
        #expect(gate.signIn?.step == .server)
        #expect(signedOut == Self.account)
    }

    @Test("Sign-out without an account does nothing")
    func signOutWithoutAccount() {
        let gate = Self.gate()
        gate.requestSignOut(unsentChangeCount: 1)
        #expect(gate.signOutRequest == nil)
    }
}
