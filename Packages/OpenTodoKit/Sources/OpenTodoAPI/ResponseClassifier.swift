import Foundation
import OpenTodoModel

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What one HTTP response means for the client.
public enum ResponseOutcome: Sendable, Hashable {
    /// Use the response (a 2xx that is what the endpoint promises).
    case success
    /// A redirect to the same origin (scheme, host and port identical to the configured
    /// server) that may be followed once, with credentials.
    case followRedirect(URL)
    /// A failure from the ``AppError`` taxonomy.
    case failure(AppError)
    /// OpenTodo refused this request with a JSON error outside the taxonomy.
    case refusal(OpenTodoRefusal)
}

/// Everything the classifier needs besides the response itself.
public struct ClassificationContext: Sendable, Hashable {
    /// Origin of the configured server; the only origin that ever gets credentials.
    public var serverOrigin: Origin
    public var requestURL: URL
    public var method: HTTPMethod
    /// What was sent: decides `unauthorized` vs. `expired` and `accessGate` vs. `accessExpired`.
    public var authorization: Authorization
    /// Whether a 2xx must carry a JSON body (false for `DELETE`).
    public var expectsJSON: Bool
    /// Redirects already followed for this attempt (at most one is ever followed).
    public var redirectsFollowed: Int
    /// The current time, for a `Retry-After` HTTP date.
    public var now: Date

    public init(
        serverOrigin: Origin, requestURL: URL, method: HTTPMethod, authorization: Authorization = .none,
        expectsJSON: Bool = true, redirectsFollowed: Int = 0, now: Date = Date()
    ) {
        self.serverOrigin = serverOrigin
        self.requestURL = requestURL
        self.method = method
        self.authorization = authorization
        self.expectsJSON = expectsJSON
        self.redirectsFollowed = redirectsFollowed
        self.now = now
    }
}

/// Classifies responses and transport errors into the error taxonomy of
/// docs/architecture.md, using the detection signals of docs/cloudflare.md.
///
/// Rules, in order (the first that matches wins):
/// 1. `cf-mitigated: challenge` (any status) → `challenge`.
/// 2. A response from another origin than the request (a transport that followed a
///    redirect) → `contract`. 3xx: a `Location` on `*.cloudflareaccess.com` or a
///    `/cdn-cgi/access/` path, or a `WWW-Authenticate: Cloudflare-Access` header →
///    `accessGate` (`accessExpired` if the Access credential worked before). A redirect to
///    any other origin → `contract`, never followed. A same-origin `301/302/303` for
///    `GET`/`HEAD` or a same-origin `307/308` → followed once; a second one → `contract`.
/// 3. 401/403 with `WWW-Authenticate: Cloudflare-Access` → `accessGate` / `accessExpired`.
/// 4. 524 → `timeout`. 530, or a Cloudflare "error code: 1033" body → `tunnelUnavailable`.
/// 5. OpenTodo's JSON error envelope decides the rest: 401 → `unauthorized` (`expired` if
///    the token worked before), 429 → `rateLimited`, 5xx → `server`, other 4xx →
///    ``OpenTodoRefusal``. `cf-ray` and `server: cloudflare` are on every response through
///    the tunnel, so they are never used to call a response "Cloudflare's"
///    (server-contract.md, "401 and 403").
/// 6. Not OpenTodo JSON: an Access login page → `accessGate`; a challenge page →
///    `challenge`; 401 → `accessGate`; 403 → `accessDenied`; 429 → `rateLimited`;
///    502/503/504 and 520–527 → `tunnelUnavailable` when Cloudflare generated them,
///    otherwise `server`; other 5xx → `server`.
/// 7. 2xx: success, unless JSON was expected and an HTML or other non-JSON body arrived
///    (Access login page, challenge page, or anything else → `contract`). Where no JSON
///    is expected, an HTML Access login page or challenge page is still `accessGate` or
///    `challenge`; any other body is success.
/// 8. Anything else → `contract`.
public enum ResponseClassifier {
    public static func classify(_ response: HTTPResponse, context: ClassificationContext) -> ResponseOutcome {
        let ray = response.cfRay
        let allowsAccess = context.serverOrigin.scheme == "https"
        let accessGate: AppError
        if allowsAccess {
            accessGate = context.authorization.access?.wasAccepted == true ? .accessExpired : .accessGate
        } else {
            accessGate = .contract()
        }

        // 1. Browser challenge, whatever the status.
        if response.headers.values(for: "cf-mitigated").contains(where: { $0.lowercased().contains("challenge") }) {
            return .failure(.challenge(cfRay: ray))
        }

        // 2. Redirects (and transports that followed one anyway).
        if let answered = response.url, let requested = Origin(context.requestURL), Origin(answered) != requested {
            return .failure(.contract())
        }
        if (300...399).contains(response.statusCode) {
            return classifyRedirect(response, context: context, accessGate: accessGate)
        }

        let status = response.statusCode
        let envelope = OpenTodoErrorEnvelope.decode(from: response)
        let page = envelope == nil ? BodySniffer(response) : nil

        // 3. Access asks for authentication in a header.
        if (status == 401 || status == 403) && response.asksForAccessLogin {
            return .failure(accessGate)
        }

        // 4. Cloudflare edge errors that are unambiguous by status or body.
        if status == 524 { return .failure(.timeout(cfRay: ray)) }
        if status == 530 || page?.isTunnelError == true { return .failure(.tunnelUnavailable(cfRay: ray)) }

        // 5. OpenTodo answered with its JSON error envelope.
        if let envelope {
            return classifyOpenTodoError(envelope, response: response, context: context)
        }

        // 6. A non-OpenTodo error: Cloudflare, or a proxy in between.
        if !(200...299).contains(status) {
            return classifyForeignError(
                response, page: page ?? BodySniffer(response), accessGate: accessGate, allowsAccess: allowsAccess,
                now: context.now)
        }

        // 7. 2xx. Where no JSON is expected (a profile picture, issue #397) an HTML page is
        // still looked at: a login or challenge page is not the server's answer.
        if response.body.isEmpty || response.isJSON { return .success }
        if !context.expectsJSON, response.mediaType != "text/html" { return .success }
        let sniffed = page ?? BodySniffer(response)
        if sniffed.isAccessLoginPage { return .failure(accessGate) }
        if sniffed.isChallengePage { return .failure(.challenge(cfRay: ray)) }
        return context.expectsJSON ? .failure(.contract()) : .success
    }

