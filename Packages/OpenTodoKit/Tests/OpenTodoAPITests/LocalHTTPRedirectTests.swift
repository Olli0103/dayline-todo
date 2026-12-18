import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoAPI

/// A server on the local network over HTTP (audit R5): its token goes to that origin alone.
/// A redirect to another device on the network, to another port, to the same host over HTTPS
/// or to a public server is refused before anything is sent there; one to the same origin is
/// followed once, as over HTTPS, and still carries only the OpenTodo token.
@Suite("Client: local HTTP redirects")
struct LocalHTTPRedirectTests {
    static let origin = "http://192.168.1.10:3000"

    static func client(_ transport: StubTransport) throws -> OpenTodoClient {
        let url = try #require(URL(string: origin))
        let server = try #require(ServerConfiguration(baseURL: url))
        return OpenTodoClient(
            server: server, transport: transport,
            auth: ComposedAuth(OpenTodoTokenAuth(token: testToken), CloudflareAccessAuth(.accessToken(testAccessJWT))),
            retryPolicy: .never)
    }

    @Test(
        "A redirect off the local origin is refused; nothing goes to the new address",
        arguments: [
            // Another device on the same network.
            "http://192.168.1.11:3000/api/v1/tasks",
            // The same address on another port.
            "http://192.168.1.10:8080/api/v1/tasks",
            // The same host over HTTPS is another origin, too.
            "https://192.168.1.10:3000/api/v1/tasks",
            // A public server.
            "https://opentodo.example.com/api/v1/tasks",
            // Another local name.
            "http://nas.local/api/v1/tasks",
            // Scheme-relative, to another device.
            "//192.168.1.12/api/v1/tasks",
            // The same origin with user info.
            "http://user@192.168.1.10:3000/api/v1/tasks",
        ],
        [301, 302, 307, 308]
    )
    func foreignRedirect(location: String, status: Int) async throws {
        let transport = StubTransport(always: Reply.redirect(status, to: location))
        let client = try Self.client(transport)
        let error = await caught { _ = try await client.tasks() }
        #expect(error as? AppError == .contract())
        let request = try #require(transport.requests.first)
        #expect(transport.requests.count == 1)
        #expect(request.url.absoluteString == "\(Self.origin)/api/v1/tasks")
        #expect(request.headers["cf-access-token"] == nil)
    }

    @Test("A same-origin redirect is followed once, with the OpenTodo token only")
    func sameOrigin() async throws {
        let transport = StubTransport([
            Reply.redirect(307, to: "/api/v1/tasks/"), Reply.json(200, #"{"tasks":[]}"#),
        ])
        _ = try await Self.client(transport).tasks()
        #expect(
            transport.requests.map(\.url.absoluteString) == [
                "\(Self.origin)/api/v1/tasks", "\(Self.origin)/api/v1/tasks/",
            ])
        #expect(transport.requests.allSatisfy { $0.headers["Authorization"] == "Bearer \(testToken.exposedValue)" })
        #expect(transport.requests.allSatisfy { $0.headers["cf-access-token"] == nil })
    }
}
