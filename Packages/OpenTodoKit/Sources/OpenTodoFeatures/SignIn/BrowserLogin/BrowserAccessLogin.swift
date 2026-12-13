import Foundation
import Observation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// How a system browser session ended.
public enum SystemBrowserEnd: Hashable, Sendable {
    /// The user closed it, or ``SystemBrowser/close()`` ended it.
    case closed
    /// It could not be shown (no window to show it from, another login already showing).
    case failed(AppError)
}

/// The system browser the login opens in. The app implements it with
/// `ASWebAuthenticationSession` (App/Shared/SignIn/SystemBrowserLogin.swift); the tests with
/// a fake, because a real browser can't be driven.
public protocol SystemBrowser: Sendable {
    /// Shows `url` and returns when that browser session ends.
    ///
    /// - Parameter privateSession: `prefersEphemeralWebBrowserSession`. `false` shares the
    ///   browser's cookies (owner decision Q4, the normal login); `true` only for "Sign in
    ///   with another account", where the shared session would log the same identity in again.
    @MainActor func open(_ url: URL, privateSession: Bool) async -> SystemBrowserEnd

    /// Ends the session ``open(_:privateSession:)`` started, if it is still showing.
    @MainActor func close()
}

/// The Cloudflare Access login in the system browser ("mode T", issue #115): an
/// ``AccessLoginPresenter`` like the app's web view, which returns the same kind of
/// application token, so the sign-in, `/me`, the Keychain, expiry and sign-out stay as they
/// are (docs/cloudflare.md › Mode B in the app; docs/architecture.md › Sign-in).
///
/// One login:
/// 1. **Preparing:** asks the configured server for its Access application
///    (``AccessHandover/application(from:server:)``). No credential is sent.
/// 2. **Waiting:** makes a fresh ``EphemeralKeyPair``, opens the login page in the system
///    browser and long-polls Cloudflare's relay with the public key until the sealed token
///    arrives, then ends the browser session itself. Polling pauses at least
///    ``Timing/minimumPollInterval`` between answers, so a relay that answers at once is not
///    asked in a tight loop.
/// 3. **Finishing:** when the user closes the browser first, the relay gets
///    ``Timing/afterBrowserClosed`` more seconds (the token may be on its way); then the
///    login ends as cancelled.
///
/// Outcomes, in the existing error taxonomy (docs/architecture.md › Error taxonomy):
/// - the application token → `.token` (the global session token is dropped, see
///   ``AccessHandover/openToken(body:senderPublicKey:keyPair:)``);
/// - Cancel, or the browser closed without a token → `.cancelled`;
/// - no token after ``Timing/total`` (10 minutes, `cloudflared`'s 10 polls of 60 s) →
///   `timeout`; Access denying the identity shows only in the browser, so it ends here too;
/// - the server's answer to step 1 → its own classification (`offline`, `tunnelUnavailable`,
///   `challenge`, …), or `contract` when the server has no Access application the handover
///   can use;
/// - the relay failing ``Timing/failuresInARow`` times in a row → `offline` (transport) or
///   `server` (a 5xx); an answer that does not open or decode → `contract`.
///
/// **Reload hint** (issue #419): on a server with upstream OpenTodo #2813 the web app's
/// service worker answers the Access approval route with the app shell, so the browser
/// page hangs until it is reloaded, before and after approving. When a login has waited
/// ``Timing/reloadHintAfter`` for its token, ``showsReloadHint`` turns on and the waiting
/// screen says to reload the page (or to use the one-time code in the app instead).
/// Nothing about the login itself changes: no other request, redirect or credential.
///
/// Only one login runs at a time; a new one cancels the previous one.
@Observable
@MainActor
public final class BrowserAccessLogin {
    /// Where the login in progress is.
    public enum Phase: Hashable, Sendable {
        /// No login.
        case idle
        /// Asking the server which Access application protects it.
        case preparing
        /// The browser shows the login; the app waits for the token.
        case waiting
        /// The browser was closed without a token: a last few seconds for the relay.
        case finishing
    }

