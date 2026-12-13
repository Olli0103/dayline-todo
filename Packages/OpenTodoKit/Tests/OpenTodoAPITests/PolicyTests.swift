import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoAPI

@Suite("Retry policy")
struct RetryPolicyTests {
    let policy = RetryPolicy(maximumAttempts: 6, baseDelay: 1, maximumDelay: 30, maximumRetryAfter: 60)

    @Test("Exponential backoff doubles from 1 s and caps at 30 s, with equal jitter")
    func backoff() {
        #expect((1...7).map { policy.backoff(afterAttempt: $0, jitter: 1) } == [1, 2, 4, 8, 16, 30, 30])
        #expect((1...7).map { policy.backoff(afterAttempt: $0, jitter: 0) } == [0.5, 1, 2, 4, 8, 15, 15])
        #expect(policy.backoff(afterAttempt: 3, jitter: 0.5) == 3)
        #expect(policy.backoff(afterAttempt: 3, jitter: 7) == 4)  // jitter is clamped
        #expect(policy.backoff(afterAttempt: 1_000, jitter: 1) == 30)
    }

    @Test(
        "Transient failures are retried when the request is safe",
        arguments: [
            AppError.tunnelUnavailable(cfRay: nil), .timeout(cfRay: "x"), .server(statusCode: 500),
            .rateLimited(retryAfter: nil),
        ])
    func transient(error: AppError) {
        #expect(policy.delay(after: error, attempt: 1, safeToRetry: true, jitter: 1) == 1)
        #expect(policy.delay(after: error, attempt: 1, safeToRetry: false, jitter: 1) == nil)
        #expect(policy.delay(after: error, attempt: 6, safeToRetry: true, jitter: 1) == nil)
    }

    @Test(
        "Everything else is returned at once",
        arguments: [
            AppError.offline, .accessGate, .accessExpired, .accessDenied(cfRay: nil), .challenge(cfRay: nil),
            .unauthorized,
            .expired, .contract(),
        ])
    func final(error: AppError) {
        #expect(policy.delay(after: error, attempt: 1, safeToRetry: true, jitter: 1) == nil)
    }

    @Test("Retry-After is honoured up to the limit; longer waits go back to the caller")
    func retryAfter() {
        #expect(policy.delay(after: .rateLimited(retryAfter: 42), attempt: 1, safeToRetry: true, jitter: 0) == 42)
        #expect(policy.delay(after: .rateLimited(retryAfter: 0), attempt: 1, safeToRetry: true, jitter: 0) == 0)
        #expect(policy.delay(after: .rateLimited(retryAfter: 61), attempt: 1, safeToRetry: true, jitter: 0) == nil)
    }

    @Test("Which requests are safe to repeat")
    func safety() {
        #expect(RetryPolicy.isSafeToRetry(method: .get, hasIdempotencyKey: false))
        #expect(RetryPolicy.isSafeToRetry(method: .delete, hasIdempotencyKey: false))
        #expect(RetryPolicy.isSafeToRetry(method: .put, hasIdempotencyKey: false))
        #expect(!RetryPolicy.isSafeToRetry(method: .post, hasIdempotencyKey: false))
        #expect(RetryPolicy.isSafeToRetry(method: .post, hasIdempotencyKey: true))
        #expect(!RetryPolicy.isSafeToRetry(method: .patch, hasIdempotencyKey: false))
        #expect(!RetryPolicy.isSafeToRetry(method: .patch, hasIdempotencyKey: true))
        #expect(RetryPolicy.never.delay(after: .timeout(cfRay: nil), attempt: 1, safeToRetry: true, jitter: 0) == nil)
    }

    @Test(
        "Retry-After parsing",
        arguments: [
            ("120", 120.0), (" 0 ", 0), ("Sat, 06 Dec 2025 05:47:40 GMT", 60), ("Sat, 06 Dec 2025 05:00:00 GMT", 0),
            ("-5", nil), ("1.5", nil), ("soon", nil), ("", nil), ("Sat, 31 Feb 2025 05:47:40 GMT", nil),
            ("Saturday, 06-Dec-25 05:47:40 GMT", nil),
        ] as [(String, TimeInterval?)])
    func retryAfterParsing(value: String, expected: TimeInterval?) {
        #expect(RetryAfter.parse(value, now: Date(timeIntervalSince1970: 1_765_000_000)) == expected)
    }
}

