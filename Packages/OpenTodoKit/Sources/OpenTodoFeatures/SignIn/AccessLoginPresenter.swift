import Foundation
import OpenTodoModel

/// How the Access login in the web view ended.
public enum AccessLoginWebResult: Hashable, Sendable {
    /// The login set the configured host's `CF_Authorization` cookie in the web view's own
    /// data store; this is its value.
    case token(Secret)
    /// The user closed the login.
    case cancelled
    /// The web view could not load the login (offline, TLS failure, …).
    case failed(AppError)
    /// The user chose to go on in the system browser: the login had left the server's and
    /// Cloudflare's pages for an identity provider's, whose passkey the web view can't use
    /// (docs/cloudflare.md, "Any identity provider"). The web view's login has ended.
    case continueInBrowser
}

/// Shows the Cloudflare Access login (mode B) and hands back the Access token.
///
/// The app implements it with a `WKWebView` whose data store is **non-persistent** and
/// belongs to one server profile (App/Shared/SignIn/AccessLoginWebView.swift). It loads the
/// server address, lets the user log in through Access and their identity provider, and
/// watches only that data store's cookies for `CF_Authorization` on the configured host
/// (``AccessLoginCookie``). It never reads Safari or any shared cookie store, and injects
/// no credential into the web view.
public protocol AccessLoginPresenter: Sendable {
    /// Runs the login for `server`. With `freshSession`, the server profile's web data is
    /// discarded first, so another identity can log in ("Sign in with another account").
    func logIn(at server: ServerAddress, freshSession: Bool) async -> AccessLoginWebResult

    /// Discards everything the login web view stored for `server` (sign-out).
    func discardSession(for server: ServerAddress) async
}

/// An ``AccessLoginPresenter`` whose login never waits forever: when the wrapped login has
/// not ended after `limit` seconds, it is ended (`cancel`) and the login fails with
/// `timeout`, which the sign-in screens show with Retry.
///
/// The login in the app's web view ends only when its sheet reports something: a token, a
/// failed page load, or the user closing it. A sheet that never reports (it could not be
/// shown, or its page never reaches the configured host) would leave "Waiting for
/// Cloudflare sign-in…" spinning with nothing to do about it. The limit is that of the
/// login in the system browser (``BrowserAccessLogin/Timing/total``, 10 minutes), which
/// bounds itself.
public struct TimeLimitedAccessLogin: AccessLoginPresenter {
    /// The longest one login may take, in seconds.
    public static let defaultLimit: TimeInterval = 600

    private let wrapped: any AccessLoginPresenter
    private let limit: TimeInterval
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private let cancel: @Sendable () async -> Void

    /// - Parameters:
    ///   - wrapped: the login to bound.
    ///   - limit: seconds until the login is ended.
    ///   - sleep: waits that long (tests control it); throws when cancelled.
    ///   - cancel: ends the wrapped login in progress, so that its `logIn` returns (the app
    ///     closes the login sheet).
    public init(
        _ wrapped: any AccessLoginPresenter, limit: TimeInterval = TimeLimitedAccessLogin.defaultLimit,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
            try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
        },
        cancel: @escaping @Sendable () async -> Void
    ) {
        self.wrapped = wrapped
        self.limit = limit
        self.sleep = sleep
        self.cancel = cancel
    }

    private enum Outcome: Sendable {
        case ended(AccessLoginWebResult)
        case timeIsUp
        case timerStopped
    }

    public func logIn(at server: ServerAddress, freshSession: Bool) async -> AccessLoginWebResult {
        let (wrapped, limit, sleep, cancel) = (wrapped, limit, sleep, cancel)
        return await withTaskGroup(of: Outcome.self) { group in
            group.addTask { .ended(await wrapped.logIn(at: server, freshSession: freshSession)) }
            group.addTask {
                do {
                    try await sleep(limit)
                } catch {
                    return .timerStopped
                }
                return .timeIsUp
            }
            var timedOut = false
            for await outcome in group {
                switch outcome {
                case let .ended(result):
                    group.cancelAll()
                    // A token that arrived in the last moment still counts.
                    if timedOut, case .token = result { return result }
                    return timedOut ? .failed(.timeout()) : result
                case .timeIsUp:
                    timedOut = true
                    await cancel()
                case .timerStopped:
                    break
                }
            }
            return .cancelled
        }
    }

    public func discardSession(for server: ServerAddress) async {
        await wrapped.discardSession(for: server)
    }
}