    /// Time limits, in seconds.
    public struct Timing: Hashable, Sendable {
        /// The whole wait for the token.
        public var total: TimeInterval
        /// The shortest time between two polls of the relay.
        public var minimumPollInterval: TimeInterval
        /// The wait after a failed poll.
        public var retryDelay: TimeInterval
        /// How long the relay may still deliver after the user closed the browser.
        public var afterBrowserClosed: TimeInterval
        /// Failed polls in a row (5xx or a lost connection) that end the login.
        public var failuresInARow: Int
        /// How long a login waits for its token before the reload hint shows (issue #419,
        /// owner decision: 20 seconds).
        public var reloadHintAfter: TimeInterval

        public init(
            total: TimeInterval = 600, minimumPollInterval: TimeInterval = 2, retryDelay: TimeInterval = 3,
            afterBrowserClosed: TimeInterval = 5, failuresInARow: Int = 3, reloadHintAfter: TimeInterval = 20
        ) {
            self.total = total
            self.minimumPollInterval = minimumPollInterval
            self.retryDelay = retryDelay
            self.afterBrowserClosed = afterBrowserClosed
            self.failuresInARow = failuresInARow
            self.reloadHintAfter = reloadHintAfter
        }
    }

    /// Where the login in progress is.
    public private(set) var phase: Phase = .idle
    /// The server of the login in progress.
    public private(set) var server: ServerAddress?
    /// `true` once the login in progress has waited ``Timing/reloadHintAfter`` for its
    /// token: the waiting screen then says to reload the browser page (issue #419).
    /// `false` again when the login ends.
    public private(set) var showsReloadHint = false

    /// Whether ``openAgain()`` can show the login page again (a login is waiting for its token).
    public var canOpenAgain: Bool { current?.url != nil && (phase == .waiting || phase == .finishing) }

    private let browser: any SystemBrowser
    private let transport: any HTTPTransport
    private let environment: ClientEnvironment
    private let timing: Timing
    private let requestsOrgToken: Bool
    private let hintSleep: @Sendable (TimeInterval) async throws -> Void
    @ObservationIgnored private var current: Login?

    /// - Parameters:
    ///   - browser: the system browser.
    ///   - transport: for the server's Access metadata and the relay; follows no redirect and
    ///     keeps no cookies (``URLSessionTransport``). Never paused: it carries no credential.
    ///   - requestsOrgToken: adds `send_org_token=true` to the login page, as `cloudflared`
    ///     does. Off (owner, Q2: try without it first); if the relay then never delivers,
    ///     turning it on still drops the global session token at once.
    ///   - reloadHintSleep: waits before the reload hint shows (tests pass one they
    ///     control); the environment's `sleep` by default.
    public init(
        browser: any SystemBrowser, transport: any HTTPTransport, environment: ClientEnvironment = .live,
        timing: Timing = Timing(), requestsOrgToken: Bool = false,
        reloadHintSleep: (@Sendable (TimeInterval) async throws -> Void)? = nil
    ) {
        hintSleep = reloadHintSleep ?? environment.sleep
        self.browser = browser
        self.transport = transport
        self.environment = environment
        self.timing = timing
        self.requestsOrgToken = requestsOrgToken
    }

    /// The ``AccessLoginPresenter`` the sign-in service and the account manager use.
    public nonisolated var presenter: any AccessLoginPresenter { Presenter(login: self) }

    // MARK: - Actions

    /// Runs one login for `server`.
    ///
    /// - Parameter freshSession: "Sign in with another account": the browser session is a
    ///   private one for this login only, so the identity the shared browser session remembers
    ///   is not logged in again. Nothing of the browser's is read or deleted either way.
    public func logIn(at server: ServerAddress, freshSession: Bool) async -> AccessLoginWebResult {
        guard !server.usesHTTP else { return .failed(.contract()) }
        cancel()
        showsReloadHint = false
        let (events, sink) = AsyncStream<Event>.makeStream()
        let login = Login(sink: sink, privateSession: freshSession)
        current = login
        self.server = server
        phase = .preparing
        let result = await run(login, at: server, events: events)
        login.relay?.cancel()
        login.hint?.cancel()
        sink.finish()
        if current === login {
            current = nil
            phase = .idle
            self.server = nil
            showsReloadHint = false
        }
        return result
    }

