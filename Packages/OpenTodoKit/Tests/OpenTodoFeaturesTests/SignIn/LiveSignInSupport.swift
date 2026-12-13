import Foundation
import OpenTodoAPI
import OpenTodoModel
import Synchronization
@testable import OpenTodoFeatures

/// The test server. Invented: `.test` is reserved and never resolves.
let liveHost = "todo.example.test"
let liveServer = try! ServerAddress(parsing: liveHost)
/// Invented credentials; none is real.
let liveToken = "ot_live-test-token-not-real"
let liveAccessToken = "header.eyJleHAiOjE4MDAwMDAwMDB9.not-a-signature"

/// A transport that answers by path from a script and records every request.
final class ScriptedTransport: HTTPTransport {
    typealias Handler = @Sendable (HTTPRequest) throws -> HTTPResponse

    private let state = Mutex<(requests: [HTTPRequest], handlers: [String: [Handler]])>((requests: [], handlers: [:]))

    /// Answers requests for `path` with the handlers in order; the last one stays.
    func on(_ path: String, _ handlers: Handler...) {
        state.withLock { $0.handlers[path] = handlers }
    }

    var requests: [HTTPRequest] { state.withLock { $0.requests } }

    func requests(to path: String) -> [HTTPRequest] { requests.filter { $0.url.path == path } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let handler: Handler? = state.withLock { state in
            state.requests.append(request)
            guard var list = state.handlers[request.url.path], let first = list.first else { return nil }
            if list.count > 1 {
                list.removeFirst()
                state.handlers[request.url.path] = list
            }
            return first
        }
        guard let handler else { throw URLError(.notConnectedToInternet) }
        return try handler(request)
    }
}

/// Response builders, shaped like the real ones (docs/cloudflare.md; the probe of the test
/// server recorded in Tests/OpenTodoAPITests/Fixtures, `access-gate-same-host`).
enum Answer {
    static func json(_ status: Int = 200, _ body: String) -> ScriptedTransport.Handler {
        { request in
            HTTPResponse(
                statusCode: status,
                headers: ["content-type": "application/json; charset=utf-8", "server": "cloudflare"],
                body: Data(body.utf8), url: request.url)
        }
    }

    static func health(_ version: String = "1.15.0") -> ScriptedTransport.Handler {
        json(200, #"{"status":"ok","version":"\#(version)","app_sign_in":true,"app_sso":false}"#)
    }

    static func me(scope: String = "full", name: String = "Alex Example", id: String = "user-1")
        -> ScriptedTransport.Handler
    {
        json(
            200,
            #"{"user":{"id":"\#(id)","name":"\#(name)"},"auth":{"method":"token","scope":"\#(scope)","#
                + #""token_id":"t1","token_name":"iPhone"}}"#)
    }

    static func openTodoError(_ status: Int, _ code: String) -> ScriptedTransport.Handler {
        json(status, #"{"error":{"code":"\#(code)","message":"m"}}"#)
    }

    /// Cloudflare Access: `302` to the same host's login path, as the test server answers.
    static let accessGate: ScriptedTransport.Handler = { request in
        HTTPResponse(
            statusCode: 302,
            headers: [
                "content-type": "text/html",
                "cache-control": "private, max-age=0, no-store",
                "location": "https://\(liveHost)/cdn-cgi/access/login/\(liveHost)?kid=x&meta=y&redirect_url=%2F",
                "www-authenticate": #"Cloudflare-Access resource_metadata="https://\#(liveHost)/.well-known/x""#,
                "server": "cloudflare",
            ],
            body: Data("<html>302 Found</html>".utf8), url: request.url)
    }

    /// Access denies this identity: 403 HTML without `WWW-Authenticate`.
    static let accessDenied: ScriptedTransport.Handler = { request in
        HTTPResponse(
            statusCode: 403, headers: ["content-type": "text/html", "server": "cloudflare"],
            body: Data("<html>Forbidden</html>".utf8), url: request.url)
    }

    static let tunnelDown: ScriptedTransport.Handler = { request in
        HTTPResponse(
            statusCode: 530, headers: ["content-type": "text/plain", "server": "cloudflare"],
            body: Data("error code: 1033".utf8), url: request.url)
    }
}

/// A login web view stand-in: answers from a script and records calls.
final class ScriptedPresenter: AccessLoginPresenter {
    enum Call: Hashable {
        case logIn(ServerAddress, freshSession: Bool)
        case discard(ServerAddress)
    }

    private let state: Mutex<(results: [AccessLoginWebResult], calls: [Call])>

    init(_ results: AccessLoginWebResult...) {
        state = Mutex((results: results.isEmpty ? [.token(Secret(liveAccessToken))] : results, calls: []))
    }

    var calls: [Call] { state.withLock { $0.calls } }

    func logIn(at server: ServerAddress, freshSession: Bool) async -> AccessLoginWebResult {
        state.withLock { state in
            state.calls.append(.logIn(server, freshSession: freshSession))
            let first = state.results[0]
            if state.results.count > 1 { state.results.removeFirst() }
            return first
        }
    }

    func discardSession(for server: ServerAddress) async {
        state.withLock { $0.calls.append(.discard(server)) }
    }
}

/// A client environment that never sleeps and has a fixed clock.
let testEnvironment = ClientEnvironment(
    now: { Date(timeIntervalSince1970: 1_765_000_000) }, jitter: { 0.5 }, sleep: { _ in })
