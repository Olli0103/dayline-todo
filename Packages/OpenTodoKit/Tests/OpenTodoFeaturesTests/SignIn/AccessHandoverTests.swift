import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing
@testable import OpenTodoCredentials
@testable import OpenTodoFeatures

/// The pieces of Cloudflare's `cloudflared` token handover (issue #115, mode T), checked
/// against what `cloudflared` does at commit `bb90f30` (`token/transfer.go`, `token/token.go`,
/// `token/encrypt.go`; docs/research/access-system-browser.md › 1). Nothing here talks to a
/// network: the relay and the server are never called in tests.
@Suite("Access handover")
struct AccessHandoverTests {
    static let audience = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    /// RFC 7748's Bob (NaCl's `box` vectors): a key pair whose base64url has `-` and `_`.
    static let keyPair = EphemeralKeyPair(
        secretKey: hexBytes("5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb"))
    /// RFC 7748's Alice, standing in for Cloudflare's sender key.
    static let senderSecret = hexBytes("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a")
    static let application = AccessHandover.Application(audience: audience)

    // MARK: 1. Metadata

    @Test("The metadata request is a HEAD of the server with one header and no credential")
    func metadataRequest() {
        let request = AccessHandover.metadataRequest(for: liveServer)
        #expect(request.method == .head)
        #expect(request.url == liveServer.url)
        #expect(Array(request.headers).map(\.name) == ["cf-access-metadata-request"])
        #expect(request.headers["cf-access-metadata-request"] == "true")
        #expect(request.body == nil)
    }

    @Test("The metadata JWT names the application")
    func metadataJWT() throws {
        let response = Self.metadata(["type": "match", "hostname": liveHost, "aud": Self.audience,
                                      "auth_domain": "https://team.cloudflareaccess.com"])
        let application = try AccessHandover.application(from: response, server: liveServer)
        #expect(application == .init(audience: Self.audience, usesFedRAMPRelay: false))
    }

    @Test("A FedRAMP team domain picks the FedRAMP relay")
    func fedRAMP() throws {
        let response = Self.metadata(["type": "match", "hostname": liveHost, "aud": Self.audience,
                                      "auth_domain": "team.fed.cloudflareaccess.com"])
        let application = try AccessHandover.application(from: response, server: liveServer)
        #expect(application.usesFedRAMPRelay)
        let poll = try #require(AccessHandover.pollRequest(publicKey: "k=", application: application))
        #expect(poll.url.absoluteString == "https://login.fed.cloudflareaccess.org/transfer/k=")
    }