    /// Ends the login in progress as cancelled and closes the browser.
    public func cancel() {
        guard let login = current else { return }
        login.cancelled = true
        login.discovery?.cancel()
        login.sink.yield(.cancelled)
    }

    /// Shows the login page again in a new browser session (the Mac's "Open Again", after the
    /// browser window was closed or lost). Same key pair, same relay wait.
    public func openAgain() {
        guard let login = current, canOpenAgain else { return }
        if login.browserOpen { browser.close() }
        phase = .waiting
        openBrowser(login)
    }

    // MARK: - The login

    private enum Event: Sendable {
        case relay(RelayResult)
        case browserEnded(SystemBrowserEnd, generation: Int)
        case graceOver(generation: Int)
        case cancelled
    }

    enum RelayResult: Hashable, Sendable {
        case token(Secret)
        case failed(AppError)
    }

    /// One login's state; only touched on the main actor.
    private final class Login {
        let sink: AsyncStream<Event>.Continuation
        let privateSession: Bool
        var url: URL?
        var discovery: Task<Result<AccessHandover.Application, AppError>, Never>?
        var relay: Task<Void, Never>?
        var hint: Task<Void, Never>?
        var browserGeneration = 0
        var browserOpen = false
        var cancelled = false

        init(sink: AsyncStream<Event>.Continuation, privateSession: Bool) {
            self.sink = sink
            self.privateSession = privateSession
        }
    }

    private func run(_ login: Login, at server: ServerAddress, events: AsyncStream<Event>) async -> AccessLoginWebResult {
        let discovery = Task { [transport] () -> Result<AccessHandover.Application, AppError> in
            do throws(AppError) {
                return .success(try await Self.application(of: server, transport: transport))
            } catch {
                return .failure(error)
            }
        }
        login.discovery = discovery
        let application: AccessHandover.Application
        switch await discovery.value {
        case let .success(found): application = found
        case let .failure(error): return login.cancelled ? .cancelled : .failed(error)
        }
        guard !login.cancelled else { return .cancelled }
        let keyPair = EphemeralKeyPair()
        guard
            let url = AccessHandover.loginURL(
                server: server, application: application, publicKey: keyPair.publicKeyBase64URL,
                requestsOrgToken: requestsOrgToken),
            let poll = AccessHandover.pollRequest(publicKey: keyPair.publicKeyBase64URL, application: application)
        else { return .failed(.contract()) }
        login.url = url
        setPhase(.waiting, of: login)
        let sink = login.sink
        login.relay = Task.detached { [transport, environment, timing] in
            let result = await Self.waitForToken(
                poll: poll, keyPair: keyPair, transport: transport, environment: environment, timing: timing)
            sink.yield(.relay(result))
        }
        openBrowser(login)
        startReloadHint(for: login)

        for await event in events {
            switch event {
            case let .relay(.token(token)):
                closeBrowser(login)
                return .token(token)
            case let .relay(.failed(error)):
                closeBrowser(login)
                return login.cancelled ? .cancelled : .failed(error)
            case let .browserEnded(end, generation):
                guard generation == login.browserGeneration else { continue }
                login.browserOpen = false
                switch end {
                case let .failed(error):
                    return .failed(error)
                case .closed:
                    setPhase(.finishing, of: login)
                    let wait = timing.afterBrowserClosed
                    let sleep = environment.sleep
                    Task {
                        try? await sleep(wait)
                        sink.yield(.graceOver(generation: generation))
                    }
                }
            case let .graceOver(generation):
                // "Open Again" since then: the new browser session counts.
                guard generation == login.browserGeneration, !login.browserOpen else { continue }
                return .cancelled
            case .cancelled:
                closeBrowser(login)
                return .cancelled
            }
        }
        return .cancelled
    }

