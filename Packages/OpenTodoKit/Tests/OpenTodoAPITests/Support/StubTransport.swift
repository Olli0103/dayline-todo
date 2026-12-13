import Foundation
import OpenTodoModel
import Synchronization
@testable import OpenTodoAPI

/// A transport that records every request and answers from a script.
final class StubTransport: HTTPTransport {
    typealias Handler = @Sendable (HTTPRequest) throws -> HTTPResponse

    private let state: Mutex<(requests: [HTTPRequest], queue: [Handler])>
    private let fallback: Handler?

    /// Answers the n-th request with the n-th handler; afterwards with `fallback`.
    init(_ queue: [Handler], fallback: Handler? = nil) {
        state = Mutex((requests: [], queue: queue))
        self.fallback = fallback
    }

    /// Answers every request with `handler`.
    convenience init(always handler: @escaping Handler) {
        self.init([], fallback: handler)
    }

    var requests: [HTTPRequest] { state.withLock { $0.requests } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let handler: Handler? = state.withLock { state in
            state.requests.append(request)
            return state.queue.isEmpty ? nil : state.queue.removeFirst()
        }
        guard let handler = handler ?? fallback else { throw URLError(.notConnectedToInternet) }
        return try handler(request)
    }
}

/// Builders for handlers.
enum Reply {
    static func fixture(_ name: String) -> StubTransport.Handler {
        { request in try Fixture.response(name, url: request.url) }
    }

    static func status(_ code: Int, headers: HTTPHeaders = [:], body: String = "") -> StubTransport.Handler {
        { request in HTTPResponse(statusCode: code, headers: headers, body: Data(body.utf8), url: request.url) }
    }

    static func json(_ code: Int = 200, _ body: String, headers: HTTPHeaders = [:]) -> StubTransport.Handler {
        var headers = headers
        headers["content-type"] = "application/json; charset=utf-8"
        return status(code, headers: headers, body: body)
    }

    static func openTodoError(_ code: Int, _ errorCode: String, headers: HTTPHeaders = [:]) -> StubTransport.Handler {
        json(code, #"{"error":{"code":"\#(errorCode)","message":"m"}}"#, headers: headers)
    }

    static func redirect(_ code: Int = 302, to location: String) -> StubTransport.Handler {
        status(code, headers: ["location": location, "content-type": "text/html"])
    }

    static func fail(_ code: URLError.Code) -> StubTransport.Handler {
        { _ in throw URLError(code) }
    }
}

/// Records sleeps instead of sleeping.
final class SleepRecorder: Sendable {
    private let delays = Mutex<[TimeInterval]>([])
    var recorded: [TimeInterval] { delays.withLock { $0 } }

    var environment: ClientEnvironment {
        ClientEnvironment(
            now: { Date(timeIntervalSince1970: 1_765_000_000) },
            jitter: { 0.5 },
            sleep: { [self] seconds in self.delays.withLock { $0.append(seconds) } })
    }
}

let testServer = ServerConfiguration(baseURL: URL(string: "https://opentodo.example.com")!)!
let testToken: Secret = "ot_test_token_not_real"
let testAccessJWT: Secret = "eyJ.test-access-jwt.not-real"

func makeClient(
    _ transport: StubTransport, token: Bool = true, access: CloudflareAccessCredential = .accessToken(testAccessJWT),
    tokenAccepted: Bool = false, accessAccepted: Bool = false, retry: RetryPolicy = .default,
    sleeps: SleepRecorder = SleepRecorder()
) -> OpenTodoClient {
    var providers: [any AuthProvider] = []
    if token { providers.append(OpenTodoTokenAuth(token: testToken, previouslyAccepted: tokenAccepted)) }
    providers.append(CloudflareAccessAuth(access, previouslyAccepted: accessAccepted))
    return OpenTodoClient(
        server: testServer, transport: transport, auth: ComposedAuth(providers), retryPolicy: retry,
        environment: sleeps.environment)
}

/// The error a throwing call threw, or `nil`.
func caught(_ body: () async throws -> Void) async -> (any Error)? {
    do {
        try await body()
        return nil
    } catch {
        return error
    }
}

/// `true` when no header of `request` carries any of the test secrets.
func carriesNoSecret(_ request: HTTPRequest) -> Bool {
    request.headers.allSatisfy { field in
        !field.value.contains(testToken.exposedValue) && !field.value.contains(testAccessJWT.exposedValue)
    }
}
