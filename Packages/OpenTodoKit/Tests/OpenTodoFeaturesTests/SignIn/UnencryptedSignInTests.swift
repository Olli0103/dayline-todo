import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoFeatures

/// Signing in to a server on the local network over HTTP (audit R5): the API token goes out
/// unencrypted only after the user allowed it for that server; the warning alone is no
/// consent. HTTPS never asks, and nothing ever falls back from HTTPS to HTTP.
@MainActor
@Suite("Sign-in over local HTTP")
struct UnencryptedSignInTests {
    /// A synthetic marker, never a real token.
    static let token = "ot_r5-canary-not-a-token"

    static func atTokenStep(
        _ address: String, script: FakeSignInService.Script = .init()
    ) async throws -> (SignInModel, FakeSignInService, ServerAddress) {
        let server = try ServerAddress(parsing: address)
        let service = FakeSignInService(script)
        let model = SignInModel(service: service, defaultServer: address)
        await model.submitServer()
        try #require(model.step == .apiToken)
        return (model, service, server)
    }

    @Test(
        "Local HTTP: no token goes out until the user allows the unencrypted connection",
        arguments: ["http://192.168.1.10:3000", "http://nas.local", "http://localhost:8080", "http://[fe80::1%25en0]"])
    func tokenWaitsForConsent(address: String) async throws {
        let (model, service, server) = try await Self.atTokenStep(address)
        #expect(!model.allowsUnencryptedConnection)

        model.apiToken = Self.token
        await model.submitAPIToken()
        #expect(model.inputProblem == .unencryptedConnectionNotAllowed)
        #expect(model.step == .apiToken)
        #expect(model.result == nil)
        #expect(model.apiToken == Self.token, "The typed token stays for the second try")
        #expect(await service.calls == [.probe(server)])

        model.allowsUnencryptedConnection = true
        #expect(model.allowsUnencryptedConnection)
        #expect(model.inputProblem == nil)
        await model.submitAPIToken()
        #expect(model.step == .done)
        #expect(model.result?.account.server == server)
        #expect(await service.calls == [.probe(server), .validateToken(server, accessMode: nil)])
    }

    @Test("The consent holds for one server: another address, or the same one entered again, asks again")
    func consentPerServer() async throws {
        let (model, service, first) = try await Self.atTokenStep("http://192.168.1.10:3000")
        model.allowsUnencryptedConnection = true

        model.goBack()
        #expect(model.step == .server)
        #expect(!model.allowsUnencryptedConnection)
        model.serverText = "http://192.168.1.11:3000"
        await model.submitServer()
        let second = try ServerAddress(parsing: "http://192.168.1.11:3000")
        #expect(model.server == second)
        #expect(!model.allowsUnencryptedConnection)
        model.apiToken = Self.token
        await model.submitAPIToken()
        #expect(model.inputProblem == .unencryptedConnectionNotAllowed)

        model.goBack()
        model.serverText = "http://192.168.1.10:3000"
        await model.submitServer()
        #expect(model.server == first)
        #expect(!model.allowsUnencryptedConnection, "Back on the server step, the earlier yes is gone")
        model.apiToken = Self.token
        await model.submitAPIToken()
        #expect(model.inputProblem == .unencryptedConnectionNotAllowed)
        #expect(await service.calls == [.probe(first), .probe(second), .probe(first)])
    }

    @Test("Turning the consent off again stops the token")
    func consentWithdrawn() async throws {
        let (model, service, server) = try await Self.atTokenStep("http://nas.local")
        model.allowsUnencryptedConnection = true
        model.allowsUnencryptedConnection = false
        model.apiToken = Self.token
        await model.submitAPIToken()
        #expect(model.inputProblem == .unencryptedConnectionNotAllowed)
        #expect(await service.calls == [.probe(server)])
    }

    @Test("Retry and Paste Again on the same server keep the consent")
    func consentSurvivesRecovery() async throws {
        let (model, service, server) = try await Self.atTokenStep(
            "http://192.168.1.10:3000",
            script: .init(tokenValidation: [
                .failure(.offline), .failure(.unauthorized), .success(FakeSignInService.fullToken),
            ]))
        model.allowsUnencryptedConnection = true
        model.apiToken = Self.token
        await model.submitAPIToken()
        #expect(model.error == .offline)
        await model.recover(.retry)
        #expect(model.error == .unauthorized)
        await model.recover(.pasteTokenAgain)
        #expect(model.allowsUnencryptedConnection)
        model.apiToken = Self.token
        await model.submitAPIToken()
        #expect(model.step == .done)
        let validation = FakeSignInService.Call.validateToken(server, accessMode: nil)
        #expect(await service.calls == [.probe(server), validation, validation, validation])
    }

    @Test("HTTPS never asks, and the switch cannot be turned on for it")
    func httpsNeverAsks() async throws {
        let (model, service, server) = try await Self.atTokenStep("opentodo.example.com")
        model.allowsUnencryptedConnection = true
        #expect(!model.allowsUnencryptedConnection)
        model.apiToken = Self.token
        await model.submitAPIToken()
        #expect(model.step == .done)
        #expect(await service.calls == [.probe(server), .validateToken(server, accessMode: nil)])
    }

    @Test(
        "A local address without a scheme is HTTPS, and a failed HTTPS probe never retries over HTTP",
        arguments: ["192.168.1.10:3000", "nas.local", "localhost:8080"],
        [AppError.certificate, .offline, .timeout(cfRay: nil)])
    func noSilentHTTP(address: String, failure: AppError) async throws {
        let service = FakeSignInService(.init(probe: [.failure(failure)]))
        let model = SignInModel(service: service, defaultServer: address)
        await model.submitServer()
        let server = try #require(model.server)
        #expect(server.url.scheme == "https")
        #expect(!server.usesHTTP)
        await model.recover(.retry)
        #expect(await service.calls == [.probe(server), .probe(server)])
        #expect(model.serverText == address)
    }
}