@Suite("Server version")
struct ServerVersionTests {
    @Test(
        "Lenient parsing",
        arguments: [
            ("1.15.0", ServerVersion?.some(ServerVersion(1, 15, 0))), ("v1.16.0", ServerVersion(1, 16, 0)),
            ("V2.0.1", ServerVersion(2, 0, 1)), (" 1.6.0\n", ServerVersion(1, 6, 0)),
            ("1.13.3-rc.1", ServerVersion(1, 13, 3)), ("1.17.0+abc123", ServerVersion(1, 17, 0)),
            ("dev", nil), ("dev+4f1c2e", nil), ("1.16", nil), ("1.16.0.1", nil), ("", nil), ("v", nil),
            ("1..0", nil), ("1.x.0", nil), ("-1.2.3", nil), ("0.0.0-dev", nil), ("0.24.0", ServerVersion(0, 24, 0)),
        ])
    func parsing(reported: String, expected: ServerVersion?) {
        #expect(ServerVersion(parsing: reported) == expected)
    }

    @Test("Ordering is numeric, not lexical")
    func ordering() {
        #expect(ServerVersion(1, 9, 0) < ServerVersion(1, 10, 0))
        #expect(ServerVersion(1, 15, 0) > ServerVersion(1, 6, 0))
        #expect(ServerVersion(1, 6, 0).description == "1.6.0")
    }

    @Test("Floor 1.6.0, tested baseline 1.15.0")
    func compatibility() throws {
        #expect(ServerVersion.minimumSupported == ServerVersion(1, 6, 0))
        #expect(ServerVersion.testedBaseline == ServerVersion(1, 15, 0))
        #expect(try ServerCompatibility.evaluate(reported: "1.6.0") == .supported(ServerVersion(1, 6, 0)))
        #expect(try ServerCompatibility.evaluate(reported: "v1.15.0") == .supported(ServerVersion(1, 15, 0)))
        #expect(try ServerCompatibility.evaluate(reported: "1.16.0") == .newerThanTested(ServerVersion(1, 16, 0)))
        #expect(try ServerCompatibility.evaluate(reported: "dev") == .unknown)
        #expect(try ServerCompatibility.evaluate(reported: nil) == .unknown)
        #expect(try ServerCompatibility.evaluate(reported: "0.0.0-dev") == .unknown)
    }

    @Test("Below the floor throws contract(serverVersion:minimumVersion:)", arguments: ["1.5.0", "v1.0.0", "0.24.0"])
    func tooOld(reported: String) {
        let expected = AppError.contract(
            serverVersion: ServerVersion(parsing: reported)?.description, minimumVersion: "1.6.0")
        #expect(throws: expected) { try ServerCompatibility.evaluate(reported: reported) }
    }
}

