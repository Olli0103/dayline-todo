import Foundation
import Testing
@testable import OpenTodoFeatures

@Suite("Sign-in value types")
struct SignInTypesTests {
    static let value = "ot_not-a-real-token-0123456789"

    @Test("A secret never prints its value")
    func secretIsRedacted() {
        let secret = Secret(Self.value)
        var dumped = ""
        dump(secret, to: &dumped)
        for text in [
            "\(secret)", String(describing: secret), String(reflecting: secret), dumped,
            "\(ServiceToken(clientID: secret, clientSecret: secret))",
            "\(AccessCredential.loginToken(secret))",
            "\(AccessCredential.serviceToken(ServiceToken(clientID: secret, clientSecret: secret)))",
            "\(SignInCredentials(apiToken: secret, access: .loginToken(secret)))",
        ] {
            #expect(!text.contains(Self.value), "\(text)")
            #expect(text.contains("redacted"))
        }
        #expect(secret.revealedValue == Self.value)
    }

    @Test("A sign-in result prints no secret")
    func resultIsRedacted() throws {
        let secret = Secret(Self.value)
        let result = SignInResult(
            account: SignedInAccount(server: try ServerAddress(parsing: "opentodo.example.com"), connectionMode: .accessLogin),
            credentials: SignInCredentials(apiToken: secret, access: .loginToken(secret)))
        var dumped = ""
        dump(result, to: &dumped)
        #expect(!"\(result)".contains(Self.value))
        #expect(!dumped.contains(Self.value))
    }

    @Test(
        "Only scopes that can sync are accepted",
        arguments: [
            ("full", true), ("admin", true), ("app", true), ("read", false), ("agent", false), ("future", false),
        ]
    )
    func tokenScope(value: String, canSync: Bool) {
        #expect(TokenScope(serverValue: value).canSync == canSync)
    }

    @Test("Unknown scopes are kept")
    func unknownScope() {
        #expect(TokenScope(serverValue: "future") == .other("future"))
    }

    @Test("Access methods lead to modes B and C")
    func accessMethods() {
        #expect(AccessMethod.login.connectionMode == .accessLogin)
        #expect(AccessMethod.serviceToken.connectionMode == .accessServiceToken)
        #expect(FakeSignInService.loginCredential.connectionMode == .accessLogin)
    }

    @Test("The scenario launch argument is parsed")
    func scenarioArgument() {
        #expect(SignInScenario.from(arguments: ["app", "--sign-in-scenario=accessDenied"]) == .accessDenied)
        #expect(SignInScenario.from(arguments: ["--sign-in-scenario=offline", "--sign-in-scenario=tunnelOnly"]) == .tunnelOnly)
        #expect(SignInScenario.from(arguments: ["--sign-in-scenario=nonsense"]) == nil)
        #expect(SignInScenario.from(arguments: ["--show-sign-in"]) == nil)
    }

    @Test("Scenarios contain no real hostnames or credentials")
    func scenariosAreInvented() {
        #expect(SignInScenario.sampleRay.hasPrefix("0000000000000000"))
        if case let .loginToken(secret) = FakeSignInService.loginCredential {
            #expect(secret.revealedValue.hasPrefix("fake-"))
        } else {
            Issue.record("The fake login returns a login token")
        }
    }
}
