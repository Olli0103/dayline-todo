import Foundation
import Synchronization

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Sends one HTTP request and returns the response as it arrived.
///
/// Implementations must **not** follow redirects: a 3xx is returned to the client, which
/// classifies it (docs/cloudflare.md, "No credentials to the wrong host"). They throw
/// `URLError` (or `CancellationError`) for transport failures; HTTP error statuses are
/// responses, not errors. Tests stub this protocol; production uses ``URLSessionTransport``.
public protocol HTTPTransport: Sendable {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

/// A response whose body arrives piece by piece, as it is sent: server-sent events
/// (`GET /api/v1/sync/events`, docs/architecture.md "Live updates").
public struct HTTPStreamResponse: Sendable {
    /// Status, headers and the URL that answered; its `body` is empty.
    public var head: HTTPResponse
    /// The body as it arrives. It finishes when the server closes the response and throws
    /// the transport's error (a `URLError`) when the connection fails. Ending the
    /// iteration early, or cancelling the task that iterates, cancels the request.
    public var body: AsyncThrowingStream<Data, any Error>

    public init(head: HTTPResponse, body: AsyncThrowingStream<Data, any Error>) {
        self.head = head
        self.body = body
    }
}

/// A transport that can also hand out a response's body while it is still arriving.
///
/// The same rules as ``HTTPTransport`` apply: redirects are never followed (a 3xx is the
/// response), and transport failures are thrown as `URLError` or `CancellationError`.
public protocol HTTPStreamingTransport: HTTPTransport {
    /// Sends `request` and returns as soon as the response head has arrived.
    func open(_ request: HTTPRequest) async throws -> HTTPStreamResponse
}

/// The production transport over `URLSession`.
///
/// - Redirects are never followed: the session delegate answers every redirect with `nil`,
///   so the 3xx response itself is returned.
/// - No cookies are stored or sent and nothing is cached: the Access login sets
///   `CF_AppSession` cookies, and mode B sends the Access token as a header instead
///   (docs/cloudflare.md). The configuration is ephemeral.
/// - ``send(_:)`` limits the bytes received for each route. An oversized body fails
///   with `URLError(.dataLengthExceedsMaximum)`.
/// - ``open(_:)`` streams a body on the same session, with the same rules. A request's
///   timeout is the longest pause between two pieces of data (`URLRequest.timeoutInterval`),
///   so a stream whose pings stop fails with `URLError(.timedOut)`; the session's resource
///   timeout (7 days) is left as it is.
public final class URLSessionTransport: HTTPStreamingTransport {
    private let session: URLSession
    private let delegate: SessionDelegate
    private let defaultTimeout: TimeInterval

