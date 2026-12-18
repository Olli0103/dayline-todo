import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The pieces of Cloudflare's `cloudflared` token handover that the system-browser Access
/// login ("mode T", issue #115) uses: what is sent where, and how the answer is opened.
/// Pure values; ``BrowserAccessLogin`` runs them.
///
/// The handover is not documented by Cloudflare ("the browser returns the token to
/// cloudflared in a cryptographic transfer"); everything here follows `cloudflared` at
/// commit `bb90f30` (`token/transfer.go`, `token/token.go`, `token/encrypt.go`), as described
/// in docs/cloudflare.md, "Mode T in the app". The owner allowed it on 2026-12-08 (#115,
/// Q1). The steps and what each host gets:
///
/// 1. **The configured server** (`HEAD /`, header `cf-access-metadata-request: true`): no
///    credential. Access answers with a `cf-access-metadata` JWT naming the Access
///    application's AUD tag (``application(from:server:)``).
/// 2. **The system browser** opens `https://<server>/cdn-cgi/access/cli?…` with only public
///    values: the AUD, the public key of a fresh key pair, and the return address on the same
///    host (``loginURL(server:application:publicKey:requestsOrgToken:)``). The browser, not
///    the app, talks to Access, the team domain and the identity provider the user picks.
/// 3. **Cloudflare's relay** `login.cloudflareaccess.org` (`GET /transfer/<public key>`, long
///    poll): no credential, no cookie, only the public key in the path. It answers with the
///    tokens sealed to that key (NaCl box), which only this device's secret key opens
///    (``openToken(body:senderPublicKey:keyPair:)``). Receiving them sends no credential to
///    another host (owner, Q1).
/// 4. Only the **application token** (`app_token`) is kept; it then goes, as `cf-access-token`,
///    to the configured server alone, like mode B's cookie value. The **global session token**
///    (`org_token`) is dropped as soon as the box is opened: never stored, never sent (Q2).
public enum AccessHandover {
    /// The relay of `cloudflared` (`baseStoreURL`).
    static let relay = "https://login.cloudflareaccess.org/"
    /// The relay for FedRAMP accounts (`fedStoreURL`), chosen when the Access team domain
    /// ends in `.fed.cloudflareaccess.com` (`isFedAuthDomain`).
    static let fedRAMPRelay = "https://login.fed.cloudflareaccess.org/"
    /// The header that asks Access for the application's metadata, and the answer's header.
    static let metadataRequestHeader = "cf-access-metadata-request"
    static let metadataHeader = "cf-access-metadata"
    /// The relay's header with the sender's public key (base64url).
    static let senderKeyHeader = "service-public-key"
    /// Seconds for the metadata request (`cloudflared`: 7 s) and for one long poll of the
    /// relay (`cloudflared`'s `clientTimeout`: 60 s).
    static let metadataTimeout: TimeInterval = 15
    static let pollTimeout: TimeInterval = 60

    /// The Access application in front of the server, as the handover needs it.
    public struct Application: Hashable, Sendable {
        /// The application's AUD tag. Public: Access puts it into every login redirect.
        public var audience: String
        /// Whether the account's team domain is a FedRAMP one, which has its own relay.
        public var usesFedRAMPRelay: Bool

        public init(audience: String, usesFedRAMPRelay: Bool = false) {
            self.audience = audience
            self.usesFedRAMPRelay = usesFedRAMPRelay
        }
    }

    // MARK: - 1. The Access application

    /// `HEAD` of the server address with `cf-access-metadata-request: true` and nothing else:
    /// no token, no cookie (`cloudflared`'s `fetchMetadataJWT`). The transport follows no
    /// redirect.
    static func metadataRequest(for server: ServerAddress) -> HTTPRequest {
        HTTPRequest(
            method: .head, url: server.url, headers: [metadataRequestHeader: "true"], timeout: metadataTimeout)
    }

