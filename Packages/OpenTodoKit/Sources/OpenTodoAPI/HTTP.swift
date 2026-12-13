import Foundation

/// An HTTP method. Only the ones the client uses.
public enum HTTPMethod: String, Sendable, Hashable, CaseIterable {
    case get = "GET"
    case head = "HEAD"
    case post = "POST"
    case put = "PUT"
    case patch = "PATCH"
    case delete = "DELETE"

    /// Idempotent by HTTP semantics (RFC 9110, section 9.2.2). POST and PATCH are not;
    /// they are retried only when the request says it is safe (see ``RetryPolicy``).
    public var isIdempotent: Bool {
        switch self {
        case .get, .head, .put, .delete: true
        case .post, .patch: false
        }
    }
}

/// HTTP header fields with case-insensitive names, in the order they were set.
///
/// Diagnostics show the field count. Header names and values may carry private data.
public struct HTTPHeaders: Sendable, Hashable, Sequence, ExpressibleByDictionaryLiteral,
    CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable
{
    public struct Field: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        public var name: String
        public var value: String

        public var description: String { "<redacted header>" }
        public var debugDescription: String { description }
        public var customMirror: Mirror { Mirror(self, children: [:]) }
    }

    private var fields: [Field] = []

    public init() {}

    public init(dictionaryLiteral elements: (String, String)...) {
        for (name, value) in elements { self[name] = value }
    }

    /// The first value for `name` (case-insensitive). Setting replaces every field with
    /// that name; setting `nil` removes them.
    public subscript(name: String) -> String? {
        get { fields.first { $0.name.caseInsensitiveEquals(name) }?.value }
        set {
            fields.removeAll { $0.name.caseInsensitiveEquals(name) }
            if let newValue { fields.append(Field(name: name, value: newValue)) }
        }
    }

    /// Every value for `name`, in order.
    public func values(for name: String) -> [String] {
        fields.filter { $0.name.caseInsensitiveEquals(name) }.map(\.value)
    }

    /// Adds a field without removing existing ones with the same name.
    public mutating func add(name: String, value: String) {
        fields.append(Field(name: name, value: value))
    }

    public func contains(_ name: String) -> Bool { self[name] != nil }

    public func makeIterator() -> IndexingIterator<[Field]> { fields.makeIterator() }

    /// Header names whose values are credentials or session state. Their values are
    /// never printed (docs/cloudflare.md, "No credentials in logs").
    public static let sensitiveNames: Set<String> = [
        "authorization", "proxy-authorization", "cookie", "set-cookie",
        "cf-access-token", "cf-access-client-id", "cf-access-client-secret",
        "cf-access-jwt-assertion", "cf-authorization", "location", "idempotency-key",
        "cf-access-metadata", "cf-access-metadata-request",
    ]

    /// `true` for header names whose values must not be logged. `Location` is included
    /// because Access login redirects carry the team name and signed parameters.
    public static func isSensitive(_ name: String) -> Bool {
        sensitiveNames.contains(name.lowercased())
    }

    /// One placeholder per field. Both names and values are redacted.
    public var redacted: [Field] {
        fields.map { _ in Field(name: "<redacted>", value: "<redacted>") }
    }

    public var description: String { "\(fields.count) headers" }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(self, children: ["count": fields.count])
    }

    public static func == (lhs: HTTPHeaders, rhs: HTTPHeaders) -> Bool {
        lhs.fields.count == rhs.fields.count
            && zip(lhs.fields, rhs.fields).allSatisfy {
                $0.name.caseInsensitiveEquals($1.name) && $0.value == $1.value
            }
    }

    public func hash(into hasher: inout Hasher) {
        for field in fields {
            hasher.combine(field.name.lowercased())
            hasher.combine(field.value)
        }
    }
}

