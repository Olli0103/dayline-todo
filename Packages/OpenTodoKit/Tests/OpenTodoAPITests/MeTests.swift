import Foundation
import OpenTodoModel
import Synchronization
import Testing
@testable import OpenTodoAPI

@Suite("GET /api/v1/me")
struct MeTests {
    @Test("Decodes user and auth without assuming account encryption")
    func decodes() async throws {
        let transport = StubTransport([
            Reply.json(
                200,
                #"{"user":{"id":"00000000-0000-4000-8000-000000000001","name":"Ada","email":"ada@example.com","#
                    + #""role":"owner","createdAt":1},"auth":{"method":"token","scope":"full","token_id":"t1","#
                    + #""token_name":"iPhone"},"mfa":{"enrolled":false},"minClientVersion":1,"day_parts":false}"#)
        ])
        let me = try await makeClient(transport).me()
        #expect(me.user?.id == "00000000-0000-4000-8000-000000000001")
        #expect(me.user?.name == "Ada")
        #expect(me.auth?.method == "token")
        #expect(me.auth?.scope == "full")
        #expect(me.auth?.tokenID == "t1")
        #expect(me.auth?.tokenName == "iPhone")
        #expect(me.encryptionEnabled == nil)
        let request = try #require(transport.requests.first)
        #expect(request.url.path == "/api/v1/me")
        #expect(request.headers["Authorization"] == "Bearer \(testToken.exposedValue)")
        #expect(request.headers["cf-access-token"] == testAccessJWT.exposedValue)
    }

    @Test(
        "Only an explicit encryption.enabled boolean reports the account setting",
        arguments: [
            (#"{"enabled":true,"keyVersion":2}"#, true as Bool?),
            (#"{"enabled":false,"keyVersion":0}"#, false),
            (#"{"enabled":true,"keyVersion":99}"#, true),
            (#"{"keyVersion":2}"#, nil),
            (#"{"enabled":"false"}"#, nil),
            (#"{"enabled":1}"#, nil),
            ("null", nil),
        ])
    func encryption(json: String, expected: Bool?) async throws {
        let body = #"{"auth":{"scope":"full"},"encryption":\#(json),"minClientVersion":1}"#
        let me = try await makeClient(StubTransport([Reply.json(200, body)])).me()
        #expect(me.encryptionEnabled == expected)
        #expect(me.auth?.scope == "full")
    }

    @Test("Fields of the wrong type are dropped, not fatal")
    func lenient() async throws {
        let transport = StubTransport([Reply.json(200, #"{"user":{"id":7,"name":null},"auth":{"scope":"read"}}"#)])
        let me = try await makeClient(transport).me()
        #expect(me.user?.id == nil)
        #expect(me.auth?.scope == "read")
    }

    @Test("A body that is not JSON is a contract failure")
    func notJSON() async {
        let transport = StubTransport([Reply.json(200, "[")])
        #expect(await caught { _ = try await makeClient(transport).me() } as? AppError == .contract())
    }

    @Test("A revoked token is unauthorized; a workspace-limited one a scope refusal")
    func refusals() async throws {
        let revoked = StubTransport([Reply.openTodoError(401, "unauthorized")])
        #expect(await caught { _ = try await makeClient(revoked).me() } as? AppError == .unauthorized)
        let limited = StubTransport([Reply.openTodoError(403, "token_restricted")])
        let refusal = try #require(await caught { _ = try await makeClient(limited).me() } as? OpenTodoRefusal)
        #expect(refusal.isScopeProblem)
    }

    @Test("The Access gate on /me is accessGate, and accessExpired once the credential worked")
    func accessGate() async {
        let first = StubTransport([Reply.fixture("access-gate")])
        #expect(await caught { _ = try await makeClient(first).me() } as? AppError == .accessGate)
        let later = StubTransport([Reply.fixture("access-gate")])
        #expect(
            await caught { _ = try await makeClient(later, accessAccepted: true).me() } as? AppError == .accessExpired)
    }
}

@Suite("RecordingAuth")
struct RecordingAuthTests {
    @Test("Passes credentials through and reports each event after the wrapped provider")
    func forwards() async throws {
        let events = Mutex<[AuthEvent]>([])
        let token = OpenTodoTokenAuth(token: testToken)
        let auth = RecordingAuth(token) { event in events.withLock { $0.append(event) } }
        let transport = StubTransport([Reply.json(200, #"{"tasks":[]}"#), Reply.openTodoError(401, "unauthorized")])
        let client = OpenTodoClient(server: testServer, transport: transport, auth: auth, retryPolicy: .never)
        _ = try await client.tasks()
        // No Access credential was sent, so only the token's acceptance is reported.
        #expect(events.withLock { $0 } == [.tokenAccepted])
        // The wrapped provider saw it too: a later 401 is "expired".
        #expect(await caught { _ = try await client.tasks() } as? AppError == .expired)
    }
}
