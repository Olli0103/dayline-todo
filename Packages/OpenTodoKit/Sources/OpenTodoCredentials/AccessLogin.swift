import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What the app reads from a Cloudflare Access token (`CF_Authorization`, a JWT).
///
/// The signature is **not** verified: the app is not the party that relies on the token
/// (Cloudflare's edge verifies it on every request). The expiry only lets the app say
/// "Sign in again" before the first request fails; a wrong or missing value costs one
/// rejected request at most, never access.
public enum AccessTokenClaims {
    /// The `exp` claim of `jwt` as a date, or `nil` when the value is not a JWT with a
    /// numeric `exp`.
    public static func expiry(of jwt: String) -> Date? {
        let parts = jwt.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, let payload = base64URLDecode(parts[1]),
            let claims = try? JSONDecoder().decode(Claims.self, from: payload),
            let seconds = claims.exp, seconds.isFinite, seconds > 0
        else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    /// The decoded payload (middle part) of `jwt`, without verifying anything; `nil` when the
    /// value is not three base64url parts.
    public static func payload(of jwt: String) -> Data? {
        let parts = jwt.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        return base64URLDecode(parts[1])
    }

    private struct Claims: Decodable {
        var exp: Double?
    }

    static func base64URLDecode(_ text: Substring) -> Data? {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder == 1 { return nil }
        if remainder > 0 { base64 += String(repeating: "=", count: 4 - remainder) }
        return Data(base64Encoded: base64)
    }
}

/// Picks the Access credential out of the login web view's own cookie store.
///
/// Only a cookie named `CF_Authorization` whose domain is **exactly** the configured
/// server host (or that host with a leading dot) counts. The Access team domain
/// (`<team>.cloudflareaccess.com`) sets a cookie of the same name for its own session; it
/// is never taken, and neither is a cookie for a parent domain or another host
/// (docs/cloudflare.md, "No credentials to the wrong host").
public enum AccessLoginCookie {
    /// The cookie name Cloudflare Access uses for the application token.
    public static let name = "CF_Authorization"

    /// Whether a cookie with this name and domain is the configured host's Access token.
    public static func matches(name: String, domain: String, host: String) -> Bool {
        guard name == Self.name else { return false }
        let wanted = normalised(host)
        var domain = normalised(domain)
        if domain.hasPrefix(".") { domain.removeFirst() }
        return !wanted.isEmpty && domain == wanted
    }

    /// The value of the configured host's `CF_Authorization` cookie among `cookies`, if
    /// there is one with a non-empty value. With several, the one that expires last wins.
    ///
    /// With `now`, a value whose JWT `exp` has passed is not a login's result and is
    /// skipped: the login web view's store of this launch still holds the cookie of the
    /// session that ended, and taking it would end "Sign in again" at once with the
    /// credential that just stopped working. A value that is not a JWT is kept.
    public static func value(in cookies: [HTTPCookie], host: String, notExpiredAt now: Date? = nil) -> String? {
        cookies
            .filter { matches(name: $0.name, domain: $0.domain, host: host) && !$0.value.isEmpty }
            .filter { cookie in
                guard let now, let expiry = AccessTokenClaims.expiry(of: cookie.value) else { return true }
                return expiry > now
            }
            .max { ($0.expiresDate ?? .distantPast) < ($1.expiresDate ?? .distantPast) }?
            .value
    }

    private static func normalised(_ host: String) -> String {
        var host = host.trimmingCharacters(in: .whitespaces).lowercased()
        if host.hasSuffix(".") { host.removeLast() }
        return host
    }
}