    private func openBrowser(_ login: Login) {
        guard let url = login.url else { return }
        login.browserGeneration += 1
        login.browserOpen = true
        let generation = login.browserGeneration
        let privateSession = login.privateSession
        let sink = login.sink
        let browser = browser
        Task { @MainActor in
            // The login may have ended (or opened the page again) before this task ran: then
            // the browser is not shown at all.
            guard login.browserOpen, login.browserGeneration == generation else { return }
            let end = await browser.open(url, privateSession: privateSession)
            sink.yield(.browserEnded(end, generation: generation))
        }
    }

    /// Turns ``showsReloadHint`` on when `login` still waits for its token after
    /// ``Timing/reloadHintAfter``.
    private func startReloadHint(for login: Login) {
        let delay = timing.reloadHintAfter
        let sleep = hintSleep
        login.hint = Task { @MainActor [weak self, weak login] in
            do {
                try await sleep(delay)
            } catch {
                return
            }
            guard let self, let login, !Task.isCancelled, self.current === login else { return }
            self.showsReloadHint = true
        }
    }

    private func closeBrowser(_ login: Login) {
        guard login.browserOpen else { return }
        login.browserOpen = false
        // The session's end still arrives, for this generation; the loop has returned by then.
        browser.close()
    }

    private func setPhase(_ phase: Phase, of login: Login) {
        guard current === login else { return }
        self.phase = phase
    }

    // MARK: - Network (off the main actor)

    /// Step 1: the server's Access application.
    nonisolated static func application(
        of server: ServerAddress, transport: any HTTPTransport
    ) async throws(AppError) -> AccessHandover.Application {
        let response: HTTPResponse
        do {
            response = try await transport.send(AccessHandover.metadataRequest(for: server))
        } catch {
            throw ResponseClassifier.classify(transportError: error) ?? .offline
        }
        return try AccessHandover.application(from: response, server: server)
    }

    /// Steps 3 and 4: polls the relay until the sealed token arrives, the time is up, or the
    /// relay keeps failing; returns the application token alone.
    nonisolated static func waitForToken(
        poll: HTTPRequest, keyPair: EphemeralKeyPair, transport: any HTTPTransport, environment: ClientEnvironment,
        timing: Timing
    ) async -> RelayResult {
        let deadline = environment.now().addingTimeInterval(timing.total)
        var failures = 0
        var lastFailure: AppError = .offline
        while !Task.isCancelled {
            let started = environment.now()
            guard started < deadline else { return .failed(.timeout()) }
            do {
                let response = try await transport.send(poll)
                switch AccessHandover.interpret(response) {
                case .waiting:
                    failures = 0
                case let .delivered(body, senderPublicKey):
                    do {
                        return .token(
                            try AccessHandover.openToken(body: body, senderPublicKey: senderPublicKey, keyPair: keyPair))
                    } catch {
                        return .failed(error)
                    }
                case let .relayError(statusCode):
                    failures += 1
                    lastFailure = .server(statusCode: statusCode)
                }
            } catch {
                switch ResponseClassifier.classify(transportError: error) {
                case nil:
                    return .failed(.timeout())  // Cancelled: the login has already ended.
                case .timeout?:
                    failures = 0  // A long poll that ran out: ask again.
                case let failure?:
                    failures += 1
                    lastFailure = failure
                }
            }
            if failures >= timing.failuresInARow { return .failed(lastFailure) }
            let elapsed = environment.now().timeIntervalSince(started)
            let pause = failures > 0 ? timing.retryDelay : timing.minimumPollInterval - elapsed
            if pause > 0 {
                do {
                    try await environment.sleep(pause)
                } catch {
                    return .failed(.timeout())
                }
            }
        }
        return .failed(.timeout())
    }

    /// Lets non-isolated callers (the sign-in service, the account manager) run the login.
    private struct Presenter: AccessLoginPresenter {
        let login: BrowserAccessLogin

        func logIn(at server: ServerAddress, freshSession: Bool) async -> AccessLoginWebResult {
            await login.logIn(at: server, freshSession: freshSession)
        }

        /// Nothing to discard: the shared browser session is the browser's, not the app's
        /// (owner, Q4), and the app keeps nothing of a login but the token in the Keychain.
        func discardSession(for server: ServerAddress) async {}
    }
}
