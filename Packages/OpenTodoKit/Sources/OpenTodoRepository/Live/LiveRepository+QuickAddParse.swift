import Foundation
import OpenTodoAPI
import OpenTodoModel

/// Sends Quick Add's parse requests to the server (issue #313): ``OpenTodoClient``.
protocol QuickAddParseTransport: Sendable {
    /// - Throws: `AppError`, `OpenTodoRefusal`, `CancellationError`.
    func parseQuickAdd(_ line: String, today: CalendarDay, now: WallTime) async throws -> QuickAddParseAnswer
}

extension OpenTodoClient: QuickAddParseTransport {}

/// The account's budget of quick-add parse requests (issue #313): the route refuses "more
/// than 60 requests a minute per account" with `429 rate_limited` (upstream
/// openspec/specs/http-api/spec.md v1.15.0, "Quick-add parse route"; internal/httpapi/
/// quickadd.go, `parsesPerMinute`), and sends no `Retry-After` (server-contract.md §7).
///
/// One per ``LiveRepository``, so every window and the Mac's Quick Entry panel of one
/// account share it. It admits at most ``limit`` requests in any ``window``: a sliding
/// window, never more than the server's fixed one allows. After the server refused one
/// anyway (other clients of the account count too), nothing is sent until its
/// `Retry-After`, or a whole window without one, has passed.
actor QuickAddParseLimiter {
    /// Requests per ``window`` (upstream `parsesPerMinute`).
    static let limit = 60
    /// The window the limit counts in.
    static let window: TimeInterval = 60

    private var sent: [Date] = []
    private var pausedUntil: Date?

    /// Counts a request at `now` when the budget allows one.
    /// - Returns: `nil` when the request may go; otherwise the seconds until one may.
    func admit(at now: Date) -> TimeInterval? {
        if let pausedUntil, now < pausedUntil { return pausedUntil.timeIntervalSince(now) }
        pausedUntil = nil
        sent.removeAll { now.timeIntervalSince($0) >= Self.window }
        if sent.count >= Self.limit, let oldest = sent.first {
            return Self.window - now.timeIntervalSince(oldest)
        }
        sent.append(now)
        return nil
    }

    /// The server refused a request at `now` with `429`: wait `retryAfter`, else a window.
    func refused(at now: Date, retryAfter: TimeInterval?) {
        let wait = max(retryAfter ?? Self.window, 1)
        let until = now.addingTimeInterval(wait)
        pausedUntil = max(pausedUntil ?? until, until)
    }
}

/// Counts use a closed vocabulary so a server response or typed line can never reach diagnostics.
public enum QuickAddParseFailure: String, CaseIterable, Sendable {
    case offline
    case accessGate = "Access gate"
    case rateLimited = "rate-limited"
    case decode
    case server = "server error"

    init(_ error: any Error) {
        switch error as? AppError {
        case .offline: self = .offline
        case .accessGate, .accessExpired, .accessDenied, .challenge: self = .accessGate
        case .rateLimited: self = .rateLimited
        case .contract: self = .decode
        default: self = .server
        }
    }
}

extension LiveRepository {
    public nonisolated var supportsServerQuickAddParsing: Bool { quickAddParse != nil }

    /// Asks the server how it reads a Quick Add line (``OpenTodoClient/parseQuickAdd(_:today:now:)``),
    /// within the account's budget (``QuickAddParseLimiter``). An empty line and one over
    /// the route's 2,000 characters are not sent (`nil`).
    ///
    /// - Throws: ``AppError/rateLimited(retryAfter:)`` without sending while the budget is
    ///   spent or after the server's `429`; otherwise what the client throws. A failure
    ///   never changes anything stored.
    public func parseQuickAdd(_ line: String, today: CalendarDay, now: WallTime) async throws
        -> QuickAddParseAnswer?
    {
        guard let quickAddParse, !line.allSatisfy(\.isWhitespace),
            line.unicodeScalars.count <= OpenTodoClient.quickAddParseMaxLine
        else { return nil }
        if let wait = await quickAddParseLimiter.admit(at: clock.now()) {
            quickAddParseFailures[.rateLimited, default: 0] += 1
            throw AppError.rateLimited(retryAfter: wait)
        }
        do {
            return try await quickAddParse.parseQuickAdd(line, today: today, now: now)
        } catch {
            if let appError = error as? AppError, case let .rateLimited(retryAfter) = appError {
                await quickAddParseLimiter.refused(at: clock.now(), retryAfter: retryAfter)
            }
            if !(error is CancellationError) {
                quickAddParseFailures[QuickAddParseFailure(error), default: 0] += 1
            }
            throw error
        }
    }
}