    /// The taxonomy case for an error thrown by the transport, or `nil` for cancellation
    /// (which the client rethrows as `CancellationError`).
    public static func classify(transportError error: any Error) -> AppError? {
        if error is CancellationError { return nil }
        if let appError = error as? AppError { return appError }
        guard let urlError = error as? URLError else { return .offline }
        switch urlError.code {
        case .cancelled:
            return nil
        case .timedOut:
            return .timeout(cfRay: nil)
        case .badURL, .unsupportedURL, .badServerResponse, .cannotParseResponse, .cannotDecodeRawData,
            .cannotDecodeContentData, .zeroByteResource, .httpTooManyRedirects, .redirectToNonExistentLocation,
            .userAuthenticationRequired, .userCancelledAuthentication:
            return .contract()
        case .dataLengthExceedsMaximum:
            // An answer larger than the route allows (`URLSessionTransport`): the server was
            // reached, so it is not `offline`, which would wait for a network path that
            // never changes.
            return .contract()
        case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
            .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected,
            .clientCertificateRequired:
            return .certificate
        default:
            // Not connected, connection lost, DNS, cannot connect.
            return .offline
        }
    }

    private static func classifyRedirect(
        _ response: HTTPResponse, context: ClassificationContext, accessGate: AppError
    ) -> ResponseOutcome {
        guard let location = response.headers["location"]?.trimmingCharacters(in: .whitespaces),
            let target = URL(string: location, relativeTo: context.requestURL)?.absoluteURL
        else {
            return .failure(response.asksForAccessLogin ? accessGate : .contract())
        }
        if target.isCloudflareAccessURL || response.asksForAccessLogin {
            return .failure(accessGate)
        }
        // Never follow to another origin: credentials would go along (docs/cloudflare.md).
        guard Origin(target) == context.serverOrigin, Origin(context.requestURL) == context.serverOrigin,
            target.user == nil, target.password == nil,
            context.serverOrigin.scheme == "https" || LocalHTTP.allows(target.absoluteString),
            context.redirectsFollowed == 0
        else { return .failure(.contract()) }
        // 301/302/303 turn other methods into GET, so only GET and HEAD keep their meaning.
        let keepsMethod = context.method == .get || context.method == .head
        switch response.statusCode {
        case 307, 308:
            return .followRedirect(target)
        case 301, 302, 303:
            return keepsMethod ? .followRedirect(target) : .failure(.contract())
        default:
            return .failure(.contract())
        }
    }