    /// The Access application from the answer to ``metadataRequest(for:)``.
    ///
    /// - **The metadata JWT** (`cf-access-metadata`, what `cloudflared` reads): its `type` must
    ///   be `match`, its `hostname` the configured host, its `aud` not empty. Its signature is
    ///   not checked, unlike `cloudflared`, which fetches the team domain's public keys: the
    ///   JWT comes over TLS from the configured host, the app contacts no other host for it,
    ///   and a wrong AUD only makes the login fail (the token is checked against the server
    ///   before it is kept). Research › "Getting the AUD without the team domain".
    /// - **Otherwise the login redirect's `kid`**: the test server's `302` to
    ///   `/cdn-cgi/access/login/<host>?kid=…` (recorded in WP-05). Older `cloudflared`
    ///   releases read the AUD from exactly this parameter; that `kid` is the AUD is not
    ///   documented. Only read from the `Location` value, never followed.
    ///
    /// Anything else is classified like every other answer (``ResponseClassifier``): a
    /// tunnel error stays `tunnelUnavailable`, a challenge `challenge`; a server without
    /// Access, or Access without either signal, is `contract` (the browser login can't work).
    static func application(from response: HTTPResponse, server: ServerAddress) throws(AppError) -> Application {
        let host = normalisedHost(server.url.host())
        if let jwt = response.headers[metadataHeader]?.trimmingCharacters(in: .whitespaces), !jwt.isEmpty {
            guard let payload = AccessTokenClaims.payload(of: jwt),
                let claims = try? JSONDecoder().decode(MetadataClaims.self, from: payload),
                claims.type == "match", normalisedHost(claims.hostname) == host, !host.isEmpty,
                let audience = claims.aud?.trimmingCharacters(in: .whitespaces), !audience.isEmpty
            else { throw .contract() }
            return Application(audience: audience, usesFedRAMPRelay: isFedRAMP(authDomain: claims.authDomain))
        }
        if (300...399).contains(response.statusCode), let location = response.headers["location"],
            let target = URL(string: location, relativeTo: server.url)?.absoluteURL,
            let components = URLComponents(url: target, resolvingAgainstBaseURL: true),
            components.scheme?.lowercased() == "https",
            components.path.hasPrefix("/cdn-cgi/access/login")
        {
            let targetHost = normalisedHost(components.host)
            if targetHost == host || targetHost.hasSuffix(".cloudflareaccess.com"),
                let kid = components.queryItems?.first(where: { $0.name == "kid" })?.value, !kid.isEmpty
            {
                return Application(audience: kid, usesFedRAMPRelay: isFedRAMP(authDomain: targetHost))
            }
        }
        guard let origin = Origin(server.url) else { throw .contract() }
        let context = ClassificationContext(
            serverOrigin: origin, requestURL: server.url, method: .head, expectsJSON: false)
        switch ResponseClassifier.classify(response, context: context) {
        case .failure(.accessGate), .failure(.accessExpired), .success, .followRedirect, .refusal:
            throw .contract()
        case let .failure(error):
            throw error
        }
    }

    private struct MetadataClaims: Decodable {
        var type: String?
        var hostname: String?
        var aud: String?
        var authDomain: String?

        enum CodingKeys: String, CodingKey {
            case type, hostname, aud
            case authDomain = "auth_domain"
        }
    }

    private static func isFedRAMP(authDomain: String?) -> Bool {
        guard var domain = authDomain?.lowercased() else { return false }
        if let url = URL(string: domain), let host = url.host() { domain = host }
        return normalisedHost(domain).hasSuffix(".fed.cloudflareaccess.com")
    }

