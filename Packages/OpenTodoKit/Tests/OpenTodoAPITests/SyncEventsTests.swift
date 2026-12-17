import Foundation
import OpenTodoModel
import Synchronization
import Testing
@testable import OpenTodoAPI

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A streaming transport that answers from a script; a stream's body is fed by the test
/// or comes in fixed pieces.
final class StreamStubTransport: HTTPStreamingTransport {
    typealias Handler = @Sendable (HTTPRequest) throws -> HTTPStreamResponse

    private let state: Mutex<(requests: [HTTPRequest], queue: [Handler])>

    init(_ queue: [Handler]) {
        state = Mutex((requests: [], queue: queue))
    }

    var requests: [HTTPRequest] { state.withLock { $0.requests } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        Issue.record("The stream must be opened, not sent")
        throw URLError(.unsupportedURL)
    }

    func open(_ request: HTTPRequest) async throws -> HTTPStreamResponse {
        let handler: Handler? = state.withLock { state in
            state.requests.append(request)
            return state.queue.isEmpty ? nil : state.queue.removeFirst()
        }
        guard let handler else { throw URLError(.notConnectedToInternet) }
        return try handler(request)
    }
}

/// A body the test writes to, and whether the reader let go of it.
final class FedBody: Sendable {
    private final class Flag: Sendable {
        let value = Mutex(false)
    }

    let stream: AsyncThrowingStream<Data, any Error>
    let continuation: AsyncThrowingStream<Data, any Error>.Continuation
    private let ended = Flag()

    init() {
        (stream, continuation) = AsyncThrowingStream<Data, any Error>.makeStream()
        continuation.onTermination = { [ended] _ in ended.value.withLock { $0 = true } }
    }

    var isTerminated: Bool { ended.value.withLock { $0 } }

    func send(_ text: String) { continuation.yield(Data(text.utf8)) }
}

enum StreamReply {
    /// `200 text/event-stream` whose body is `pieces`, then the end.
    static func events(_ pieces: [String], headers: HTTPHeaders = [:]) -> StreamStubTransport.Handler {
        { request in
            let (body, continuation) = AsyncThrowingStream<Data, any Error>.makeStream()
            for piece in pieces { continuation.yield(Data(piece.utf8)) }
            continuation.finish()
            return HTTPStreamResponse(head: eventStreamHead(request, headers: headers), body: body)
        }
    }

    /// `200 text/event-stream` whose body is `body`.
    static func events(fedBy body: FedBody) -> StreamStubTransport.Handler {
        { request in HTTPStreamResponse(head: eventStreamHead(request), body: body.stream) }
    }

    /// Any buffered answer, handed over as a stream in one piece.
    static func answer(_ handler: @escaping StubTransport.Handler) -> StreamStubTransport.Handler {
        { request in
            var response = try handler(request)
            let (body, continuation) = AsyncThrowingStream<Data, any Error>.makeStream()
            continuation.yield(response.body)
            continuation.finish()
            response.body = Data()
            return HTTPStreamResponse(head: response, body: body)
        }
    }

    private static func eventStreamHead(_ request: HTTPRequest, headers: HTTPHeaders = [:]) -> HTTPResponse {
        var headers = headers
        headers["content-type"] = "text/event-stream; charset=utf-8"
        return HTTPResponse(statusCode: 200, headers: headers, url: request.url)
    }
}

func makeStreamingClient(
    _ transport: StreamStubTransport, accessAccepted: Bool = false, auth: (any AuthProvider)? = nil
) -> OpenTodoClient {
    OpenTodoClient(
        server: testServer, transport: transport,
        auth: auth
            ?? ComposedAuth(
                OpenTodoTokenAuth(token: testToken),
                CloudflareAccessAuth(.accessToken(testAccessJWT), previouslyAccepted: accessAccepted)),
        environment: SleepRecorder().environment)
}

/// Every event of `stream` until it ends.
func collect(_ stream: SyncEventStream) async throws -> [SyncEvent] {
    var events: [SyncEvent] = []
    for try await event in stream { events.append(event) }
    return events
}

