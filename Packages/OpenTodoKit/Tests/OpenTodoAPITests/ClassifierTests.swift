import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoAPI

private let tasksURL = URL(string: "https://opentodo.example.com/api/v1/tasks")!
private let ray = "0000000000000000-AAA"

private func context(
    method: HTTPMethod = .get, token: CredentialHistory? = .neverAccepted, access: CredentialHistory? = .neverAccepted,
    expectsJSON: Bool = true, redirectsFollowed: Int = 0, url: URL = tasksURL
) -> ClassificationContext {
    ClassificationContext(
        serverOrigin: testServer.origin, requestURL: url, method: method,
        authorization: Authorization(token: token, access: access), expectsJSON: expectsJSON,
        redirectsFollowed: redirectsFollowed, now: Date(timeIntervalSince1970: 1_765_000_000))
}

private func classify(_ fixture: String, _ context: ClassificationContext = context()) throws -> ResponseOutcome {
    ResponseClassifier.classify(try Fixture.response(fixture, url: context.requestURL), context: context)
}

@Suite("Response classification: Cloudflare and OpenTodo fixtures")
struct FixtureClassificationTests {
    @Test(
        "Every documented signal maps to its taxonomy case",
        arguments: [
            ("synthetic-tunnel-1033", ResponseOutcome.failure(.tunnelUnavailable(cfRay: ray))),
            ("synthetic-tunnel-1033-html", .failure(.tunnelUnavailable(cfRay: ray))),
            ("synthetic-bad-gateway-502", .failure(.tunnelUnavailable(cfRay: ray))),
            ("synthetic-edge-timeout-524", .failure(.timeout(cfRay: ray))),
            ("synthetic-access-gate-401", .failure(.accessGate)),
            ("synthetic-access-login-200", .failure(.accessGate)),
            ("synthetic-access-denied-403", .failure(.accessDenied(cfRay: ray))),
            ("synthetic-challenge-403", .failure(.challenge(cfRay: ray))),
            ("synthetic-opentodo-401", .failure(.unauthorized)),
            ("synthetic-opentodo-429", .failure(.rateLimited(retryAfter: 30))),
            ("synthetic-opentodo-503-busy", .failure(.server(statusCode: 503))),
            ("synthetic-opentodo-500", .failure(.server(statusCode: 500))),
            ("synthetic-health-200", .success),
            ("synthetic-tasks-200", .success),
        ])
    func taxonomy(fixture: String, expected: ResponseOutcome) throws {
        #expect(try classify(fixture) == expected)
    }

    @Test("Recorded Access gate (302 to *.cloudflareaccess.com) is accessGate")
    func recordedAccessGate() throws {
        let response = try Fixture.response("access-gate", url: tasksURL)
        #expect(response.statusCode == 302)
        #expect(ResponseClassifier.classify(response, context: context()) == .failure(.accessGate))
    }

