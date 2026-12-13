import Foundation
import Testing
@testable import OpenTodoCredentials

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// An invented, unsigned JWT with the given payload.
private func jwt(_ payload: String) -> String {
    func encode(_ text: String) -> String {
        Data(text.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
    return encode(#"{"alg":"none"}"#) + "." + encode(payload) + ".not-a-signature"
}

@Suite("Access token claims")
struct AccessTokenClaimsTests {
    @Test("exp is read without verifying the signature")
    func expiry() {
        #expect(AccessTokenClaims.expiry(of: jwt(#"{"exp":1800000000,"aud":["x"]}"#)) == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(AccessTokenClaims.expiry(of: jwt(#"{"exp":1800000000.5}"#)) == Date(timeIntervalSince1970: 1_800_000_000.5))
    }

    @Test(
        "Anything else has no expiry",
        arguments: [
            "", "not-a-jwt", "a.b", "a.b.c.d", jwt(#"{"iat":1}"#), jwt(#"{"exp":"soon"}"#), jwt(#"{"exp":-1}"#),
            jwt("not json"), "a.!!!.c",
        ])
    func noExpiry(value: String) {
        #expect(AccessTokenClaims.expiry(of: value) == nil)
    }

    @Test("Payloads that need base64url padding decode")
    func padding() {
        for extra in ["", "a", "ab", "abc"] {
            let value = jwt(#"{"exp":1800000000,"x":"\#(extra)"}"#)
            #expect(AccessTokenClaims.expiry(of: value) != nil)
        }
    }
}

@Suite("Access login cookie")
struct AccessLoginCookieTests {
    private let host = "todo.example.test"

    private func cookie(
        _ name: String = "CF_Authorization", domain: String, value: String = "jwt-value", expires: Date? = nil
    ) -> HTTPCookie {
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: name, .value: value, .domain: domain, .path: "/", .secure: "TRUE",
        ]
        if let expires { properties[.expires] = expires }
        return HTTPCookie(properties: properties)!
    }

    @Test("Only CF_Authorization on exactly the configured host counts")
    func matching() {
        #expect(AccessLoginCookie.matches(name: "CF_Authorization", domain: host, host: host))
        #expect(AccessLoginCookie.matches(name: "CF_Authorization", domain: ".todo.example.test", host: host))
        #expect(AccessLoginCookie.matches(name: "CF_Authorization", domain: "TODO.example.test.", host: host))
        // The Access team domain sets a cookie of the same name for its own session.
        #expect(!AccessLoginCookie.matches(name: "CF_Authorization", domain: "example-team.cloudflareaccess.com", host: host))
        #expect(!AccessLoginCookie.matches(name: "CF_Authorization", domain: ".example.test", host: host))
        #expect(!AccessLoginCookie.matches(name: "CF_Authorization", domain: "other.example.test", host: host))
        #expect(!AccessLoginCookie.matches(name: "CF_Authorization", domain: "eviltodo.example.test", host: host))
        #expect(!AccessLoginCookie.matches(name: "CF_AppSession", domain: host, host: host))
        #expect(!AccessLoginCookie.matches(name: "cf_authorization", domain: host, host: host))
        #expect(!AccessLoginCookie.matches(name: "CF_Authorization", domain: host, host: ""))
    }

    @Test("The value comes from the matching cookie; the latest expiry wins")
    func value() {
        let cookies = [
            cookie(domain: "example-team.cloudflareaccess.com", value: "team-session"),
            cookie("CF_AppSession", domain: host, value: "app-session"),
            cookie(domain: host, value: "older", expires: Date(timeIntervalSinceNow: 60)),
            cookie(domain: host, value: "newer", expires: Date(timeIntervalSinceNow: 3_600)),
        ]
        #expect(AccessLoginCookie.value(in: cookies, host: host) == "newer")
        #expect(AccessLoginCookie.value(in: Array(cookies.prefix(2)), host: host) == nil)
        #expect(AccessLoginCookie.value(in: [], host: host) == nil)
    }

    /// An invented, unsigned Access JWT expiring at `exp`.
    private func jwt(exp: Int) -> String {
        let payload = Data(#"{"exp":\#(exp)}"#.utf8).base64EncodedString()
            .replacingOccurrences(of: "=", with: "").replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
        return "eyJhbGciOiJub25lIn0.\(payload).not-a-signature"
    }

    @Test("The cookie of a session that ended is not a login's result; the new one is")
    func endedSessionCookie() {
        let now = Date(timeIntervalSince1970: 1_765_000_000)
        let ended = jwt(exp: 1_764_990_000)
        let renewed = jwt(exp: 1_765_086_400)
        // "Sign in again" in the same launch: the store still holds the old cookie while the
        // login page shows. Taking it would end the login with the expired credential.
        let before = [cookie(domain: host, value: ended, expires: Date(timeIntervalSince1970: 1_766_000_000))]
        #expect(AccessLoginCookie.value(in: before, host: host) == ended)
        #expect(AccessLoginCookie.value(in: before, host: host, notExpiredAt: now) == nil)
        // After the login both may be there (a cookie for the host and one for ".host").
        let after = before + [cookie(domain: ".\(host)", value: renewed)]
        #expect(AccessLoginCookie.value(in: after, host: host, notExpiredAt: now) == renewed)
        // A value that is not a JWT has no expiry to read and is kept.
        #expect(AccessLoginCookie.value(in: [cookie(domain: host)], host: host, notExpiredAt: now) == "jwt-value")
    }
}