    @Test(
        "A metadata JWT for another host, of another type or without an AUD is refused",
        arguments: [
            ["type": "match", "hostname": "other.example.test", "aud": audience],
            ["type": "redirect", "hostname": liveHost, "aud": audience],
            ["type": "match", "hostname": liveHost, "aud": " "],
            ["type": "match", "hostname": liveHost],
        ])
    func metadataRefused(claims: [String: String]) {
        #expect(throws: AppError.contract()) {
            try AccessHandover.application(from: Self.metadata(claims), server: liveServer)
        }
    }

    @Test("A metadata header that is no JWT is refused")
    func metadataNotJWT() {
        let response = HTTPResponse(statusCode: 200, headers: ["cf-access-metadata": "not-a-jwt"])
        #expect(throws: AppError.contract()) { try AccessHandover.application(from: response, server: liveServer) }
    }

    @Test("Without the JWT, the same-host login redirect's kid is the AUD; it is read, not followed")
    func kidFallback() throws {
        let response = HTTPResponse(
            statusCode: 302,
            headers: [
                "location": "https://\(liveHost)/cdn-cgi/access/login/\(liveHost)?kid=\(Self.audience)&meta=m&redirect_url=%2F",
                "content-type": "text/html",
            ])
        #expect(try AccessHandover.application(from: response, server: liveServer).audience == Self.audience)
        let teamDomain = HTTPResponse(
            statusCode: 302,
            headers: ["location": "https://team.cloudflareaccess.com/cdn-cgi/access/login/\(liveHost)?kid=abc"])
        #expect(try AccessHandover.application(from: teamDomain, server: liveServer).audience == "abc")
    }

    @Test("A redirect to another host or without a kid gives no application")
    func kidRefused() {
        for location in [
            "https://evil.example.test/cdn-cgi/access/login/\(liveHost)?kid=abc",
            "https://\(liveHost)/cdn-cgi/access/login/\(liveHost)?meta=m",
            "http://\(liveHost)/cdn-cgi/access/login/\(liveHost)?kid=abc",
        ] {
            let response = HTTPResponse(
                statusCode: 302, headers: ["location": location, "content-type": "text/html"])
            #expect(throws: AppError.self) { try AccessHandover.application(from: response, server: liveServer) }
            #expect((try? AccessHandover.application(from: response, server: liveServer)) == nil)
        }
    }

    @Test("Without Access, or with the tunnel down, the answer keeps its classification")
    func metadataClassified() {
        let openTodo = HTTPResponse(
            statusCode: 200, headers: ["content-type": "application/json"], body: Data(#"{"status":"ok"}"#.utf8))
        #expect(throws: AppError.contract()) { try AccessHandover.application(from: openTodo, server: liveServer) }
        let tunnel = HTTPResponse(
            statusCode: 530, headers: ["content-type": "text/html", "server": "cloudflare"],
            body: Data("<html>error code: 1033</html>".utf8))
        #expect(throws: AppError.tunnelUnavailable()) {
            try AccessHandover.application(from: tunnel, server: liveServer)
        }
    }

    // MARK: 2. Login page

    @Test("The login page is built like cloudflared's buildRequestURL, without send_org_token")
    func loginURL() throws {
        let key = Self.keyPair.publicKeyBase64URL
        #expect(key == "3p7bfXt9wbTTW2HC7OQ1Nz-DQ8hbeGdNrfx-FG-IK08=")
        let url = try #require(
            AccessHandover.loginURL(
                server: liveServer, application: Self.application, publicKey: key, requestsOrgToken: false))
        // Go's url.Values.Encode: sorted keys, QueryEscape ('=' is %3D, ':' %3A, '/' %2F).
        let escapedKey = "3p7bfXt9wbTTW2HC7OQ1Nz-DQ8hbeGdNrfx-FG-IK08%3D"
        let redirect = "https%3A%2F%2F\(liveHost)%3Faud%3D\(Self.audience)%26token%3D3p7bfXt9wbTTW2HC7OQ1Nz-DQ8hbeGdNrfx-FG-IK08%253D"
        #expect(
            url.absoluteString
                == "https://\(liveHost)/cdn-cgi/access/cli?aud=\(Self.audience)&edge_token_transfer=true"
                + "&redirect_url=\(redirect)&token=\(escapedKey)")
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(!items.contains { $0.name == "send_org_token" })
        // The return address is the configured host itself, with only public values.
        let back = try #require(items.first { $0.name == "redirect_url" }?.value)
        #expect(back == "https://\(liveHost)?aud=\(Self.audience)&token=\(escapedKey)")
    }

    @Test("send_org_token=true only when asked for")
    func loginURLWithOrgToken() throws {
        let url = try #require(
            AccessHandover.loginURL(
                server: liveServer, application: Self.application, publicKey: "k", requestsOrgToken: true))
        #expect(url.absoluteString.contains("&send_org_token=true&"))
    }

    @Test("A server address with a port keeps it; a path is dropped (cloudflared's useHostOnly)")
    func loginURLHostOnly() throws {
        let server = try ServerAddress(parsing: "https://\(liveHost):8443/opentodo")
        let url = try #require(
            AccessHandover.loginURL(server: server, application: Self.application, publicKey: "k", requestsOrgToken: false))
        #expect(url.absoluteString.hasPrefix("https://\(liveHost):8443/cdn-cgi/access/cli?"))
        #expect(url.absoluteString.contains("redirect_url=https%3A%2F%2F\(liveHost)%3A8443%3Faud"))
    }

    @Test("QueryEscape matches Go's", arguments: [
        ("a-z_A.Z~0", "a-z_A.Z~0"), ("a b", "a+b"), ("=&?/:+", "%3D%26%3F%2F%3A%2B"), ("ä", "%C3%A4"),
    ])
    func queryEscape(input: String, expected: String) {
        #expect(AccessHandover.queryEscape(input) == expected)
    }

    // MARK: 3. Relay

    @Test("The poll is a GET of the relay with the public key and nothing else")
    func pollRequest() throws {
        let key = Self.keyPair.publicKeyBase64URL
        let request = try #require(AccessHandover.pollRequest(publicKey: key, application: Self.application))
        #expect(request.method == .get)
        #expect(request.url.absoluteString == "https://login.cloudflareaccess.org/transfer/\(key)")
        #expect(Array(request.headers).isEmpty)
        #expect(request.body == nil)
        #expect(request.timeout == 60)
    }

    @Test("Relay answers: 200 with a body delivers, other answers below 500 wait, 5xx fails")
    func interpret() {
        let body = Data("sealed".utf8)
        #expect(
            AccessHandover.interpret(.init(statusCode: 200, headers: ["service-public-key": "s"], body: body))
                == .delivered(body: body, senderPublicKey: "s"))
        for status in [200, 202, 302, 401, 404, 499] {
            #expect(AccessHandover.interpret(.init(statusCode: status)) == .waiting)
        }
        #expect(AccessHandover.interpret(.init(statusCode: 404, body: body)) == .waiting)
        #expect(AccessHandover.interpret(.init(statusCode: 502, body: body)) == .relayError(statusCode: 502))
    }

    // MARK: 4. Opening

    @Test("The sealed answer opens to the application token; the global session token is dropped")
    func openToken() throws {
        let appToken = accessJWT(exp: 1_765_086_400)
        let (body, sender) = Self.seal(#"{"app_token":"\#(appToken)","org_token":"eyJhbGciOiJub25lIn0.b3Jn.c2ln"}"#)
        let token = try AccessHandover.openToken(body: body, senderPublicKey: sender, keyPair: Self.keyPair)
        #expect(token.revealedValue == appToken)
        #expect("\(token)" == "<redacted>")
    }

    @Test("A bare token (no JSON) is taken as the application token")
    func openBareToken() throws {
        let appToken = accessJWT(exp: 1_765_086_400)
        let (body, sender) = Self.seal(appToken + "\n")
        #expect(
            try AccessHandover.openToken(body: body, senderPublicKey: sender, keyPair: Self.keyPair).revealedValue
                == appToken)
    }

    @Test(
        "Answers that don't open or hold no application token are a contract failure",
        arguments: [
            #"{"org_token":"a.b.c"}"#, #"{"app_token":""}"#, #"{"app_token":"not a jwt"}"#, #"{"app_token":"a.b"}"#,
            "{not json", "a.b.c d",
        ])
    func openRefused(plaintext: String) {
        let (body, sender) = Self.seal(plaintext)
        #expect(throws: AppError.contract()) {
            try AccessHandover.openToken(body: body, senderPublicKey: sender, keyPair: Self.keyPair)
        }
    }

    @Test("A box for another key, a changed box, bad base64 or a bad sender key fail")
    func openBroken() throws {
        let (body, sender) = Self.seal(#"{"app_token":"a.b.c"}"#)
        #expect(throws: AppError.contract()) {
            try AccessHandover.openToken(body: body, senderPublicKey: sender, keyPair: EphemeralKeyPair())
        }
        var bytes = try #require(Data(base64Encoded: String(decoding: body, as: UTF8.self)))
        bytes[bytes.count - 1] ^= 1
        #expect(throws: AppError.contract()) {
            try AccessHandover.openToken(
                body: Data(bytes.base64EncodedString().utf8), senderPublicKey: sender, keyPair: Self.keyPair)
        }
        for (badBody, badSender) in [
            (Data("%%%".utf8), sender), (Data("AAAA".utf8), sender), (body, "short"), (body, ""),
        ] {
            #expect(throws: AppError.contract()) {
                try AccessHandover.openToken(body: badBody, senderPublicKey: badSender, keyPair: Self.keyPair)
            }
        }
    }

    // MARK: Helpers

    /// A response carrying an unsigned metadata JWT with `claims`.
    static func metadata(_ claims: [String: String]) -> HTTPResponse {
        let json = try! JSONSerialization.data(withJSONObject: claims, options: [.sortedKeys])
        let payload = json.base64EncodedString().replacingOccurrences(of: "=", with: "")
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        return HTTPResponse(
            statusCode: 200, headers: ["cf-access-metadata": "eyJhbGciOiJub25lIn0.\(payload).sig"])
    }

    /// `plaintext` sealed to ``keyPair`` the way the relay sends it: standard base64 of nonce
    /// and box, and the sender's key in base64url.
    static func seal(_ plaintext: String) -> (body: Data, senderPublicKey: String) {
        let nonce = (0..<24).map { UInt8($0) }
        let box = try! NaClBox.seal(
            Array(plaintext.utf8), nonce: nonce, recipientPublicKey: keyPair.publicKey, secretKey: senderSecret)
        let sender = EphemeralKeyPair(secretKey: senderSecret).publicKeyBase64URL
        return (Data(Data(nonce + box).base64EncodedString().utf8), sender)
    }
}

func hexBytes(_ hex: String) -> [UInt8] {
    var result: [UInt8] = []
    var index = hex.startIndex
    while index < hex.endIndex {
        let next = hex.index(index, offsetBy: 2)
        result.append(UInt8(hex[index..<next], radix: 16) ?? 0)
        index = next
    }
    return result
}