    @Test("Access gate redirecting to the same host's /cdn-cgi/access/login path is accessGate, never followed")
    func sameHostAccessGate() throws {
        let health = URL(string: "https://todo.example.test/api/v1/health")!
        let server = ServerConfiguration(baseURL: URL(string: "https://todo.example.test")!)!
        let response = try Fixture.response("access-gate-same-host", url: health)
        #expect(response.statusCode == 302)
        #expect(response.headers["cf-mitigated"] == nil)
        func context(_ access: CredentialHistory?) -> ClassificationContext {
            ClassificationContext(
                serverOrigin: server.origin, requestURL: health, method: .get,
                authorization: Authorization(token: nil, access: access))
        }
        #expect(ResponseClassifier.classify(response, context: context(nil)) == .failure(.accessGate))
        #expect(ResponseClassifier.classify(response, context: context(.neverAccepted)) == .failure(.accessGate))
        #expect(
            ResponseClassifier.classify(response, context: context(.previouslyAccepted)) == .failure(.accessExpired))
    }

    @Test("Recorded Access gate with no Access credential sent is accessGate, not accessExpired")
    func recordedAccessGateWithoutCredential() throws {
        #expect(try classify("access-gate", context(access: nil)) == .failure(.accessGate))
    }

    @Test(
        "Access gate after the Access credential worked before is accessExpired",
        arguments: [
            "access-gate", "synthetic-access-gate-401", "synthetic-access-login-200",
        ])
    func accessExpired(fixture: String) throws {
        #expect(try classify(fixture, context(access: .previouslyAccepted)) == .failure(.accessExpired))
    }

    @Test("OpenTodo 401 after the token worked before is expired")
    func tokenExpired() throws {
        #expect(try classify("synthetic-opentodo-401", context(token: .previouslyAccepted)) == .failure(.expired))
    }

    @Test("OpenTodo JSON 401 is never Access, even with server: cloudflare and cf-ray")
    func cfRayAloneIsNotCloudflare() throws {
        let response = try Fixture.response("synthetic-opentodo-401")
        #expect(response.headers["server"] == "cloudflare")
        #expect(response.cfRay == ray)
        #expect(
            ResponseClassifier.classify(response, context: context(access: .previouslyAccepted))
                == .failure(.unauthorized))
    }

    @Test("OpenTodo 403 and 404 JSON errors are refusals with their code")
    func refusals() throws {
        guard case let .refusal(scope) = try classify("synthetic-opentodo-403-scope") else {
            Issue.record("expected a refusal")
            return
        }
        #expect(scope.statusCode == 403)
        #expect(scope.code == .insufficientScope)
        #expect(scope.isScopeProblem)
        guard case let .refusal(notFound) = try classify("synthetic-opentodo-404") else {
            Issue.record("expected a refusal")
            return
        }
        #expect(notFound.code == .notFound)
        #expect(!notFound.isScopeProblem)
    }

    @Test("The recorded fixture has no cf-ray value to carry (placeholder), and the classifier copes")
    func placeholderRay() throws {
        let response = try Fixture.response("access-gate")
        #expect(response.headers["cf-ray"] == "<ray>")
        #expect(response.cfRay == nil)
    }
}

@Suite("Response classification: rules")
struct ClassificationRuleTests {
    private func response(
        _ status: Int, _ headers: HTTPHeaders = [:], body: String = "", url: URL = tasksURL
    ) -> HTTPResponse {
        HTTPResponse(statusCode: status, headers: headers, body: Data(body.utf8), url: url)
    }

    @Test("cf-mitigated: challenge wins over any status", arguments: [200, 403, 429, 503])
    func challengeHeader(status: Int) {
        let r = response(status, ["cf-mitigated": "challenge", "cf-ray": ray], body: "<html></html>")
        #expect(ResponseClassifier.classify(r, context: context()) == .failure(.challenge(cfRay: ray)))
    }

    @Test("A challenge page without the header is still a challenge")
    func challengePage() {
        let r = response(
            403, ["content-type": "text/html", "server": "cloudflare"],
            body: "<script src=\"/cdn-cgi/challenge-platform/x\"></script>")
        #expect(ResponseClassifier.classify(r, context: context()) == .failure(.challenge(cfRay: nil)))
    }

    @Test("403 with WWW-Authenticate: Cloudflare-Access is an Access gate, not a denial")
    func forbiddenWithAccessHeader() {
        let r = response(
            403, ["www-authenticate": "Cloudflare-Access resource_metadata=\"x\"", "content-type": "text/html"])
        #expect(ResponseClassifier.classify(r, context: context()) == .failure(.accessGate))
    }

    @Test("Non-JSON 401 from the edge is an Access gate")
    func foreign401() {
        let r = response(401, ["content-type": "text/html", "server": "cloudflare"], body: "<html>401</html>")
        #expect(ResponseClassifier.classify(r, context: context()) == .failure(.accessGate))
    }

    @Test("A Cloudflare 1033 body is tunnelUnavailable whatever the status")
    func tunnelBody() {
        let r = response(502, ["content-type": "text/plain"], body: "error code: 1033")
        #expect(ResponseClassifier.classify(r, context: context()) == .failure(.tunnelUnavailable(cfRay: nil)))
    }

    @Test(
        "Cloudflare 52x origin errors are tunnelUnavailable", arguments: [502, 503, 504, 520, 521, 522, 523, 525, 526])
    func originErrors(status: Int) {
        let r = response(status, ["content-type": "text/html", "server": "cloudflare", "cf-ray": ray], body: "<html/>")
        #expect(ResponseClassifier.classify(r, context: context()) == .failure(.tunnelUnavailable(cfRay: ray)))
    }

