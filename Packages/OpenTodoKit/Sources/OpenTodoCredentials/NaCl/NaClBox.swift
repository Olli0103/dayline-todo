import Foundation

#if canImport(Security)
import Security
#endif

/// NaCl's public-key authenticated encryption, `crypto_box_curve25519xsalsa20poly1305`, in
/// the layout of Go's `golang.org/x/crypto/nacl/box` that `cloudflared` uses for the Access
/// token handover: a box is the 16-byte Poly1305 tag followed by the ciphertext.
///
/// Built here instead of taken from a package (owner decision 2026-12-08, issue #115, Q5:
/// "Own NaCl box (XSalsa20-Poly1305) implementation, checked against published test
/// vectors; no third-party package"). CryptoKit has X25519 but no XSalsa20, and the same
/// code has to run in the Linux tests, so X25519 is built here too.
///
/// - X25519: ``Curve25519``, RFC 7748.
/// - Shared key: HSalsa20(X25519(secret, public), 0) (`crypto_box_beforenm`). An all-zero
///   X25519 result (a small-order public key) is refused, as libsodium does.
/// - Secret box: XSalsa20 with the shared key; the first 32 stream bytes are the Poly1305
///   key, the message is XORed with the stream from byte 32 on (`crypto_secretbox`).
///
/// Only ``open(_:nonce:senderPublicKey:recipient:)`` is used by the app; ``seal`` exists for
/// the tests and the published vectors.
public enum NaClBox {
    public static let keyBytes = 32
    public static let nonceBytes = 24
    public static let tagBytes = 16

    /// Why a box could not be opened. Carries no key or message bytes.
    public enum Failure: Error, Hashable, Sendable {
        /// A key or nonce has the wrong length, or the box is shorter than a tag.
        case malformed
        /// The other side's public key is a small-order point (X25519 gives all zeros).
        case weakPublicKey
        /// The tag does not match: the box was changed, or it was sealed for another key.
        case forged
    }

    /// The shared key of `crypto_box_beforenm`.
    static func sharedKey(publicKey: [UInt8], secretKey: [UInt8]) throws(Failure) -> [UInt8] {
        guard publicKey.count == keyBytes, secretKey.count == keyBytes else { throw .malformed }
        let point = Curve25519.scalarMult(secretKey, publicKey)
        // Constant time: every byte is looked at.
        guard point.reduce(0, { $0 | $1 }) != 0 else { throw .weakPublicKey }
        return Salsa20.hsalsa20(key: point, input: [UInt8](repeating: 0, count: 16))
    }

    /// Opens `box` (tag, then ciphertext) from `senderPublicKey` to `recipient`.
    public static func open(
        _ box: [UInt8], nonce: [UInt8], senderPublicKey: [UInt8], recipient: EphemeralKeyPair
    ) throws(Failure) -> [UInt8] {
        try open(box, nonce: nonce, senderPublicKey: senderPublicKey, secretKey: recipient.secretKey)
    }

    static func open(
        _ box: [UInt8], nonce: [UInt8], senderPublicKey: [UInt8], secretKey: [UInt8]
    ) throws(Failure) -> [UInt8] {
        guard nonce.count == nonceBytes, box.count >= tagBytes else { throw .malformed }
        let key = try sharedKey(publicKey: senderPublicKey, secretKey: secretKey)
        return try secretBoxOpen(box, nonce: nonce, key: key)
    }

    /// Seals `message` from `secretKey` to `recipientPublicKey`: tag, then ciphertext.
    static func seal(
        _ message: [UInt8], nonce: [UInt8], recipientPublicKey: [UInt8], secretKey: [UInt8]
    ) throws(Failure) -> [UInt8] {
        guard nonce.count == nonceBytes else { throw .malformed }
        let key = try sharedKey(publicKey: recipientPublicKey, secretKey: secretKey)
        let stream = Salsa20.xsalsa20XOR([UInt8](repeating: 0, count: 32), nonce: nonce, key: key)
        let ciphertext = Salsa20.xsalsa20XOR(message, nonce: nonce, key: key, offset: 32)
        return Poly1305.tag(ciphertext, key: stream) + ciphertext
    }

    /// `crypto_secretbox_open` on a box in Go's layout. The tag is checked before anything is
    /// decrypted.
    static func secretBoxOpen(_ box: [UInt8], nonce: [UInt8], key: [UInt8]) throws(Failure) -> [UInt8] {
        guard nonce.count == nonceBytes, key.count == keyBytes, box.count >= tagBytes else { throw .malformed }
        let authKey = Salsa20.xsalsa20XOR([UInt8](repeating: 0, count: 32), nonce: nonce, key: key)
        let tag = Array(box[0..<tagBytes])
        let ciphertext = Array(box[tagBytes...])
        guard Poly1305.constantTimeEquals(Poly1305.tag(ciphertext, key: authKey), tag) else { throw .forged }
        return Salsa20.xsalsa20XOR(ciphertext, nonce: nonce, key: key, offset: 32)
    }
}

/// A Curve25519 key pair for one Access login in the system browser, and nothing else.
///
/// Made fresh from the system's secure random source for every login and never stored,
/// exported or reused: its base64url public key is the only identifier of the handover at
/// Cloudflare's relay, so a predictable or reused key would let someone else collect the
/// token (cloudflared, `token/encrypt.go`). The secret key never leaves this object and
/// lives in memory only while the login runs. Printing it shows no key.
public final class EphemeralKeyPair: Sendable, CustomStringConvertible {
    /// The 32-byte public key (X25519 of the secret key and the base point).
    public let publicKey: [UInt8]
    fileprivate let secretKey: [UInt8]

    /// A new key pair from `SecRandomCopyBytes` (Apple) or `SystemRandomNumberGenerator`
    /// (`getrandom` on Linux, which only the tests use).
    public convenience init() {
        self.init(secretKey: Self.randomBytes(NaClBox.keyBytes))
    }

    /// A key pair with a given secret key: for the tests' published vectors only.
    init(secretKey: [UInt8]) {
        precondition(secretKey.count == NaClBox.keyBytes)
        self.secretKey = secretKey
        publicKey = Curve25519.scalarMultBase(secretKey)
    }

    /// The public key as `cloudflared` sends it: base64url **with** padding (Go's
    /// `base64.URLEncoding`), 44 characters.
    public var publicKeyBase64URL: String {
        Data(publicKey).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    }

    public var description: String { "EphemeralKeyPair(<redacted>)" }

    static func randomBytes(_ count: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        #if canImport(Security)
        let status = bytes.withUnsafeMutableBytes { buffer -> OSStatus in
            guard let base = buffer.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, count, base)
        }
        precondition(status == errSecSuccess, "No secure random bytes")
        #else
        var generator = SystemRandomNumberGenerator()
        for index in bytes.indices { bytes[index] = generator.next() }
        #endif
        return bytes
    }
}