@Suite("Live updates: GET /api/v1/sync/events")
struct SyncEventsClientTests {
    @Test("Opens the stream for the device with both credentials and reads ops and pings")
    func opensAndReads() async throws {
        let transport = StreamStubTransport([
            StreamReply.events(["event: ops\ndata: {\"cur", "sor\":158}\n\n: ping\n", "\n"])
        ])
        let events = try await collect(makeStreamingClient(transport).syncEvents(device: "dayline:3c54"))
        #expect(events == [.ops(cursor: 158), .ping])
        let request = try #require(transport.requests.first)
        #expect(request.method == .get)
        #expect(request.url.absoluteString == "https://opentodo.example.com/api/v1/sync/events?device=dayline:3c54")
        #expect(request.headers["accept"] == "text/event-stream")
        #expect(request.headers["authorization"] == "Bearer \(testToken.exposedValue)")
        #expect(request.headers["cf-access-token"] == testAccessJWT.exposedValue)
        #expect(request.timeout == OpenTodoClient.syncEventsIdleTimeout)
    }

    @Test("A local HTTP stream sends only the OpenTodo credential and refuses Access redirects")
    func localStream() async throws {
        let url = try #require(URL(string: "http://localhost:3000"))
        let transport = StreamStubTransport([
            StreamReply.answer(Reply.status(302, headers: ["location": "https://example.test/cdn-cgi/access/login/"]))
        ])
        let client = OpenTodoClient(
            server: try #require(ServerConfiguration(baseURL: url)), transport: transport,
            auth: ComposedAuth(OpenTodoTokenAuth(token: testToken), CloudflareAccessAuth(.accessToken(testAccessJWT))))
        let error = await caught { _ = try await client.syncEvents(device: "d") }
        #expect(error as? AppError == .contract())
        try #require(transport.requests.count == 1)
        let request = transport.requests[0]
        #expect(Origin(request.url) == Origin(url))
        #expect(request.headers["Authorization"] == "Bearer \(testToken.exposedValue)")
        #expect(request.headers["cf-access-token"] == nil)
    }

    @Test("An ops event without a readable cursor still wakes; other events are skipped")
    func unreadableAndUnknown() async throws {
        let transport = StreamStubTransport([
            StreamReply.events(["event: ops\ndata: {}\n\nevent: hello\ndata: 1\n\ndata: plain message\n\n"])
        ])
        let events = try await collect(makeStreamingClient(transport).syncEvents(device: "d"))
        #expect(events == [.ops(cursor: nil)])
    }

    @Test("503 busy is its own error, with Retry-After")
    func busy() async throws {
        let transport = StreamStubTransport([
            StreamReply.answer(Reply.openTodoError(503, "busy", headers: ["retry-after": "120"]))
        ])
        let error = await caught { _ = try await makeStreamingClient(transport).syncEvents(device: "d") }
        #expect(error as? SyncEventsBusy == SyncEventsBusy(retryAfter: 120))
    }

    @Test("An oversized non-event reply cannot be classified from its JSON prefix")
    func oversizedNonEventReply() async {
        let transport = StreamStubTransport([
            StreamReply.answer { request in
                var response = try Reply.openTodoError(503, "busy", headers: ["retry-after": "120"])(request)
                response.body.append(Data(repeating: 0x20, count: 64 * 1024))
                return response
            }
        ])
        let error = await caught { _ = try await makeStreamingClient(transport).syncEvents(device: "d") }
        // The server was reached: a reply over the limit is not `offline`.
        #expect(error as? AppError == .contract())
    }

    @Test("A 503 from Cloudflare (not OpenTodo) is the tunnel, not busy")
    func cloudflare503() async throws {
        let transport = StreamStubTransport([
            StreamReply.answer(
                Reply.status(
                    503, headers: ["content-type": "text/html", "cf-ray": "8f3a2b1c4d5e6f70-FRA"], body: "<html>"))
        ])
        let error = await caught { _ = try await makeStreamingClient(transport).syncEvents(device: "d") }
        #expect(error as? AppError == .tunnelUnavailable(cfRay: "8f3a2b1c4d5e6f70-FRA"))
    }

