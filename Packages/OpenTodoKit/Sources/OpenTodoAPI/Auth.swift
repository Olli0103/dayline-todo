import Foundation
import Synchronization

/// Adds credentials to requests for the configured server.
///
/// The client asks the provider once per attempt and attaches the returned headers
/// **only** when the request's origin (scheme, host, port) equals the configured server's
/// origin; a request to any other origin is never sent with them (docs/cloudflare.md,
/// "No credentials to the wrong host").
///
/// Providers compose with ``ComposedAuth``: the app combines ``OpenTodoTokenAuth`` and
/// ``CloudflareAccessAuth`` so every request carries both (docs/architecture.md,
/// "One composed `AuthProvider`"). The credentials come from the Keychain (WP-21); this
/// module never stores them.
public protocol AuthProvider: Sendable {
    /// The credentials for the next request.
    func authorization() async throws -> Authorization

    /// Called when a response proved a credential works. WP-21 persists this, so that a
    /// later rejection is reported as `expired` / `accessExpired` instead of
    /// `unauthorized` / `accessGate`. Default: does nothing.
    func record(_ event: AuthEvent) async
}

extension AuthProvider {
    public func record(_ event: AuthEvent) async {}
}

/// What a response proved about the credentials that were sent.
public enum AuthEvent: Sendable, Hashable {
    /// OpenTodo answered (any OpenTodo JSON, even an error): the Access credential, if
    /// one was sent, got through Cloudflare Access.
    case accessCredentialAccepted
    /// OpenTodo answered 2xx to a request that carried the token.
    case tokenAccepted
}

/// Credentials for one request: the headers plus what the classifier needs to know about
/// them. `description` never shows a header value.
public struct Authorization: Sendable, Hashable, CustomStringConvertible {
    /// Header fields to add. Their values are secrets.
    public var headers: HTTPHeaders
    /// `nil` when no OpenTodo token is sent; otherwise whether this token was accepted
    /// before (decides `unauthorized` vs. `expired`).
    public var token: CredentialHistory?
    /// `nil` when no Cloudflare Access credential is sent; otherwise whether it got
    /// through Access before (decides `accessGate` vs. `accessExpired`).
    public var access: CredentialHistory?

    public init(headers: HTTPHeaders = [:], token: CredentialHistory? = nil, access: CredentialHistory? = nil) {
        self.headers = headers
        self.token = token
        self.access = access
    }

    /// No credentials.
    public static let none = Authorization()

    /// Both sets of headers; the history of the right-hand side wins where both have one.
    public static func + (lhs: Authorization, rhs: Authorization) -> Authorization {
        var headers = lhs.headers
        for field in rhs.headers { headers[field.name] = field.value }
        return Authorization(headers: headers, token: rhs.token ?? lhs.token, access: rhs.access ?? lhs.access)
    }

    public var description: String {
        "Authorization(headers: \(headers), token: \(token.map { "\($0)" } ?? "none"), "
            + "access: \(access.map { "\($0)" } ?? "none"))"
    }
}

/// Whether a credential has been accepted before.
public enum CredentialHistory: Sendable, Hashable {
    case neverAccepted
    case previouslyAccepted

    var wasAccepted: Bool { self == .previouslyAccepted }
}

/// The OpenTodo API token, sent as `Authorization: Bearer ot_…` (server-contract.md, "Auth").
public final class OpenTodoTokenAuth: AuthProvider {
    private let token: Secret
    private let accepted: Mutex<Bool>

    /// - Parameter previouslyAccepted: whether this token worked before, as stored with
    ///   it (WP-21). Updated in memory when a 2xx proves it works.
    public init(token: Secret, previouslyAccepted: Bool = false) {
        self.token = token
        self.accepted = Mutex(previouslyAccepted)
    }

    public func authorization() async throws -> Authorization {
        var headers = HTTPHeaders()
        headers["Authorization"] = "Bearer \(token.exposedValue)"
        return Authorization(
            headers: headers, token: accepted.withLock { $0 } ? .previouslyAccepted : .neverAccepted)
    }