    private static func normalisedHost(_ host: String?) -> String {
        var host = (host ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        if host.hasSuffix(".") { host.removeLast() }
        return host
    }

    // MARK: - 2. The login in the browser

    /// The page the system browser opens, built like `cloudflared`'s `buildRequestURL` with
    /// `useHostOnly` (`FetchToken`):
    ///
    ///     https://<host>/cdn-cgi/access/cli?aud=<AUD>&edge_token_transfer=true
    ///         &redirect_url=https%3A%2F%2F<host>%3Faud%3D<AUD>%26token%3D<key>&token=<key>
    ///
    /// `edge_token_transfer=true` selects the relay ("LoginHelper service built on workers").
    /// `send_org_token=true`, which `cloudflared` always adds to get the global session token
    /// too, is left out unless `requestsOrgToken` (owner, Q2: try without it first).
    /// Parameters are sorted and escaped like Go's `url.Values.Encode`.
    static func loginURL(
        server: ServerAddress, application: Application, publicKey: String, requestsOrgToken: Bool
    ) -> URL? {
        guard var base = URLComponents(url: server.url, resolvingAgainstBaseURL: false) else { return nil }
        base.path = ""
        base.query = nil
        base.fragment = nil
        guard let hostOnly = base.string else { return nil }
        let returnAddress = hostOnly + "?" + goQuery(["aud": application.audience, "token": publicKey])
        var parameters = [
            "aud": application.audience,
            "token": publicKey,
            "redirect_url": returnAddress,
            "edge_token_transfer": "true",
        ]
        if requestsOrgToken { parameters["send_org_token"] = "true" }
        return URL(string: hostOnly + "/cdn-cgi/access/cli?" + goQuery(parameters))
    }

    /// `url.Values.Encode`: keys sorted, each key and value escaped by `url.QueryEscape`.
    static func goQuery(_ parameters: [String: String]) -> String {
        parameters.keys.sorted().map { key in
            queryEscape(key) + "=" + queryEscape(parameters[key] ?? "")
        }.joined(separator: "&")
    }

    /// Go's `url.QueryEscape`: letters, digits and `-_.~` stay, a space becomes `+`, every
    /// other byte becomes `%XX` (upper case).
    static func queryEscape(_ text: String) -> String {
        var result = ""
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"), UInt8(ascii: "."),
                UInt8(ascii: "~"):
                result.unicodeScalars.append(Unicode.Scalar(byte))
            case UInt8(ascii: " "):
                result += "+"
            default:
                let digits = Array("0123456789ABCDEF")
                result += "%" + String(digits[Int(byte >> 4)]) + String(digits[Int(byte & 0x0f)])
            }
        }
        return result
    }

    // MARK: - 3. The relay

    /// `GET <relay>/transfer/<public key>` with nothing but the public key: no token, no
    /// cookie, no other header than the transport's own `User-Agent`.
    static func pollRequest(publicKey: String, application: Application) -> HTTPRequest? {
        let base = application.usesFedRAMPRelay ? fedRAMPRelay : relay
        guard let url = URL(string: base + "transfer/" + publicKey) else { return nil }
        return HTTPRequest(method: .get, url: url, timeout: pollTimeout)
    }

    /// What one answer of the relay means (`cloudflared`'s `poll`).
    enum PollAnswer: Hashable, Sendable {
        /// Nothing yet: any status below 500 other than 200, or a 200 without a body.
        case waiting
        /// The sealed tokens and the sender's public key.
        case delivered(body: Data, senderPublicKey: String)
        /// A 5xx from the relay.
        case relayError(statusCode: Int)
    }

    static func interpret(_ response: HTTPResponse) -> PollAnswer {
        if response.statusCode >= 500 { return .relayError(statusCode: response.statusCode) }
        guard response.statusCode == 200, !response.body.isEmpty else { return .waiting }
        return .delivered(body: response.body, senderPublicKey: response.headers[senderKeyHeader] ?? "")
    }

    // MARK: - 4. Opening the tokens

    /// Opens the relay's answer and returns the application token alone.
    ///
    /// The body is standard base64 of the 24-byte nonce followed by the box (`RunTransfer`,
    /// `Encrypter.Decrypt`); the sender's key is base64url. With `send_org_token=true` the
    /// plaintext is `{"app_token": …, "org_token": …}` (`transferServiceResponse`): only
    /// `app_token` is decoded, so the global session token never becomes a string in the
    /// app, and the plaintext buffer is overwritten before this returns (best effort: it is
    /// decoded in place, without a copy of the app's own). Without `send_org_token` the
    /// plaintext's shape is not known (research › Q2); a plaintext that is not a JSON object
    /// is taken as the bare application token. Either way the application token must look
    /// like a JWT (three parts, no white space); its `exp` is read later like mode B's.
    ///
    /// Any failure is `contract`: the answer was not what the handover promises.
    static func openToken(body: Data, senderPublicKey: String, keyPair: EphemeralKeyPair) throws(AppError) -> Secret {
        let text = String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let sealed = Data(base64Encoded: text), sealed.count >= NaClBox.nonceBytes + NaClBox.tagBytes,
            let senderKey = base64URLDecode(senderPublicKey), senderKey.count == NaClBox.keyBytes
        else { throw .contract() }
        let bytes = [UInt8](sealed)
        var plaintext: [UInt8]
        do {
            plaintext = try NaClBox.open(
                Array(bytes[NaClBox.nonceBytes...]), nonce: Array(bytes[0..<NaClBox.nonceBytes]),
                senderPublicKey: [UInt8](senderKey), recipient: keyPair)
        } catch {
            throw .contract()
        }
        defer {
            plaintext.withUnsafeMutableBytes { buffer in
                for index in buffer.indices { buffer[index] = 0 }
            }
        }
        let isJSONObject = plaintext.first(where: { ![0x20, 0x09, 0x0a, 0x0d].contains($0) }) == UInt8(ascii: "{")
        let candidate: String?
        if isJSONObject {
            candidate = plaintext.withUnsafeMutableBytes { buffer -> String? in
                guard let base = buffer.baseAddress else { return nil }
                let view = Data(bytesNoCopy: base, count: buffer.count, deallocator: .none)
                return (try? JSONDecoder().decode(TransferTokens.self, from: view))?.appToken
            }
        } else {
            candidate = String(bytes: plaintext, encoding: .utf8)
        }
        guard let token = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), isJWTShaped(token) else {
            throw .contract()
        }
        return Secret(token)
    }

    /// Three non-empty base64url parts separated by dots: the shape of an Access JWT.
    static func isJWTShaped(_ token: String) -> Bool {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        let alphabet = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_=")
        return parts.count == 3 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(alphabet.contains) }
    }

    /// The relay's plaintext. `org_token` is deliberately not a field: it is never decoded.
    private struct TransferTokens: Decodable {
        var appToken: String?

        enum CodingKeys: String, CodingKey {
            case appToken = "app_token"
        }
    }

    /// base64url with or without padding (Go's `base64.URLEncoding` pads).
    static func base64URLDecode(_ text: String) -> Data? {
        var base64 = text.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder == 1 { return nil }
        if remainder > 0 { base64 += String(repeating: "=", count: 4 - remainder) }
        return Data(base64Encoded: base64)
    }
}
