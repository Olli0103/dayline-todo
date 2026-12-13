import Foundation
import OpenTodoAPI
import OpenTodoModel
import Synchronization
import Testing
@testable import OpenTodoCredentials
@testable import OpenTodoFeatures

/// The system-browser Access login (issue #115, mode T) over a fake browser and a fake
/// relay: what is sent where, when the browser opens and closes, and every way a login ends.
@MainActor
@Suite("BrowserAccessLogin")
struct BrowserAccessLoginTests {
    // MARK: Happy path

    @Test("Metadata, browser, relay: the application token arrives and the browser closes")
    func happyPath() async throws {
        let fixture = Fixture()
        let token = accessJWT(exp: 1_765_086_400)
        fixture.transport.queueRelay(.success(.init(statusCode: 404)), .success(.init(statusCode: 404)))
        let login = Task { await fixture.login.logIn(at: liveServer, freshSession: false) }
        try await waitUntil { fixture.browser.isShowing }
        #expect(fixture.login.phase == .waiting)
        #expect(fixture.login.server == liveServer)
        #expect(fixture.login.canOpenAgain)

        let opened = try #require(fixture.browser.opened.first)
        #expect(!opened.privateSession)
        let page = try #require(URLComponents(url: opened.url, resolvingAgainstBaseURL: false))
        #expect(page.host == liveHost)
        #expect(page.path == "/cdn-cgi/access/cli")
        let key = try #require(page.queryItems?.first { $0.name == "token" }?.value)
        #expect(page.queryItems?.first { $0.name == "aud" }?.value == Fixture.audience)

        fixture.transport.queueRelay(.success(fixture.sealed(#"{"app_token":"\#(token)","org_token":"x.y.z"}"#, to: key)))
        #expect(await login.value == .token(Secret(token)))
        #expect(fixture.browser.closeCount == 1)
        #expect(!fixture.browser.isShowing)
        #expect(fixture.login.phase == .idle)
        #expect(fixture.login.server == nil)

        // Only the metadata HEAD went to the server, only polls to the relay; no credential anywhere.
        let requests = fixture.transport.requests
        #expect(requests.first?.method == .head)
        #expect(requests.first?.url == liveServer.url)
        let polls = requests.dropFirst()
        #expect(polls.count == 3)
        #expect(polls.allSatisfy { $0.url.absoluteString == "https://login.cloudflareaccess.org/transfer/\(key)" })
        for request in requests {
            for name in ["cf-access-token", "authorization", "cookie", "cf-access-client-id", "cf-access-client-secret"] {
                #expect(request.headers[name] == nil)
            }
        }
    }

    // MARK: Reload hint (issue #419)

    @Test("After 20 seconds without a result the reload hint shows; it goes when the login ends")
    func reloadHint() async throws {
        let timer = HintTimer()
        let fixture = Fixture(reloadHintSleep: { try await timer.sleep($0) })
        #expect(!fixture.login.showsReloadHint)
        let login = Task { await fixture.login.logIn(at: liveServer, freshSession: false) }
        try await waitUntil { fixture.browser.isShowing }
        try await waitUntil { timer.asked == [20] }
        #expect(!fixture.login.showsReloadHint, "Not before the 20 seconds are over")
        let requests = fixture.transport.requests.count

        timer.fire()
        try await waitUntil { fixture.login.showsReloadHint }
        #expect(fixture.login.phase == .waiting, "The login goes on as before")
        #expect(fixture.browser.opened.count == 1, "The hint opens nothing")
        #expect(fixture.transport.requests.count >= requests)

        // The token arrives after the reload: the login ends as always and the hint goes.
        let key = try fixture.publicKey()
        let token = accessJWT(exp: 1_765_086_400)
        fixture.transport.queueRelay(.success(fixture.sealed(#"{"app_token":"\#(token)"}"#, to: key)))
        #expect(await login.value == .token(Secret(token)))
        #expect(!fixture.login.showsReloadHint)
    }

    @Test("A login that ends within 20 seconds never shows the hint, and the next login starts without it")
    func reloadHintNotShown() async throws {
        let timer = HintTimer()
        let fixture = Fixture(reloadHintSleep: { try await timer.sleep($0) })
        let first = Task { await fixture.login.logIn(at: liveServer, freshSession: false) }
        try await waitUntil { timer.asked == [20] }
        fixture.login.cancel()
        #expect(await first.value == .cancelled)
        // The timer of the login that ended is cancelled; firing it late changes nothing.
        timer.fire()
        await Task.yield()
        #expect(!fixture.login.showsReloadHint)

        let second = Task { await fixture.login.logIn(at: liveServer, freshSession: false) }
        try await waitUntil { timer.asked == [20, 20] }
        timer.fire()
        try await waitUntil { fixture.login.showsReloadHint }
        fixture.login.cancel()
        #expect(await second.value == .cancelled)
        #expect(!fixture.login.showsReloadHint)
    }

    @Test("The hint's delay is the timing's: 20 seconds by default")
    func reloadHintDelay() {
        #expect(BrowserAccessLogin.Timing().reloadHintAfter == 20)
    }

    @Test("Each login makes a new key pair")
    func freshKeys() async throws {
        let fixture = Fixture()
        var keys: [String] = []
        for _ in 0..<2 {
            let login = Task { await fixture.login.logIn(at: liveServer, freshSession: false) }
            try await waitUntil { fixture.browser.isShowing }
            let url = try #require(fixture.browser.opened.last?.url)
            let key = try #require(
                URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "token" }?.value)
            keys.append(key)
            fixture.transport.queueRelay(.success(fixture.sealed(accessJWT(exp: 1), to: key)))
            _ = await login.value
        }
        #expect(keys.count == 2 && keys[0] != keys[1])
    }

    @Test("Sign in with another account: a private browser session for this login")
    func freshSession() async throws {
        let fixture = Fixture()
        let login = Task { await fixture.login.logIn(at: liveServer, freshSession: true) }
        try await waitUntil { fixture.browser.isShowing }
        #expect(fixture.browser.opened.first?.privateSession == true)
        fixture.login.cancel()
        #expect(await login.value == .cancelled)
    }

    // MARK: Ending without a token

    @Test("Cancel ends the login and closes the browser")
    func cancel() async throws {
        let fixture = Fixture()
        let login = Task { await fixture.login.logIn(at: liveServer, freshSession: false) }
        try await waitUntil { fixture.browser.isShowing }
        fixture.login.cancel()
        #expect(await login.value == .cancelled)
        #expect(fixture.browser.closeCount == 1)
        #expect(fixture.login.phase == .idle)
    }

    @Test("Closing the browser gives the relay a few seconds, then the login is cancelled")
    func browserClosed() async throws {
        let fixture = Fixture()
        let login = Task { await fixture.login.logIn(at: liveServer, freshSession: false) }
        try await waitUntil { fixture.browser.isShowing }
        fixture.browser.userCloses()
        #expect(await login.value == .cancelled)
        #expect(fixture.browser.closeCount == 0)
        #expect(fixture.clock.slept.contains(5))
    }

    @Test("A token that arrives right after the browser closed still counts")
    func tokenAfterClose() async throws {
        let fixture = Fixture(timing: .init(afterBrowserClosed: 3600))
        let login = Task { await fixture.login.logIn(at: liveServer, freshSession: false) }
        try await waitUntil { fixture.browser.isShowing }
        let key = try fixture.publicKey()
        fixture.browser.userCloses()
        try await waitUntil { fixture.login.phase == .finishing }
        #expect(fixture.login.canOpenAgain)
        fixture.transport.queueRelay(.success(fixture.sealed(accessJWT(exp: 2), to: key)))
        #expect(await login.value == .token(Secret(accessJWT(exp: 2))))
    }

    @Test("Open Again shows the same page in a new browser session and keeps waiting")
    func openAgain() async throws {
        let fixture = Fixture(timing: .init(afterBrowserClosed: 3600))
        let login = Task { await fixture.login.logIn(at: liveServer, freshSession: false) }
        try await waitUntil { fixture.browser.isShowing }
        let key = try fixture.publicKey()
        fixture.browser.userCloses()
        try await waitUntil { fixture.login.phase == .finishing }
        fixture.login.openAgain()
        try await waitUntil { fixture.browser.isShowing }
        #expect(fixture.login.phase == .waiting)
        #expect(fixture.browser.opened.count == 2)
        #expect(fixture.browser.opened[0].url == fixture.browser.opened[1].url)
        fixture.transport.queueRelay(.success(fixture.sealed(accessJWT(exp: 3), to: key)))
        #expect(await login.value == .token(Secret(accessJWT(exp: 3))))
        #expect(fixture.browser.closeCount == 1)
    }

    @Test("No token within the time limit is a timeout")
    func timeout() async throws {
        let fixture = Fixture(timing: .init(total: 30, minimumPollInterval: 2))
        fixture.transport.relayFallback = .success(.init(statusCode: 404))
        let result = await fixture.login.logIn(at: liveServer, freshSession: false)
        #expect(result == .failed(.timeout()))
        #expect(fixture.browser.closeCount == 1)
        // Polled about every 2 s, never in a tight loop.
        let polls = fixture.transport.requests.filter { $0.method == .get }.count
        #expect((14...16).contains(polls))
    }

    @Test("A long poll that runs out is asked again, not counted as a failure")
    func longPollTimeouts() async throws {
        let fixture = Fixture()
        fixture.transport.queueRelay(
            .failure(URLError(.timedOut)), .failure(URLError(.timedOut)), .failure(URLError(.timedOut)),
            .failure(URLError(.timedOut)))
        let login = Task { await fixture.login.logIn(at: liveServer, freshSession: false) }
        try await waitUntil { fixture.browser.isShowing }
        let key = try fixture.publicKey()
        fixture.transport.queueRelay(.success(fixture.sealed(accessJWT(exp: 4), to: key)))
        #expect(await login.value == .token(Secret(accessJWT(exp: 4))))
    }

    @Test(
        "The relay failing three times in a row ends the login with its error",
        arguments: [
            (Result<HTTPResponse, URLError>.success(.init(statusCode: 502)), AppError.server(statusCode: 502)),
            (.failure(URLError(.notConnectedToInternet)), .offline),
        ])
    func relayFails(answer: Result<HTTPResponse, URLError>, expected: AppError) async {
        let fixture = Fixture()
        fixture.transport.relayFallback = answer.mapError { $0 as any Error }
        #expect(await fixture.login.logIn(at: liveServer, freshSession: false) == .failed(expected))
        #expect(fixture.transport.requests.filter { $0.method == .get }.count == 3)
        #expect(fixture.clock.slept.filter { $0 == 3 }.count == 2)
    }

    @Test("Two failures, then an answer: the count starts again")
    func relayRecovers() async throws {
        let fixture = Fixture()
        fixture.transport.queueRelay(
            .success(.init(statusCode: 503)), .success(.init(statusCode: 503)), .success(.init(statusCode: 404)),
            .success(.init(statusCode: 503)), .success(.init(statusCode: 503)))
        let login = Task { await fixture.login.logIn(at: liveServer, freshSession: false) }
        try await waitUntil { fixture.browser.isShowing }
        let key = try fixture.publicKey()
        fixture.transport.queueRelay(.success(fixture.sealed(accessJWT(exp: 5), to: key)))
        #expect(await login.value == .token(Secret(accessJWT(exp: 5))))
    }

    @Test("An answer that doesn't open is a contract failure")
    func badAnswer() async throws {
        let fixture = Fixture()
        fixture.transport.queueRelay(
            .success(.init(statusCode: 200, headers: ["service-public-key": "x"], body: Data("bm9wZQ==".utf8))))
        #expect(await fixture.login.logIn(at: liveServer, freshSession: false) == .failed(.contract()))
    }

    @Test("A server without the metadata fails before the browser opens")
    func noApplication() async {
        let fixture = Fixture(metadata: .success(.init(statusCode: 200, headers: ["content-type": "text/html"])))
        #expect(await fixture.login.logIn(at: liveServer, freshSession: false) == .failed(.contract()))
        #expect(fixture.browser.opened.isEmpty)
        #expect(fixture.transport.requests.count == 1)
    }

    @Test("Offline before the login: offline, and the browser never opens")
    func offline() async {
        let fixture = Fixture(metadata: .failure(URLError(.notConnectedToInternet)))
        #expect(await fixture.login.logIn(at: liveServer, freshSession: false) == .failed(.offline))
        #expect(fixture.browser.opened.isEmpty)
    }

    @Test("A browser that can't be shown fails the login")
    func browserFails() async {
        let fixture = Fixture()
        fixture.browser.failure = .contract()
        #expect(await fixture.login.logIn(at: liveServer, freshSession: false) == .failed(.contract()))
    }

    @Test("A new login cancels the one in progress")
    func newLoginCancelsOld() async throws {
        let fixture = Fixture()
        let first = Task { await fixture.login.logIn(at: liveServer, freshSession: false) }
        try await waitUntil { fixture.browser.isShowing }
        let second = Task { await fixture.login.logIn(at: liveServer, freshSession: false) }
        #expect(await first.value == .cancelled)
        try await waitUntil { fixture.browser.opened.count == 2 && fixture.browser.isShowing }
        let key = try fixture.publicKey()
        fixture.transport.queueRelay(.success(fixture.sealed(accessJWT(exp: 6), to: key)))
        #expect(await second.value == .token(Secret(accessJWT(exp: 6))))
    }

    @Test("Through the presenter protocol, with nothing to discard")
    func presenter() async throws {
        let fixture = Fixture()
        let presenter = fixture.login.presenter
        let login = Task { await presenter.logIn(at: liveServer, freshSession: false) }
        try await waitUntil { fixture.browser.isShowing }
        let key = try fixture.publicKey()
        fixture.transport.queueRelay(.success(fixture.sealed(accessJWT(exp: 7), to: key)))
        #expect(await login.value == .token(Secret(accessJWT(exp: 7))))
        await presenter.discardSession(for: liveServer)
        #expect(fixture.transport.requests.count == 2)
    }
}

// MARK: - Fakes

/// One login's fakes.
@MainActor
struct Fixture {
    static let audience = "aud-0123456789abcdef"
    static let senderSecret = hexBytes("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a")

    let browser = FakeBrowser()
    let transport: HandoverTransport
    let clock = FakeClock()
    let login: BrowserAccessLogin

    init(
        metadata: Result<HTTPResponse, any Error> = .success(AccessHandoverTests.metadata(
            ["type": "match", "hostname": liveHost, "aud": audience])),
        timing: BrowserAccessLogin.Timing = .init(),
        reloadHintSleep: @escaping @Sendable (TimeInterval) async throws -> Void = { _ in
            // The reload hint (issue #419) never shows unless a test asks for it.
            try await Task.sleep(nanoseconds: 60_000_000_000)
        }
    ) {
        transport = HandoverTransport(metadata: metadata)
        login = BrowserAccessLogin(
            browser: browser, transport: transport, environment: clock.environment, timing: timing,
            reloadHintSleep: reloadHintSleep)
    }

    /// The public key of the page the browser shows last.
    func publicKey() throws -> String {
        let url = try #require(browser.opened.last?.url)
        return try #require(
            URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "token" }?.value)
    }

    /// The relay's answer: `plaintext` sealed to the base64url public key `key`.
    func sealed(_ plaintext: String, to key: String) -> HTTPResponse {
        let recipient = [UInt8](AccessHandover.base64URLDecode(key) ?? Data())
        let nonce = [UInt8](repeating: 7, count: 24)
        let box = try! NaClBox.seal(
            Array(plaintext.utf8), nonce: nonce, recipientPublicKey: recipient, secretKey: Self.senderSecret)
        return HTTPResponse(
            statusCode: 200,
            headers: ["service-public-key": EphemeralKeyPair(secretKey: Self.senderSecret).publicKeyBase64URL],
            body: Data(Data(nonce + box).base64EncodedString().utf8))
    }
}

/// The reload hint's clock: a wait ends when the test says so, or when it is cancelled.
final class HintTimer: Sendable {
    private let state = Mutex<(asked: [TimeInterval], waiting: [CheckedContinuation<Void, any Error>])>(([], []))

    /// The delays asked for so far.
    var asked: [TimeInterval] { state.withLock { $0.asked } }

    func sleep(_ seconds: TimeInterval) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                state.withLock {
                    $0.asked.append(seconds)
                    $0.waiting.append(continuation)
                }
            }
        } onCancel: {
            let waiting = state.withLock { state in
                defer { state.waiting = [] }
                return state.waiting
            }
            for continuation in waiting { continuation.resume(throwing: CancellationError()) }
        }
    }

    /// The time is over for every wait.
    func fire() {
        let waiting = state.withLock { state in
            defer { state.waiting = [] }
            return state.waiting
        }
        for continuation in waiting { continuation.resume() }
    }
}