@Suite("Redaction")
struct RedactionTests {
    @Test("Secrets never print")
    func secret() {
        let secret: Secret = "ot_supersecret"
        #expect("\(secret)" == "<redacted>")
        #expect(String(reflecting: secret) == "<redacted>")
        var dumped = ""
        dump(secret, to: &dumped)
        #expect(!dumped.contains("supersecret"))
        #expect(
            !"\(CloudflareAccessCredential.serviceToken(clientID: "cid-value", clientSecret: "csecret"))".contains(
                "csecret"))
    }

    @Test("Requests print a fixed route name and size across all diagnostic formats")
    func request() {
        let url =
            "https://host-sentinel.invalid/prefix-sentinel/api/v1/tasks/path-sentinel"
            + "?query-sentinel=value-sentinel"
        let request = HTTPRequest(
            method: .patch, url: URL(string: url)!,
            headers: ["x-header-sentinel": "header-value-sentinel", "Authorization": "token-sentinel"],
            body: Data("body-sentinel".utf8))
        let diagnostic = "PATCH task, body: 13 bytes"
        #expect(request.description == diagnostic)
        #expect(String(reflecting: request) == diagnostic)
        var dumped = ""
        dump(request, to: &dumped)
        #expect(dumped.contains(diagnostic))
        #expect(!dumped.contains("sentinel"))
        #expect(request.headers["x-header-sentinel"] == "header-value-sentinel")
    }

    @Test("Dynamic routes omit path parameters")
    func dynamicRoutes() {
        let base = "https://host-sentinel.invalid/api/v1/tasks/task%2Fsentinel/occurrences"
        let list = HTTPRequest(method: .get, url: URL(string: base)!)
        let action = HTTPRequest(method: .post, url: URL(string: base + "/date-sentinel/skip")!)
        #expect(list.description == "GET task occurrences, body: 0 bytes")
        #expect(action.description == "POST task occurrence action, body: 0 bytes")
    }

    @Test("Unknown routes print a fixed fallback")
    func unknownRoute() {
        let request = HTTPRequest(method: .get, url: URL(string: "https://host.invalid/arbitrary-path?arbitrary-key")!)
        #expect(request.description == "GET unknown route, body: 0 bytes")
    }

    @Test("Header descriptions and reflection omit header names, values and Access metadata")
    func headers() throws {
        let headers: HTTPHeaders = [
            "CF-Access-Metadata": "access-sentinel",
            "x-header-sentinel": "value-sentinel",
            "set-cookie": "cookie-sentinel",
        ]
        #expect(headers.description == "3 headers")
        #expect(String(reflecting: headers) == "3 headers")
        var dumped = ""
        dump(headers, to: &dumped)
        #expect(!dumped.contains("sentinel"))
        #expect(!dumped.lowercased().contains("cf-access-metadata"))
        let field = try #require(headers.first(where: { $0.name == "x-header-sentinel" }))
        #expect(!String(reflecting: field).contains("sentinel"))
        #expect(headers.redacted.map(\.name) == Array(repeating: "<redacted>", count: 3))
        #expect(headers.redacted.map(\.value) == Array(repeating: "<redacted>", count: 3))
        #expect(headers["cf-access-metadata"] == "access-sentinel")
        #expect(HTTPHeaders.isSensitive("CF-Access-Metadata"))
    }

    @Test("Responses print status and size only")
    func response() {
        let response = HTTPResponse(
            statusCode: 401,
            headers: [
                "content-type": "application/sentinel",
                "cf-ray": "ray-sentinel",
                "cf-access-metadata": "access-sentinel",
            ],
            body: Data("body-sentinel".utf8),
            url: URL(string: "https://host-sentinel.invalid/path-sentinel"))
        #expect(response.description == "HTTP 401, body: 13 bytes")
        var dumped = ""
        dump(response, to: &dumped)
        #expect(!dumped.contains("sentinel"))
        #expect(response.mediaType == "application/sentinel")
        #expect(response.cfRay == "ray-sentinel")
    }

    @Test("Refusals print without the server's message")
    func refusal() {
        let refusal = OpenTodoRefusal(
            statusCode: 400, code: .invalidInput, message: "title 'secret plan' too long", field: "title")
        #expect("\(refusal)" == "OpenTodoRefusal(400 invalid_input, field: title)")
    }

    @Test("Origins print without the host")
    func origin() throws {
        #expect("\(testServer.origin)" == "https://<host>:443")
    }
}

@Suite("Auth providers")
struct AuthProviderTests {
    @Test("Composition carries both credentials; mode A adds nothing")
    func composition() async throws {
        let both = try await ComposedAuth(
            OpenTodoTokenAuth(token: "ot_a"), CloudflareAccessAuth(.accessToken("jwt"), previouslyAccepted: true)
        ).authorization()
        #expect(both.headers["Authorization"] == "Bearer ot_a")
        #expect(both.headers["cf-access-token"] == "jwt")
        #expect(both.token == .neverAccepted)
        #expect(both.access == .previouslyAccepted)

        let modeA = try await ComposedAuth(OpenTodoTokenAuth(token: "ot_a"), CloudflareAccessAuth(.none))
            .authorization()
        #expect(Array(modeA.headers).map(\.name) == ["Authorization"])
        #expect(modeA.access == nil)
        #expect(try await NoAuth().authorization() == .none)
    }

    @Test("Headers are case-insensitive and replace on set")
    func headers() {
        var headers: HTTPHeaders = ["Content-Type": "text/html"]
        headers["content-type"] = "application/json"
        #expect(headers["CONTENT-TYPE"] == "application/json")
        #expect(Array(headers).count == 1)
        headers.add(name: "Set-Cookie", value: "a")
        headers.add(name: "set-cookie", value: "b")
        #expect(headers.values(for: "SET-COOKIE") == ["a", "b"])
        headers["Set-Cookie"] = nil
        #expect(!headers.contains("set-cookie"))
    }

    @Test("Idempotency keys follow the server's format")
    func idempotencyKeys() {
        #expect(IdempotencyKey(rawValue: "cmd:0001_a.b-c") != nil)
        #expect(IdempotencyKey(CommandID.generate()) != nil)
        #expect(IdempotencyKey(rawValue: "") == nil)
        #expect(IdempotencyKey(rawValue: "has space") == nil)
        #expect(IdempotencyKey(rawValue: String(repeating: "a", count: 129)) == nil)
    }
}
