import Foundation

/// A stable OpenTodo error code (`error.code` in the error envelope). An open set: new
/// codes may appear in 1.x, so unknown codes are kept as they are and handled by status
/// (server-contract.md, section 7).
public struct OpenTodoErrorCode: RawRepresentable, Sendable, Hashable, Codable, ExpressibleByStringLiteral,
    CustomStringConvertible
{
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }

    public var description: String { rawValue }

    public static let unauthorized: Self = "unauthorized"
    public static let insufficientScope: Self = "insufficient_scope"
    public static let tokenRestricted: Self = "token_restricted"
    public static let forbidden: Self = "forbidden"
    public static let sessionRequired: Self = "session_required"
    public static let notFound: Self = "not_found"
    public static let idempotencyConflict: Self = "idempotency_conflict"
    public static let bodyChanged: Self = "body_changed"
    public static let noteAhead: Self = "note_ahead"
    public static let seriesDateTaken: Self = "series_date_taken"
    /// 400 from an occurrence action (issue #221): the date is not the series' current or
    /// a later occurrence, or the rule repeats after completion.
    public static let notAnOccurrence: Self = "not_an_occurrence"
    /// 400 from an occurrence action: the task has no rule, or is completed or deleted.
    public static let notRecurring: Self = "not_recurring"
    public static let tooLarge: Self = "too_large"
    public static let rateLimited: Self = "rate_limited"
    public static let accountLocked: Self = "account_locked"
    public static let demoLimit: Self = "demo_limit"
    public static let busy: Self = "busy"
    public static let `internal`: Self = "internal"
    public static let invalidInput: Self = "invalid_input"
    public static let invalidOp: Self = "invalid_op"
    public static let badRequest: Self = "bad_request"
    public static let scopeChange: Self = "scope_change"
    public static let methodNotAllowed: Self = "method_not_allowed"
}

/// OpenTodo's error envelope: `{"error":{"code":"…","message":"…","field":"…"?}}`.
struct OpenTodoErrorEnvelope: Decodable, Sendable {
    struct Body: Decodable, Sendable {
        var code: OpenTodoErrorCode
        var message: String?
        var field: String?
    }

    var error: Body

    /// The envelope, if `response` is JSON and decodes as one. This, not `cf-ray` or
    /// `server: cloudflare`, is what tells an OpenTodo answer from a Cloudflare one
    /// (docs/cloudflare.md, "Detection signals").
    static func decode(from response: HTTPResponse) -> OpenTodoErrorEnvelope? {
        guard response.isJSON, !response.body.isEmpty,
            let envelope = try? JSONDecoder().decode(OpenTodoErrorEnvelope.self, from: response.body),
            !envelope.error.code.rawValue.isEmpty
        else { return nil }
        return envelope
    }
}

/// OpenTodo understood the request and refused it with a 4xx JSON error that is not part
/// of the connection-level ``AppError`` taxonomy: `invalid_input` (400), `forbidden`,
/// `insufficient_scope`, `token_restricted` (403), `not_found` (404), `idempotency_conflict`,
/// `body_changed`, `note_ahead` (409), `too_large` (413) and any unknown code.
///
/// These are answers about one request (the sync engine or the caller decides what to do:
/// a 404 after a retried delete is fine, a 409 `body_changed` needs the conflict view), not
/// connection states, so they are thrown as this type instead of an `AppError`.
///
/// `message` is OpenTodo's English text; never branch on it and do not show it as is.
/// `description` omits it, because it can echo submitted values.
public struct OpenTodoRefusal: Error, Sendable, Hashable, CustomStringConvertible {
    public var statusCode: Int
    public var code: OpenTodoErrorCode
    public var message: String?
    /// The offending field for some validation errors.
    public var field: String?

    public init(statusCode: Int, code: OpenTodoErrorCode, message: String? = nil, field: String? = nil) {
        self.statusCode = statusCode
        self.code = code
        self.message = message
        self.field = field
    }

    /// The token is valid but cannot do this (`insufficient_scope`, `token_restricted`):
    /// the user needs a Full token for all workspaces (server-contract.md, "Scopes").
    public var isScopeProblem: Bool { code == .insufficientScope || code == .tokenRestricted }

    public var description: String {
        "OpenTodoRefusal(\(statusCode) \(code)\(field.map { ", field: \($0)" } ?? ""))"
    }
}