/// A browser that shows nothing: the test closes it as the user would.
@MainActor
final class FakeBrowser: SystemBrowser {
    struct Opened: Equatable {
        let url: URL
        let privateSession: Bool
    }

    private(set) var opened: [Opened] = []
    private(set) var closeCount = 0
    var failure: AppError?
    private var pending: CheckedContinuation<SystemBrowserEnd, Never>?

    var isShowing: Bool { pending != nil }

    func open(_ url: URL, privateSession: Bool) async -> SystemBrowserEnd {
        opened.append(Opened(url: url, privateSession: privateSession))
        if let failure { return .failed(failure) }
        return await withCheckedContinuation { pending = $0 }
    }

    func close() {
        closeCount += 1
        end()
    }

    /// The user closes the browser window or sheet.
    func userCloses() { end() }

    private func end() {
        let waiting = pending
        pending = nil
        waiting?.resume(returning: .closed)
    }
}

/// A clock that moves only when something sleeps, and records the sleeps.
final class FakeClock: Sendable {
    private let state = Mutex<(now: Date, slept: [TimeInterval])>((now: testNow, slept: []))

    var slept: [TimeInterval] { state.withLock { $0.slept } }

    var environment: ClientEnvironment {
        ClientEnvironment(
            now: { [self] in state.withLock { $0.now } }, jitter: { 0.5 },
            sleep: { [self] seconds in
                // A long wait (the grace period in tests that need it open) really waits,
                // until the task is cancelled or the test is long over.
                if seconds >= 1000 { try await Task.sleep(nanoseconds: 60_000_000_000) }
                state.withLock {
                    $0.now = $0.now.addingTimeInterval(seconds)
                    $0.slept.append(seconds)
                }
                await Task.yield()
                try Task.checkCancellation()
            })
    }
}