    private static func classifyOpenTodoError(
        _ envelope: OpenTodoErrorEnvelope, response: HTTPResponse, context: ClassificationContext
    ) -> ResponseOutcome {
        let status = response.statusCode
        switch status {
        case 401:
            return .failure(context.authorization.token?.wasAccepted == true ? .expired : .unauthorized)
        case 429:
            return .failure(
                .rateLimited(retryAfter: RetryAfter.parse(response.headers["retry-after"], now: context.now)))
        case 500...599:
            return .failure(.server(statusCode: status))
        case 400...499:
            return .refusal(
                OpenTodoRefusal(
                    statusCode: status, code: envelope.error.code, message: envelope.error.message,
                    field: envelope.error.field))
        default:
            // An error envelope on a 1xx/2xx/3xx status is not what the API promises.
            return .failure(.contract())
        }
    }

    private static func classifyForeignError(
        _ response: HTTPResponse, page: BodySniffer, accessGate: AppError, allowsAccess: Bool, now: Date
    ) -> ResponseOutcome {
        let status = response.statusCode
        let ray = response.cfRay
        if page.isAccessLoginPage { return .failure(accessGate) }
        if page.isChallengePage { return .failure(.challenge(cfRay: ray)) }
        switch status {
        case 401:
            return .failure(accessGate)
        case 403:
            return .failure(allowsAccess ? .accessDenied(cfRay: ray) : .contract())
        case 429:
            return .failure(.rateLimited(retryAfter: RetryAfter.parse(response.headers["retry-after"], now: now)))
        case 502, 503, 504, 520...527:
            return .failure(
                response.isCloudflareGenerated(page) ? .tunnelUnavailable(cfRay: ray) : .server(statusCode: status))
        case 500...599:
            return .failure(.server(statusCode: status))
        default:
            return .failure(.contract())
        }
    }
}

/// Looks at the start of a non-JSON body for Cloudflare's pages. Only markers, never the
/// content, leave this type.
struct BodySniffer {
    let text: String

    init(_ response: HTTPResponse) {
        text = String(decoding: response.body.prefix(64 * 1024), as: UTF8.self).lowercased()
    }

    /// The Cloudflare Access login page (or a page pointing to it).
    var isAccessLoginPage: Bool {
        text.contains("cloudflareaccess.com") || text.contains("/cdn-cgi/access/")
    }

    /// A Cloudflare managed or interactive challenge page.
    var isChallengePage: Bool {
        text.contains("/cdn-cgi/challenge-platform/") || text.contains("challenges.cloudflare.com")
            || text.contains("cf_chl_opt") || text.contains("<title>just a moment...</title>")
    }

    /// Cloudflare error 1033: the tunnel has no healthy connector.
    var isTunnelError: Bool {
        text.contains("error code: 1033") || text.contains("error 1033") || text.contains("error code 1033")
    }

    var mentionsCloudflare: Bool { text.contains("cloudflare") }
}

extension HTTPResponse {
    /// `WWW-Authenticate: Cloudflare-Access …`, sent by Access when it wants a login.
    var asksForAccessLogin: Bool {
        headers.values(for: "www-authenticate").contains {
            $0.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("cloudflare-access")
        }
    }

    /// A non-OpenTodo response that Cloudflare's edge generated (its error page). Only
    /// used once OpenTodo's envelope has been ruled out.
    func isCloudflareGenerated(_ page: BodySniffer) -> Bool {
        headers["server"]?.lowercased().contains("cloudflare") == true || cfRay != nil || page.mentionsCloudflare
    }
}

extension URL {
    /// A Cloudflare Access login URL: `*.cloudflareaccess.com` or a `/cdn-cgi/access/` path.
    var isCloudflareAccessURL: Bool {
        let host = (URLComponents(url: self, resolvingAgainstBaseURL: true)?.host ?? "").lowercased()
        return host == "cloudflareaccess.com" || host.hasSuffix(".cloudflareaccess.com")
            || path.lowercased().contains("/cdn-cgi/access/")
    }
}