    @Test("A redirect to Cloudflare Access is classified, never followed")
    func accessRedirect() async throws {
        let transport = StreamStubTransport([
            StreamReply.answer(Reply.redirect(to: "https://team.cloudflareaccess.com/cdn-cgi/access/login"))
        ])
        let error = await caught { _ = try await makeStreamingClient(transport).syncEvents(device: "d") }
        #expect(error as? AppError == .accessGate)
        #expect(transport.requests.count == 1)
    }

    @Test("The Access gate after the credential worked before is accessExpired")
    func accessExpired() async throws {
        let transport = StreamStubTransport([
            StreamReply.answer(Reply.redirect(to: "https://team.cloudflareaccess.com/cdn-cgi/access/login"))
        ])
        let error = await caught {
            _ = try await makeStreamingClient(transport, accessAccepted: true).syncEvents(device: "d")
        }
        #expect(error as? AppError == .accessExpired)
    }

    @Test("A redirect to another host is a contract failure; nothing is sent there")
    func otherHostRedirect() async throws {
        let transport = StreamStubTransport([
            StreamReply.answer(Reply.redirect(to: "https://elsewhere.example.net/api/v1/sync/events")),
            StreamReply.events([]),
        ])
        let error = await caught { _ = try await makeStreamingClient(transport).syncEvents(device: "d") }
        #expect(error as? AppError == .contract())
        #expect(transport.requests.count == 1)
        #expect(transport.requests.allSatisfy { $0.url.host == "opentodo.example.com" })
    }

    @Test("A same-origin redirect is followed once, with the credentials")
    func sameOriginRedirect() async throws {
        let transport = StreamStubTransport([
            StreamReply.answer(Reply.redirect(307, to: "/api/v1/sync/events/?device=d")),
            StreamReply.events([": ping\n\n"]),
        ])
        let events = try await collect(makeStreamingClient(transport).syncEvents(device: "d"))
        #expect(events == [.ping])
        #expect(transport.requests.count == 2)
        #expect(transport.requests.last?.headers["authorization"] == "Bearer \(testToken.exposedValue)")
    }

    @Test("OpenTodo's 401 and 404 come out as the taxonomy and a refusal")
    func openTodoErrors() async throws {
        let unauthorized = StreamStubTransport([StreamReply.answer(Reply.openTodoError(401, "unauthorized"))])
        let error = await caught { _ = try await makeStreamingClient(unauthorized).syncEvents(device: "d") }
        #expect(error as? AppError == .unauthorized)

        let missing = StreamStubTransport([StreamReply.answer(Reply.openTodoError(404, "not_found"))])
        let refusal = await caught { _ = try await makeStreamingClient(missing).syncEvents(device: "d") }
        #expect((refusal as? OpenTodoRefusal)?.statusCode == 404)
    }