/// The server's metadata answer, and a relay whose long poll waits until the test queues
/// an answer (or the poll is cancelled).
final class HandoverTransport: HTTPTransport {
    private struct State {
        var requests: [HTTPRequest] = []
        var queued: [Result<HTTPResponse, any Error>] = []
        var waiter: CheckedContinuation<Result<HTTPResponse, any Error>, Never>?
        var fallback: Result<HTTPResponse, any Error>?
    }

    private let metadata: Result<HTTPResponse, any Error>
    private let state = Mutex(State())

    init(metadata: Result<HTTPResponse, any Error>) {
        self.metadata = metadata
    }

    var requests: [HTTPRequest] { state.withLock { $0.requests } }

    /// What the relay answers whenever nothing is queued; `nil` makes it wait.
    var relayFallback: Result<HTTPResponse, any Error>? {
        get { state.withLock { $0.fallback } }
        set { state.withLock { $0.fallback = newValue } }
    }

    func queueRelay(_ answers: Result<HTTPResponse, any Error>...) {
        var answers = answers
        let waiter = state.withLock { state -> (CheckedContinuation<Result<HTTPResponse, any Error>, Never>, Result<HTTPResponse, any Error>)? in
            if let waiter = state.waiter, !answers.isEmpty {
                state.waiter = nil
                let first = answers.removeFirst()
                state.queued += answers
                return (waiter, first)
            }
            state.queued += answers
            return nil
        }
        if let (continuation, answer) = waiter { continuation.resume(returning: answer) }
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        state.withLock { $0.requests.append(request) }
        if request.method == .head { return try metadata.get() }
        let answer = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Result<HTTPResponse, any Error>, Never>) in
                let ready = state.withLock { state -> Result<HTTPResponse, any Error>? in
                    if !state.queued.isEmpty { return state.queued.removeFirst() }
                    if let fallback = state.fallback { return fallback }
                    if Task.isCancelled { return .failure(CancellationError()) }
                    state.waiter = continuation
                    return nil
                }
                if let ready { continuation.resume(returning: ready) }
            }
        } onCancel: {
            let waiter = state.withLock { state in
                defer { state.waiter = nil }
                return state.waiter
            }
            waiter?.resume(returning: .failure(CancellationError()))
        }
        return try answer.get()
    }
}

/// Waits (real time, at most 5 s) until `condition` holds.
@MainActor
func waitUntil(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    for _ in 0..<5000 {
        if condition() { return }
        try await Task.sleep(nanoseconds: 1_000_000)
    }
    Issue.record("Condition not met in time", sourceLocation: sourceLocation)
}