/// One HTTP request as the client sends it.
///
/// Diagnostics show the method, a fixed route name and the body size.
public struct HTTPRequest: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    public var method: HTTPMethod
    public var url: URL
    public var headers: HTTPHeaders
    public var body: Data?
    /// Per-request timeout in seconds; `nil` uses the transport's default.
    public var timeout: TimeInterval?

    public init(
        method: HTTPMethod, url: URL, headers: HTTPHeaders = [:], body: Data? = nil,
        timeout: TimeInterval? = nil
    ) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
        self.timeout = timeout
    }

    public var description: String {
        "\(method.rawValue) \(diagnosticRoute), body: \(body?.count ?? 0) bytes"
    }

    /// The API may be mounted under a URL prefix. Only return names defined here,
    /// including for routes whose task ID or occurrence date is in the path.
    private var diagnosticRoute: String {
        let path = url.path(percentEncoded: true)
        guard let api = path.range(of: "/api/v1/", options: .backwards) else { return "unknown route" }
        let route = path[api.upperBound...]
        switch route {
        case "health": return "health"
        case "me": return "me"
        case "tasks": return "tasks"
        case "projects": return "projects"
        case "sections": return "sections"
        case "labels": return "labels"
        case "sync": return "sync"
        case "sync/events": return "sync events"
        case "quick-add/parse": return "quick add parse"
        case "maps/search": return "map search"
        default: break
        }

        let segments = route.split(separator: "/", omittingEmptySubsequences: false)
        guard segments.count >= 2, segments[0] == "tasks", !segments[1].isEmpty else { return "unknown route" }
        if segments.count == 2 { return "task" }
        if segments[2] == "occurrences" {
            if segments.count == 3 { return "task occurrences" }
            if segments.count == 5, !segments[3].isEmpty, segments[4] == "complete" || segments[4] == "skip" {
                return "task occurrence action"
            }
        }
        return "unknown route"
    }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(self, children: ["description": description])
    }
}

/// One HTTP response as the transport received it. Redirects are not followed by the
/// transport; a 3xx arrives here as it is.
///
/// Diagnostics show the status and the body size.
public struct HTTPResponse: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    public var statusCode: Int
    public var headers: HTTPHeaders
    public var body: Data
    /// The URL that answered, if the transport knows it.
    public var url: URL?

    public init(statusCode: Int, headers: HTTPHeaders = [:], body: Data = Data(), url: URL? = nil) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
        self.url = url
    }

    /// The media type without parameters, lowercased (`application/json`), if any.
    public var mediaType: String? {
        headers["content-type"]?
            .split(separator: ";", maxSplits: 1).first
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
    }

    /// `true` for `application/json` and `application/*+json`.
    public var isJSON: Bool {
        guard let mediaType else { return false }
        return mediaType == "application/json" || (mediaType.hasPrefix("application/") && mediaType.hasSuffix("+json"))
    }

    /// The `cf-ray` ID if it looks like one (letters, digits and dashes, at most 64
    /// characters). Safe for diagnostics on its own (docs/cloudflare.md).
    public var cfRay: String? {
        guard let value = headers["cf-ray"]?.trimmingCharacters(in: .whitespaces), !value.isEmpty,
            value.utf8.count <= 64,
            value.unicodeScalars.allSatisfy({ $0.isASCIIAlphanumeric || $0 == "-" })
        else { return nil }
        return value
    }

    public var description: String { "HTTP \(statusCode), body: \(body.count) bytes" }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(self, children: ["description": description])
    }
}

/// A secret value (API token, Access JWT, service-token secret). Printing, interpolating,
/// dumping or reflecting it yields `<redacted>`; only ``exposedValue`` reveals it.
public struct Secret: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable, ExpressibleByStringLiteral
{
    /// The secret itself. Use only to build the request header.
    public let exposedValue: String

    public init(_ value: String) { exposedValue = value }

    public init(stringLiteral value: String) { exposedValue = value }

    public var isEmpty: Bool { exposedValue.isEmpty }

    public var description: String { "<redacted>" }
    public var debugDescription: String { "<redacted>" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// The scheme, host and effective port of a URL. Credentials are only ever attached to
/// requests whose origin equals the configured server's origin.
public struct Origin: Sendable, Hashable, CustomStringConvertible {
    public let scheme: String
    public let host: String
    public let port: Int

    public init?(_ url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
            let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
            let rawHost = components.host, !rawHost.isEmpty
        else { return nil }
        self.scheme = scheme
        // Zone identifiers in scoped IPv6 addresses are interface names and case-sensitive.
        let zone = rawHost.firstIndex(of: "%") ?? rawHost.endIndex
        let host = rawHost[..<zone].lowercased() + rawHost[zone...]
        // A trailing dot names the same host ("example.com." == "example.com").
        self.host = host.hasSuffix(".") ? String(host.dropLast()) : host
        self.port = components.port ?? (scheme == "https" ? 443 : 80)
    }

    /// Never printed with the host: hostnames stay out of logs (docs/architecture.md).
    public var description: String { "\(scheme)://<host>:\(port)" }
}

extension String {
    func caseInsensitiveEquals(_ other: String) -> Bool {
        compare(other, options: .caseInsensitive) == .orderedSame
    }
}

extension Unicode.Scalar {
    var isASCIIAlphanumeric: Bool {
        ("a"..."z").contains(self) || ("A"..."Z").contains(self) || ("0"..."9").contains(self)
    }
}