    /// - Parameters:
    ///   - timeout: per-request timeout in seconds when the request has none. The upstream
    ///     CLI uses 15 s, the web app 30 s (server-contract.md, "Retry rules").
    ///   - configure: adjusts the ephemeral configuration (tests register `URLProtocol`s).
    public init(timeout: TimeInterval = 30, configure: (URLSessionConfiguration) -> Void = { _ in }) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = timeout
        configure(configuration)
        let delegate = SessionDelegate()
        self.delegate = delegate
        self.defaultTimeout = timeout
        self.session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let task = session.dataTask(with: urlRequest(for: request))
        let bodyLimit = Self.responseBodyLimit(for: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.register(task, bodyLimit: bodyLimit, continuation: continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    /// See "HTTP response body budgets" in docs/architecture.md for the fixture sizes.
    private static func responseBodyLimit(for request: HTTPRequest) -> Int {
        let mib = 1_024 * 1_024
        // Match route components after any configured base path. Preserve escaped slashes
        // so an identifier containing "/" cannot masquerade as another route.
        let path = URLComponents(url: request.url, resolvingAgainstBaseURL: true)?.percentEncodedPath ?? ""
        switch (request.method, path.split(separator: "/").suffix(3)) {
        case (.post, ["api", "v1", "sync"]):
            return 32 * mib
        case (.get, ["api", "v1", "tasks"]):
            return 16 * mib
        case (_, ["api", "v1", "tasks"]),
            (.get, ["api", "v1", "projects"]),
            (.get, ["api", "v1", "sections"]),
            (.get, ["api", "v1", "labels"]):
            return 4 * mib
        default:
            return path.contains("/api/v1/tasks/") ? 4 * mib : mib
        }
    }

    public func open(_ request: HTTPRequest) async throws -> HTTPStreamResponse {
        let task = session.dataTask(with: urlRequest(for: request))
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.registerStream(task, continuation: continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func urlRequest(for request: HTTPRequest) -> URLRequest {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method.rawValue
        urlRequest.timeoutInterval = request.timeout ?? defaultTimeout
        urlRequest.httpShouldHandleCookies = false
        urlRequest.cachePolicy = .reloadIgnoringLocalCacheData
        for field in request.headers { urlRequest.addValue(field.value, forHTTPHeaderField: field.name) }
        urlRequest.httpBody = request.body
        return urlRequest
    }
}

/// Collects data per task and completes the waiting continuation, or hands the data of a
/// stream on as it arrives. Refuses every redirect.
private final class SessionDelegate: NSObject, URLSessionDataDelegate, Sendable {
    private enum Pending {
        /// ``URLSessionTransport/send(_:)``: the whole body, then the response.
        case buffered(CheckedContinuation<HTTPResponse, any Error>, limit: Int, body: Data)
        /// ``URLSessionTransport/open(_:)`` before the response head arrived.
        case awaitingHead(CheckedContinuation<HTTPStreamResponse, any Error>, Data)
        /// ``URLSessionTransport/open(_:)`` after it: data goes to the body stream.
        case streaming(AsyncThrowingStream<Data, any Error>.Continuation)
    }

    private enum DataDelivery {
        case overflow(CheckedContinuation<HTTPResponse, any Error>)
        case stream(AsyncThrowingStream<Data, any Error>.Continuation)
    }

    private let pending = Mutex<[Int: Pending]>([:])

    func register(
        _ task: URLSessionTask, bodyLimit: Int, continuation: CheckedContinuation<HTTPResponse, any Error>
    ) {
        pending.withLock { $0[task.taskIdentifier] = .buffered(continuation, limit: bodyLimit, body: Data()) }
    }

    func registerStream(_ task: URLSessionTask, continuation: CheckedContinuation<HTTPStreamResponse, any Error>) {
        pending.withLock { $0[task.taskIdentifier] = .awaitingHead(continuation, Data()) }
    }

    #if canImport(FoundationNetworking)
    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        completionHandler(.allow)
        startStream(dataTask, response: response)
    }
    #else
    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        completionHandler(.allow)
        startStream(dataTask, response: response)
    }
    #endif

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let id = dataTask.taskIdentifier
        let delivery: DataDelivery? = pending.withLock { pending in
            // Take ownership of the buffer before appending, so Data can grow in place.
            switch pending.removeValue(forKey: id) {
            case .buffered(let continuation, let limit, var buffer)?:
                guard data.count <= limit - buffer.count else { return .overflow(continuation) }
                buffer.append(data)
                pending[id] = .buffered(continuation, limit: limit, body: buffer)
                return nil
            case .awaitingHead(let continuation, var buffer)?:
                buffer.append(data)
                pending[id] = .awaitingHead(continuation, buffer)
                return nil
            case let .streaming(stream)?:
                pending[id] = .streaming(stream)
                return .stream(stream)
            case nil:
                return nil
            }
        }
        switch delivery {
        case let .overflow(continuation)?:
            // The entry is gone, so neither the cancellation callback nor a late chunk can
            // deliver the discarded reply or complete the continuation again.
            dataTask.cancel()
            continuation.resume(throwing: URLError(.dataLengthExceedsMaximum))
        case let .stream(stream)?:
            stream.yield(data)
        case nil:
            break
        }
    }

    #if canImport(FoundationNetworking)
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
    #else
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
    #endif

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let entry = pending.withLock({ $0.removeValue(forKey: task.taskIdentifier) }) else { return }
        switch entry {
        case let .buffered(continuation, _, data):
            if let error {
                continuation.resume(throwing: error)
            } else if let http = task.response as? HTTPURLResponse {
                continuation.resume(returning: Self.response(http, body: data))
            } else {
                continuation.resume(throwing: URLError(.badServerResponse))
            }
        case let .awaitingHead(continuation, data):
            // The head was never reported on its own (a Foundation that skips
            // `didReceive response` for an answer without a body): hand over what came.
            if let error {
                continuation.resume(throwing: error)
            } else if let http = task.response as? HTTPURLResponse {
                let (body, stream) = AsyncThrowingStream<Data, any Error>.makeStream()
                if !data.isEmpty { stream.yield(data) }
                stream.finish()
                continuation.resume(returning: HTTPStreamResponse(head: Self.response(http, body: Data()), body: body))
            } else {
                continuation.resume(throwing: URLError(.badServerResponse))
            }
        case let .streaming(stream):
            if let error {
                stream.finish(throwing: error)
            } else {
                stream.finish()
            }
        }
    }

    /// The head of a stream arrived: the caller of `open` gets it, and the body follows.
    private func startStream(_ task: URLSessionDataTask, response: URLResponse) {
        let (body, stream) = AsyncThrowingStream<Data, any Error>.makeStream()
        let started: (CheckedContinuation<HTTPStreamResponse, any Error>, Data)? = pending.withLock { pending in
            guard case let .awaitingHead(continuation, data)? = pending[task.taskIdentifier] else { return nil }
            pending[task.taskIdentifier] = .streaming(stream)
            return (continuation, data)
        }
        guard let (continuation, data) = started else { return }
        guard let http = response as? HTTPURLResponse else {
            pending.withLock { _ = $0.removeValue(forKey: task.taskIdentifier) }
            task.cancel()
            continuation.resume(throwing: URLError(.badServerResponse))
            return
        }
        stream.onTermination = { _ in task.cancel() }
        if !data.isEmpty { stream.yield(data) }
        continuation.resume(returning: HTTPStreamResponse(head: Self.response(http, body: Data()), body: body))
    }

    private static func response(_ http: HTTPURLResponse, body: Data) -> HTTPResponse {
        var headers = HTTPHeaders()
        for (name, value) in http.allHeaderFields {
            guard let name = name as? String else { continue }
            headers.add(name: name, value: "\(value)")
        }
        return HTTPResponse(statusCode: http.statusCode, headers: headers, body: body, url: http.url)
    }
}
