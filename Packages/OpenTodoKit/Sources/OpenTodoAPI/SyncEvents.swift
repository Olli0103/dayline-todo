import Foundation
import OpenTodoModel

/// What the live-updates stream (`GET /api/v1/sync/events`) reports. It never carries
/// data; it only says when to run an exchange (docs/server-contract.md, "Sync protocol":
/// `event: ops` / `data: {"cursor":158}`, `: ping` every 25 s; upstream docs/sync.md
/// v1.15.0, "Live updates").
public enum SyncEvent: Sendable, Hashable {
    /// `event: ops`: the server's op log moved on. `cursor` is the `cursor` of its data;
    /// `nil` when the data has none the client can read, which still means "run an
    /// exchange" (on the safe side: one exchange too many, never one too few).
    case ops(cursor: Int64?)
    /// A comment line (`: ping`): the connection is alive.
    case ping
}

/// The events of one live-updates connection, in order. It finishes when the server ends
/// the response (for example when the account opened more than 10 streams and this one
/// was the oldest), and throws an ``AppError`` from the taxonomy when the connection
/// fails (`CancellationError` when it was cancelled). Ending the iteration closes the
/// connection.
public typealias SyncEventStream = AsyncThrowingStream<SyncEvent, any Error>

/// The server refused another live-updates stream: 503 `busy` (more than 20 streams from
/// this address or 2,000 on the server; docs/server-contract.md, "Rate limits").
public struct SyncEventsBusy: Error, Sendable, Hashable {
    /// The delay from `Retry-After`, in seconds, when the answer had one.
    public var retryAfter: TimeInterval?

    public init(retryAfter: TimeInterval?) {
        self.retryAfter = retryAfter
    }
}

extension OpenTodoClient {
    /// How long a live-updates connection may stay silent before it counts as broken:
    /// the server pings every 25 s, so this allows one lost ping and some delay. A proxy
    /// that buffers the stream (and so delivers no ping) fails it after this time.
    public static let syncEventsIdleTimeout: TimeInterval = 60

    /// The most of a non-stream answer that is read to classify it.
    static let syncEventsErrorBodyLimit = 64 * 1024

    /// `GET /api/v1/sync/events?device=<id>`: opens the live-updates stream for this
    /// installation's sync device ID.
    ///
    /// The same rules as every other request: the OpenTodo token and the Access credential
    /// go only to the configured origin; a redirect to Cloudflare Access is `accessGate`
    /// (`accessExpired`), a redirect to another origin is `contract`, both never followed;
    /// a same-origin redirect is followed once. The request is never retried here: the
    /// caller reconnects with its own backoff (docs/architecture.md, "Live updates").
    ///
    /// - Returns: once the server answered with `200 text/event-stream`.
    /// - Throws: ``SyncEventsBusy`` for 503 `busy`; otherwise what ``send(_:)`` throws
    ///   (``AppError``, ``OpenTodoRefusal``, `CancellationError`, the auth provider's
    ///   errors). A 2xx that is not an event stream is `AppError.contract`. A transport
    ///   that cannot stream is `AppError.contract` as well.
    public func syncEvents(device: String) async throws -> SyncEventStream {
        guard let streaming = transport as? any HTTPStreamingTransport,
            var url = server.url(path: "/api/v1/sync/events", query: [QueryItem("device", device)])
        else { throw AppError.contract() }
        let provided = try await auth.authorization()
        var redirectsFollowed = 0

        while true {
            try Task.checkCancellation()
            var headers = HTTPHeaders()
            headers["Accept"] = "text/event-stream"
            headers["Cache-Control"] = "no-cache"
            // Credentials only for the configured origin, never for anything else.
            var sent = Authorization.none
            if Origin(url) == server.origin {
                sent = credentials(provided, includeToken: true)
                for field in sent.headers { headers[field.name] = field.value }
            }
            let request = HTTPRequest(method: .get, url: url, headers: headers, timeout: Self.syncEventsIdleTimeout)

            let opened: HTTPStreamResponse
            do {
                opened = try await streaming.open(request)
            } catch {
                throw Self.streamFailure(error)
            }

            let head = opened.head
            let sameOrigin = head.url.map { Origin($0) == Origin(url) } ?? true
            if sameOrigin, (200...299).contains(head.statusCode), head.mediaType == "text/event-stream" {
                await recordAuthEvents(response: head, outcome: .success, sent: sent)
                return Self.events(from: opened.body)
            }

            // Not a stream: read what came (bounded) and classify it like any answer.
            var response = head
            response.body = try await Self.collect(opened.body, limit: Self.syncEventsErrorBodyLimit)
            let context = ClassificationContext(
                serverOrigin: server.origin, requestURL: url, method: .get, authorization: sent, expectsJSON: true,
                redirectsFollowed: redirectsFollowed, now: environment.now())
            let outcome = ResponseClassifier.classify(response, context: context)
            await recordAuthEvents(response: response, outcome: outcome, sent: sent)
            if response.statusCode == 503, OpenTodoErrorEnvelope.decode(from: response)?.error.code == .busy {
                let retryAfter = RetryAfter.parse(response.headers["retry-after"], now: environment.now())
                throw SyncEventsBusy(retryAfter: retryAfter)
            }
            switch outcome {
            case let .followRedirect(target):
                redirectsFollowed += 1
                url = target
            case .success:
                throw AppError.contract()
            case let .refusal(refusal):
                throw refusal
            case let .failure(error):
                throw error
            }
        }
    }

    /// Parses `body` into ``SyncEvent``s. Events other than `ops` are skipped: the stream
    /// documents no others, and a newer server's additions must not break this client.
    static func events(from body: AsyncThrowingStream<Data, any Error>) -> SyncEventStream {
        let (events, continuation) = SyncEventStream.makeStream()
        let pump = Task {
            var parser = ServerSentEventParser()
            do {
                for try await chunk in body {
                    for message in try parser.feed(chunk) {
                        if let event = SyncEvent(message) { continuation.yield(event) }
                    }
                }
                continuation.finish()
            } catch is ServerSentEventParser.LineTooLong {
                continuation.finish(throwing: AppError.contract())
            } catch {
                continuation.finish(throwing: OpenTodoClient.streamFailure(error))
            }
        }
        continuation.onTermination = { _ in pump.cancel() }
        return events
    }

    /// Reads a complete non-event reply within `limit` bytes.
    private static func collect(_ body: AsyncThrowingStream<Data, any Error>, limit: Int) async throws -> Data {
        var data = Data()
        do {
            for try await chunk in body {
                guard chunk.count <= limit - data.count else { throw URLError(.dataLengthExceedsMaximum) }
                data.append(chunk)
            }
        } catch {
            throw streamFailure(error)
        }
        return data
    }

    /// A transport error as the taxonomy has it; cancellation stays cancellation.
    private static func streamFailure(_ error: any Error) -> any Error {
        ResponseClassifier.classify(transportError: error).map { $0 as any Error } ?? CancellationError()
    }
}

extension SyncEvent {
    /// The event a parsed message stands for, or `nil` for one this client ignores.
    init?(_ message: ServerSentEventMessage) {
        switch message {
        case .comment:
            self = .ping
        case let .event(event):
            guard event.type == "ops" else { return nil }
            struct Payload: Decodable { var cursor: Int64? }
            let cursor = (try? JSONDecoder().decode(Payload.self, from: Data(event.data.utf8)))?.cursor
            self = .ops(cursor: cursor)
        }
    }
}