    @Test("A 502 from a non-Cloudflare proxy is a server error")
    func proxy502() {
        let r = response(502, ["content-type": "text/html", "server": "nginx"], body: "<html>Bad Gateway</html>")
        #expect(ResponseClassifier.classify(r, context: context()) == .failure(.server(statusCode: 502)))
    }

    @Test("530 is tunnelUnavailable even without a body")
    func bare530() {
        #expect(
            ResponseClassifier.classify(response(530), context: context()) == .failure(.tunnelUnavailable(cfRay: nil)))
    }

    @Test("524 is a timeout")
    func edgeTimeout() {
        #expect(
            ResponseClassifier.classify(response(524, ["cf-ray": ray]), context: context())
                == .failure(.timeout(cfRay: ray)))
    }

    @Test("429 without Retry-After, with seconds, and with an HTTP date")
    func rateLimited() {
        let now = context().now
        #expect(
            ResponseClassifier.classify(response(429), context: context()) == .failure(.rateLimited(retryAfter: nil)))
        #expect(
            ResponseClassifier.classify(response(429, ["retry-after": "12"]), context: context())
                == .failure(.rateLimited(retryAfter: 12)))
        let date = "Sat, 06 Dec 2025 05:48:20 GMT"  // now + 100 s
        #expect(RetryAfter.parse(date, now: now) == 100)
        #expect(
            ResponseClassifier.classify(response(429, ["retry-after": date]), context: context())
                == .failure(.rateLimited(retryAfter: 100)))
    }

    @Test("A 2xx HTML body where JSON was expected is a contract failure; DELETE may be empty")
    func htmlWhereJSONExpected() {
        let html = response(200, ["content-type": "text/html"], body: "<html>hello</html>")
        #expect(ResponseClassifier.classify(html, context: context()) == .failure(.contract()))
        #expect(
            ResponseClassifier.classify(response(204), context: context(method: .delete, expectsJSON: false))
                == .success)
        #expect(
            ResponseClassifier.classify(response(200), context: context(method: .delete, expectsJSON: false))
                == .success)
    }

    @Test("An OpenTodo 5xx JSON error is server, never tunnelUnavailable")
    func openTodo502() {
        let r = response(
            502, ["content-type": "application/json", "server": "cloudflare", "cf-ray": ray],
            body: #"{"error":{"code":"upstream_failed","message":"m"}}"#)
        #expect(ResponseClassifier.classify(r, context: context()) == .failure(.server(statusCode: 502)))
    }

    @Test("Malformed JSON on an error status is not mistaken for OpenTodo")
    func malformedEnvelope() {
        let r = response(401, ["content-type": "application/json"], body: #"{"message":"nope"}"#)
        #expect(ResponseClassifier.classify(r, context: context()) == .failure(.accessGate))
        let notFound = response(404, ["content-type": "text/html"], body: "<html>404</html>")
        #expect(ResponseClassifier.classify(notFound, context: context()) == .failure(.contract()))
    }

    @Test("Unknown error codes are kept and handled by status")
    func unknownCode() {
        let r = response(
            409, ["content-type": "application/json"], body: #"{"error":{"code":"brand_new","message":"m"}}"#)
        #expect(
            ResponseClassifier.classify(r, context: context())
                == .refusal(OpenTodoRefusal(statusCode: 409, code: "brand_new", message: "m")))
    }

    @Test(
        "Transport errors",
        arguments: [
            (URLError.Code.notConnectedToInternet, AppError?.some(.offline)),
            (.networkConnectionLost, .offline),
            (.cannotFindHost, .offline),
            (.cannotConnectToHost, .offline),
            (.dnsLookupFailed, .offline),
            (.secureConnectionFailed, .certificate),
            (.serverCertificateHasBadDate, .certificate),
            (.serverCertificateUntrusted, .certificate),
            (.serverCertificateHasUnknownRoot, .certificate),
            (.serverCertificateNotYetValid, .certificate),
            (.clientCertificateRejected, .certificate),
            (.clientCertificateRequired, .certificate),
            (.timedOut, .timeout(cfRay: nil)),
            (.badServerResponse, .contract()),
            // The server answered with more than the route's limit: online, not `offline`.
            (.dataLengthExceedsMaximum, .contract()),
            (.cancelled, nil),
        ])
    func transportErrors(code: URLError.Code, expected: AppError?) {
        #expect(ResponseClassifier.classify(transportError: URLError(code)) == expected)
    }

    @Test("Cancellation is not an AppError")
    func cancellation() {
        #expect(ResponseClassifier.classify(transportError: CancellationError()) == nil)
    }
}

@Suite("Redirect classification")
struct RedirectClassificationTests {
    private func redirect(_ location: String, status: Int = 302, headers: HTTPHeaders = [:]) -> HTTPResponse {
        var headers = headers
        headers["location"] = location
        return HTTPResponse(statusCode: status, headers: headers, url: tasksURL)
    }

    @Test(
        "To *.cloudflareaccess.com or a /cdn-cgi/access/ path: accessGate",
        arguments: [
            "https://example-team.cloudflareaccess.com/cdn-cgi/access/login/opentodo.example.com?kid=x",
            "https://EXAMPLE-TEAM.CloudflareAccess.com/",
            "https://opentodo.example.com/cdn-cgi/access/login/opentodo.example.com",
            "/cdn-cgi/access/login/opentodo.example.com",
        ])
    func toAccess(location: String) {
        #expect(ResponseClassifier.classify(redirect(location), context: context()) == .failure(.accessGate))
        #expect(
            ResponseClassifier.classify(redirect(location, status: 303), context: context(access: .previouslyAccepted))
                == .failure(.accessExpired))
    }

    @Test(
        "To any other origin: never followed",
        arguments: [
            "https://evil.example.net/api/v1/tasks",
            "http://opentodo.example.com/api/v1/tasks",
            "https://opentodo.example.com:8443/api/v1/tasks",
            "https://opentodo.example.com.evil.example.net/",
            "//other.example.org/x",
        ])
    func toOtherOrigin(location: String) {
        #expect(ResponseClassifier.classify(redirect(location), context: context()) == .failure(.contract()))
        #expect(
            ResponseClassifier.classify(redirect(location, status: 307), context: context()) == .failure(.contract()))
    }

    @Test("Same origin: followed once for GET; a second redirect is refused")
    func sameOrigin() {
        let target = URL(string: "https://opentodo.example.com/api/v1/tasks/")!
        #expect(ResponseClassifier.classify(redirect("/api/v1/tasks/"), context: context()) == .followRedirect(target))
        #expect(
            ResponseClassifier.classify(redirect("https://OpenTodo.Example.com:443/api/v1/tasks/"), context: context())
                == .followRedirect(URL(string: "https://OpenTodo.Example.com:443/api/v1/tasks/")!))
        #expect(
            ResponseClassifier.classify(redirect("/api/v1/tasks/"), context: context(redirectsFollowed: 1))
                == .failure(.contract()))
    }

    @Test("Same origin: 302 for POST is refused, 307/308 keep the method and are followed")
    func sameOriginMethods() {
        let target = URL(string: "https://opentodo.example.com/api/v1/tasks/")!
        #expect(
            ResponseClassifier.classify(redirect("/api/v1/tasks/"), context: context(method: .post))
                == .failure(.contract()))
        #expect(
            ResponseClassifier.classify(redirect("/api/v1/tasks/", status: 307), context: context(method: .post))
                == .followRedirect(target))
        #expect(
            ResponseClassifier.classify(redirect("/api/v1/tasks/", status: 308), context: context(method: .patch))
                == .followRedirect(target))
    }

    @Test("3xx without Location, 304 and 300 are contract failures")
    func oddRedirects() {
        #expect(ResponseClassifier.classify(HTTPResponse(statusCode: 302), context: context()) == .failure(.contract()))
        #expect(ResponseClassifier.classify(redirect("/x", status: 304), context: context()) == .failure(.contract()))
        #expect(ResponseClassifier.classify(redirect("/x", status: 300), context: context()) == .failure(.contract()))
    }

    @Test("A response from another origin than requested (a transport that followed) is a contract failure")
    func followedByTransport() {
        let r = HTTPResponse(
            statusCode: 200, headers: ["content-type": "application/json"], body: Data("{}".utf8),
            url: URL(string: "https://evil.example.net/api/v1/tasks")!)
        #expect(ResponseClassifier.classify(r, context: context()) == .failure(.contract()))
    }
}
