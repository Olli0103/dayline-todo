import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoAPI

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// ``URLSessionTransport`` against a real `URLSession` and a loopback HTTP server, so the
/// "never follow redirects" guarantee is checked on each platform's Foundation (the
/// delegate signature differs between Apple platforms and Linux).
@Suite("URLSessionTransport", .serialized)
struct URLSessionTransportTests {
    @Test("Passes method, headers and body; returns status, headers and body")
    func roundTrip() async throws {
        let server = try LoopbackServer()
        defer { server.stop() }
        server.respond(
            to: "/api/v1/tasks", status: 201, headers: [("Content-Type", "application/json"), ("cf-ray", "0000-AAA")],
            body: #"{"ok":true}"#)
        let request = HTTPRequest(
            method: .post, url: server.baseURL.appendingPathComponent("api/v1/tasks"),
            headers: ["X-Test": "1", "Content-Type": "application/json"], body: Data(#"{"title":"a"}"#.utf8))
        let response = try await URLSessionTransport(timeout: 10).send(request)
        #expect(response.statusCode == 201)
        #expect(response.headers["content-type"] == "application/json")
        #expect(response.cfRay == "0000-AAA")
        #expect(String(decoding: response.body, as: UTF8.self) == #"{"ok":true}"#)
        let head = try #require(server.requests.first)
        #expect(head.hasPrefix("POST /api/v1/tasks HTTP/1.1"))
        #expect(head.lowercased().contains("x-test: 1"))
    }

    @Test("A 302 is returned as it is and never followed", arguments: [301, 302, 303, 307, 308])
    func redirectNotFollowed(status: Int) async throws {
        let server = try LoopbackServer()
        defer { server.stop() }
        server.respond(to: "/start", status: status, headers: [("Location", "/landed")])
        server.respond(to: "/landed", status: 200, body: "followed")
        let response = try await URLSessionTransport(timeout: 10).send(
            HTTPRequest(method: .get, url: server.baseURL.appendingPathComponent("start")))
        #expect(response.statusCode == status)
        #expect(response.headers["location"] == "/landed")
        #expect(server.requests.count == 1)
    }

    @Test("No cookies are stored or sent back")
    func noCookies() async throws {
        let server = try LoopbackServer()
        defer { server.stop() }
        server.respond(to: "/a", status: 200, headers: [("Set-Cookie", "CF_AppSession=test; Path=/")])
        server.respond(to: "/b", status: 200)
        let transport = URLSessionTransport(timeout: 10)
        _ = try await transport.send(HTTPRequest(method: .get, url: server.baseURL.appendingPathComponent("a")))
        _ = try await transport.send(HTTPRequest(method: .get, url: server.baseURL.appendingPathComponent("b")))
        // Read once, and stop here when the second request is missing: indexing past the
        // end would crash the whole test process instead of failing this test.
        let requests = server.requests
        try #require(requests.count == 2)
        #expect(!requests[1].lowercased().contains("cookie"))
    }

    @Test("Client over URLSession: redirect to another origin sends nothing there")
    func clientRedirectToOtherOrigin() async throws {
        let server = try LoopbackServer()
        let other = try LoopbackServer()
        defer {
            server.stop()
            other.stop()
        }
        server.respond(to: "/api/v1/tasks", status: 302, headers: [("Location", "\(other.baseURL)/api/v1/tasks")])
        other.respond(
            to: "/api/v1/tasks", status: 200, headers: [("Content-Type", "application/json")], body: #"{"tasks":[]}"#)
        let client = OpenTodoClient(
            server: try #require(ServerConfiguration(baseURL: server.baseURL)),
            transport: URLSessionTransport(timeout: 10),
            auth: ComposedAuth(OpenTodoTokenAuth(token: testToken), CloudflareAccessAuth(.accessToken(testAccessJWT))),
            environment: SleepRecorder().environment)
        let error = await caught { _ = try await client.tasks() }
        #expect(error as? AppError == .contract())
        #expect(other.requests.isEmpty)
        #expect(server.requests.count == 1)
        #expect(server.requests.first?.contains(testToken.exposedValue) == true)
    }

    @Test("Client over URLSession: a local HTTP server cannot start Access")
    func clientAccessGate() async throws {
        let server = try LoopbackServer()
        defer { server.stop() }
        server.respond(
            to: "/api/v1/tasks", status: 302,
            headers: [
                ("Location", "https://example-team.cloudflareaccess.com/cdn-cgi/access/login/opentodo.example.com"),
                ("Content-Type", "text/html"),
            ], body: "<html>302 Found</html>")
        let client = OpenTodoClient(
            server: try #require(ServerConfiguration(baseURL: server.baseURL)),
            transport: URLSessionTransport(timeout: 10),
            auth: NoAuth(), environment: SleepRecorder().environment)
        let error = await caught { _ = try await client.tasks() }
        #expect(error as? AppError == .contract())
        #expect(server.requests.count == 1)
    }

    @Test("Connection refused is offline")
    func connectionRefused() async throws {
        let server = try LoopbackServer()
        let url = server.baseURL.appendingPathComponent("x")
        server.stop()
        let error = await caught {
            _ = try await URLSessionTransport(timeout: 5).send(HTTPRequest(method: .get, url: url))
        }
        #expect(ResponseClassifier.classify(transportError: try #require(error)) == .offline)
    }
}