    @Test("A 2xx that is not an event stream is a contract failure")
    func notAStream() async throws {
        let transport = StreamStubTransport([StreamReply.answer(Reply.json(200, #"{"ok":true}"#))])
        let error = await caught { _ = try await makeStreamingClient(transport).syncEvents(device: "d") }
        #expect(error as? AppError == .contract())
    }

    @Test("An Access login page with 200 is the Access gate")
    func accessPage() async throws {
        let transport = StreamStubTransport([
            StreamReply.answer(
                Reply.status(
                    200, headers: ["content-type": "text/html"],
                    body: "<html><a href=\"https://team.cloudflareaccess.com/\">Sign in</a></html>"))
        ])
        let error = await caught { _ = try await makeStreamingClient(transport).syncEvents(device: "d") }
        #expect(error as? AppError == .accessGate)
    }

    @Test("Opening the stream proves the token and the Access credential")
    func recordsAcceptance() async throws {
        let events = Mutex<[AuthEvent]>([])
        let auth = RecordingAuth(
            ComposedAuth(OpenTodoTokenAuth(token: testToken), CloudflareAccessAuth(.accessToken(testAccessJWT)))
        ) { event in events.withLock { $0.append(event) } }
        let transport = StreamStubTransport([StreamReply.events([])])
        _ = try await makeStreamingClient(transport, auth: auth).syncEvents(device: "d")
        #expect(events.withLock { $0 } == [.accessCredentialAccepted, .tokenAccepted])
    }

    @Test("A connection lost mid-stream ends the events with offline")
    func lostMidStream() async throws {
        let body = FedBody()
        let transport = StreamStubTransport([StreamReply.events(fedBy: body)])
        let stream = try await makeStreamingClient(transport).syncEvents(device: "d")
        body.send(": ping\n\n")
        body.continuation.finish(throwing: URLError(.networkConnectionLost))
        var received: [SyncEvent] = []
        let error = await caught {
            for try await event in stream { received.append(event) }
        }
        #expect(received == [.ping])
        #expect(error as? AppError == .offline)
    }

    @Test("A line longer than the limit ends the stream with a contract failure")
    func overlongLine() async throws {
        let long = "data: " + String(repeating: "a", count: ServerSentEventParser.maximumLength + 10)
        let transport = StreamStubTransport([StreamReply.events([long])])
        let stream = try await makeStreamingClient(transport).syncEvents(device: "d")
        let error = await caught { _ = try await collect(stream) }
        #expect(error as? AppError == .contract())
    }

    @Test("Letting go of the events closes the connection")
    func cancelClosesBody() async throws {
        let body = FedBody()
        let transport = StreamStubTransport([StreamReply.events(fedBy: body)])
        let stream = try await makeStreamingClient(transport).syncEvents(device: "d")
        let reader = Task {
            for try await _ in stream {}
        }
        body.send(": ping\n\n")
        reader.cancel()
        for _ in 0..<300 where !body.isTerminated { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(body.isTerminated)
    }

    @Test("A transport that cannot stream is a contract failure, and nothing is sent")
    func noStreamingTransport() async throws {
        let transport = StubTransport([])
        let error = await caught { _ = try await makeClient(transport).syncEvents(device: "d") }
        #expect(error as? AppError == .contract())
        #expect(transport.requests.isEmpty)
    }
}

/// The stream over a real `URLSession` and a loopback server (Linux and Apple Foundation).
@Suite("Live updates over URLSession", .serialized)
struct SyncEventsURLSessionTests {
    @Test("Streams an event-stream body")
    func streams() async throws {
        let server = try LoopbackServer()
        defer { server.stop() }
        server.respond(
            to: "/api/v1/sync/events?device=d1", status: 200,
            headers: [("Content-Type", "text/event-stream"), ("Cache-Control", "no-cache")],
            body: "event: ops\ndata: {\"cursor\":5}\n\n: ping\n\n")
        let configuration = try #require(ServerConfiguration(baseURL: server.baseURL))
        let client = OpenTodoClient(
            server: configuration, transport: URLSessionTransport(timeout: 10),
            auth: OpenTodoTokenAuth(token: testToken))
        let events = try await collect(client.syncEvents(device: "d1"))
        #expect(events == [.ops(cursor: 5), .ping])
        let head = try #require(server.requests.first)
        #expect(head.hasPrefix("GET /api/v1/sync/events?device=d1 HTTP/1.1"))
        #expect(head.lowercased().contains("accept: text/event-stream"))
    }

    @Test("A redirect is returned as it is and never followed")
    func redirectNotFollowed() async throws {
        let server = try LoopbackServer()
        defer { server.stop() }
        server.respond(to: "/start", status: 302, headers: [("Location", "/landed")])
        server.respond(to: "/landed", status: 200, headers: [("Content-Type", "text/event-stream")], body: ": ping\n\n")
        let opened = try await URLSessionTransport(timeout: 10).open(
            HTTPRequest(method: .get, url: server.baseURL.appendingPathComponent("start")))
        #expect(opened.head.statusCode == 302)
        #expect(opened.head.headers["location"] == "/landed")
        for try await _ in opened.body {}
        #expect(server.requests.count == 1)
    }

    @Test("Connection refused is offline")
    func refused() async throws {
        let server = try LoopbackServer()
        let url = server.baseURL
        server.stop()
        let configuration = try #require(ServerConfiguration(baseURL: url))
        let client = OpenTodoClient(
            server: configuration, transport: URLSessionTransport(timeout: 5),
            auth: OpenTodoTokenAuth(token: testToken))
        let error = await caught { _ = try await client.syncEvents(device: "d") }
        #expect(error as? AppError == .offline)
    }
}