    public func record(_ event: AuthEvent) async {
        if event == .tokenAccepted { accepted.withLock { $0 = true } }
    }
}

/// How the app authenticates to Cloudflare Access (docs/cloudflare.md, "Connection modes").
public enum CloudflareAccessCredential: Sendable, Hashable, CustomStringConvertible {
    /// Modes A (tunnel only) and D (WARP): nothing extra.
    case none
    /// Mode B: the `CF_Authorization` JWT from the app's own login web view, sent as the
    /// `cf-access-token` header.
    case accessToken(Secret)
    /// Mode C: a service token the user entered, sent as `CF-Access-Client-Id` and
    /// `CF-Access-Client-Secret`. Never bundled in the app.
    case serviceToken(clientID: Secret, clientSecret: Secret)

    var headers: HTTPHeaders {
        var headers = HTTPHeaders()
        switch self {
        case .none:
            break
        case let .accessToken(token):
            headers["cf-access-token"] = token.exposedValue
        case let .serviceToken(clientID, clientSecret):
            headers["CF-Access-Client-Id"] = clientID.exposedValue
            headers["CF-Access-Client-Secret"] = clientSecret.exposedValue
        }
        return headers
    }

    public var description: String {
        switch self {
        case .none: "none"
        case .accessToken: "accessToken(<redacted>)"
        case .serviceToken: "serviceToken(<redacted>)"
        }
    }
}

/// The Cloudflare Access credential of the server profile.
public final class CloudflareAccessAuth: AuthProvider {
    private let credential: CloudflareAccessCredential
    private let accepted: Mutex<Bool>

    /// - Parameter previouslyAccepted: whether this credential got through Access before,
    ///   as stored with it (WP-21). Updated in memory when OpenTodo answers.
    public init(_ credential: CloudflareAccessCredential, previouslyAccepted: Bool = false) {
        self.credential = credential
        self.accepted = Mutex(previouslyAccepted)
    }

    public func authorization() async throws -> Authorization {
        if case .none = credential { return .none }
        return Authorization(
            headers: credential.headers,
            access: accepted.withLock { $0 } ? .previouslyAccepted : .neverAccepted)
    }

    public func record(_ event: AuthEvent) async {
        if event == .accessCredentialAccepted { accepted.withLock { $0 = true } }
    }
}

/// Several providers combined; every request carries the credentials of all of them.
public struct ComposedAuth: AuthProvider {
    public let providers: [any AuthProvider]

    public init(_ providers: [any AuthProvider]) { self.providers = providers }

    public init(_ providers: any AuthProvider...) { self.providers = providers }

    public func authorization() async throws -> Authorization {
        var result = Authorization.none
        for provider in providers { result = result + (try await provider.authorization()) }
        return result
    }

    public func record(_ event: AuthEvent) async {
        for provider in providers { await provider.record(event) }
    }
}

/// No credentials at all (for example the sign-in probe before anything is known).
public struct NoAuth: AuthProvider {
    public init() {}
    public func authorization() async throws -> Authorization { .none }
}

/// Wraps a provider and reports every ``AuthEvent`` to `onEvent` after the wrapped
/// provider has seen it. WP-21 uses it to persist "accepted" next to the stored
/// credential, so that after a relaunch a rejection is still told apart from a first-time
/// failure (`accessExpired` vs. `accessGate`, `expired` vs. `unauthorized`).
public struct RecordingAuth: AuthProvider {
    public let wrapped: any AuthProvider
    private let onEvent: @Sendable (AuthEvent) async -> Void

    public init(_ wrapped: any AuthProvider, onEvent: @escaping @Sendable (AuthEvent) async -> Void) {
        self.wrapped = wrapped
        self.onEvent = onEvent
    }

    public func authorization() async throws -> Authorization {
        try await wrapped.authorization()
    }

    public func record(_ event: AuthEvent) async {
        await wrapped.record(event)
        await onEvent(event)
    }
}
