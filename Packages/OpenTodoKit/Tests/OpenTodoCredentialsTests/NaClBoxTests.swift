import Foundation
import Testing
@testable import OpenTodoCredentials

/// The hand-written NaCl box of the system-browser Access login (issue #115, owner decision
/// Q5), checked against published test vectors only:
///
/// - **RFC 7748** (X25519), section 5.2 (two scalar/u pairs, and the iterated test after 1
///   and 1,000 rounds) and section 6.1 (the Diffie-Hellman example).
///   <https://www.rfc-editor.org/rfc/rfc7748>
/// - **RFC 8439**, section 2.5.2 (Poly1305). <https://www.rfc-editor.org/rfc/rfc8439>
/// - **NaCl** (Bernstein, "Cryptography in NaCl", 2009), as shipped in libsodium 1.0.20's
///   `test/default`: `scalarmult`, `core1` and `core2` (HSalsa20), `onetimeauth`, `box`
///   (seal) and `box2` (open, small-order key). Byte for byte from
///   <https://github.com/jedisct1/libsodium/tree/1.0.20-RELEASE/test/default>; libsodium's
///   boxes carry 16 leading zero bytes (`crypto_box_BOXZEROBYTES`) that Go's layout, used
///   here and by `cloudflared`, leaves out.
@Suite("NaCl box (X25519, XSalsa20, Poly1305)")
struct NaClBoxTests {
    // MARK: RFC 7748

    @Test(
        "X25519, RFC 7748 section 5.2",
        arguments: [
            (
                "a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4",
                "e6db6867583030db3594c1a424b15f7c726624ec26b3353b10a903a6d0ab1c4c",
                "c3da55379de9c6908e94ea4df28d084f32eccf03491c71f754b4075577a28552"
            ),
            (
                // The u-coordinate has its top bit set: X25519 must ignore it.
                "4b66e9d4d1b4673c5ad22691957d6af5c11b6421e0ea01d42ca4169e7918ba0d",
                "e5210f12786811d3f4b7959d0538ae2c31dbe7106fc03c3efc4cd549c715a493",
                "95cbde9476e8907d7aade45cb4b873f88b595a68799fa152e6f8f7647aac7957"
            ),
        ])
    func x25519Vectors(scalar: String, u: String, expected: String) {
        #expect(hex(Curve25519.scalarMult(bytes(scalar), bytes(u))) == expected)
    }

    @Test("X25519 iterated, RFC 7748 section 5.2: after 1 and 1,000 iterations")
    func x25519Iterated() {
        var k = Curve25519.basePoint
        var u = Curve25519.basePoint
        for iteration in 1...1000 {
            let result = Curve25519.scalarMult(k, u)
            u = k
            k = result
            if iteration == 1 {
                #expect(hex(k) == "422c8e7a6227d7bca1350b3e2bb7279f7897b87bb6854b783c60e80311ae3079")
            }
        }
        #expect(hex(k) == "684cf59ba83309552800ef566f2f4d3c1c3887c49360e3875f2eb94d99532c51")
    }

    @Test("Diffie-Hellman, RFC 7748 section 6.1 (also NaCl's scalarmult vectors)")
    func diffieHellman() {
        #expect(hex(Curve25519.scalarMultBase(aliceSecret)) == hex(alicePublic))
        #expect(hex(Curve25519.scalarMultBase(bobSecret)) == hex(bobPublic))
        let shared = "4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742"
        #expect(hex(Curve25519.scalarMult(aliceSecret, bobPublic)) == shared)
        #expect(hex(Curve25519.scalarMult(bobSecret, alicePublic)) == shared)
    }

    // MARK: Salsa20 family

    @Test("HSalsa20, NaCl core1 and core2")
    func hsalsa20() {
        let shared = bytes("4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742")
        let firstKey = Salsa20.hsalsa20(key: shared, input: [UInt8](repeating: 0, count: 16))
        #expect(hex(firstKey) == "1b27556473e985d462cd51197a9a46c76009549eac6474f206c4ee0844f68389")
        let secondKey = Salsa20.hsalsa20(key: firstKey, input: Array(nonce[0..<16]))
        #expect(hex(secondKey) == "dc908dda0b9344a953629b733820778880f3ceb421bb61b91cbd4c3e66256ce4")
        // The box's shared key (crypto_box_beforenm) is core1's first key.
        #expect(hex((try? NaClBox.sharedKey(publicKey: bobPublic, secretKey: aliceSecret)) ?? []) == hex(firstKey))
    }

    @Test("The XSalsa20 stream continues across blocks and from any offset")
    func xsalsa20Offsets() {
        let key = bytes("1b27556473e985d462cd51197a9a46c76009549eac6474f206c4ee0844f68389")
        let zeros = [UInt8](repeating: 0, count: 300)
        let stream = Salsa20.xsalsa20XOR(zeros, nonce: nonce, key: key)
        for offset in [0, 1, 32, 63, 64, 65, 128, 200] {
            let part = Salsa20.xsalsa20XOR([UInt8](repeating: 0, count: 100), nonce: nonce, key: key, offset: offset)
            #expect(part == Array(stream[offset..<(offset + 100)]))
        }
        // XOR twice gives the message back.
        let message = Array("Dayline".utf8)
        #expect(Salsa20.xsalsa20XOR(Salsa20.xsalsa20XOR(message, nonce: nonce, key: key), nonce: nonce, key: key) == message)
    }

    // MARK: Poly1305

    @Test("Poly1305, RFC 8439 section 2.5.2")
    func poly1305RFC() {
        let key = bytes("85d6be7857556d337f4452fe42d506a80103808afb0db2fd4abff6af4149f51b")
        let tag = Poly1305.tag(Array("Cryptographic Forum Research Group".utf8), key: key)
        #expect(hex(tag) == "a8061dc1305136c6c22b8baf0c0127a9")
    }

    @Test("Poly1305, NaCl onetimeauth")
    func poly1305NaCl() {
        let key = bytes("eea6a7251c1e72916d11c2cb214d3c252539121d8e234e652d651fa4c8cff880")
        let box = bytes(boxVector)
        let tag = Poly1305.tag(Array(box[16...]), key: key)
        #expect(hex(tag) == "f3ffc7703f9400e52a7dfb4b3d3305d9")
        #expect(hex(tag) == hex(Array(box[0..<16])))
    }

    @Test("Poly1305 of the empty message and of exact 16-byte blocks")
    func poly1305Lengths() {
        // With r = 0 the tag is s, whatever the message (RFC 8439, section 2.5).
        let key = [UInt8](repeating: 0, count: 16) + (0..<16).map { UInt8($0) }
        for length in [0, 15, 16, 17, 32, 33] {
            #expect(Poly1305.tag([UInt8](repeating: 0xab, count: length), key: key) == Array(key[16...]))
        }
    }

    // MARK: Box

    @Test("Seal, NaCl box: Alice to Bob")
    func seal() throws {
        let box = try NaClBox.seal(bytes(message), nonce: nonce, recipientPublicKey: bobPublic, secretKey: aliceSecret)
        #expect(hex(box) == boxVector)
    }

    @Test("Open, NaCl box2: Bob opens Alice's box")
    func open() throws {
        let opened = try NaClBox.open(bytes(boxVector), nonce: nonce, senderPublicKey: alicePublic, secretKey: bobSecret)
        #expect(hex(opened) == message)
        let recipient = EphemeralKeyPair(secretKey: bobSecret)
        #expect(recipient.publicKey == bobPublic)
        #expect(try NaClBox.open(bytes(boxVector), nonce: nonce, senderPublicKey: alicePublic, recipient: recipient) == bytes(message))
    }

    @Test("A small-order public key is refused, NaCl box2")
    func smallOrder() {
        let small = bytes("e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800")
        #expect(throws: NaClBox.Failure.weakPublicKey) {
            try NaClBox.open(bytes(boxVector), nonce: nonce, senderPublicKey: small, secretKey: bobSecret)
        }
        #expect(throws: NaClBox.Failure.weakPublicKey) {
            try NaClBox.open(bytes(boxVector), nonce: nonce, senderPublicKey: [UInt8](repeating: 0, count: 32), secretKey: bobSecret)
        }
    }

    @Test("Any changed byte, another key or another nonce fails the tag")
    func forgery() {
        let box = bytes(boxVector)
        for index in [0, 15, 16, 80, box.count - 1] {
            var changed = box
            changed[index] ^= 0x01
            #expect(throws: NaClBox.Failure.forged) {
                try NaClBox.open(changed, nonce: nonce, senderPublicKey: alicePublic, secretKey: bobSecret)
            }
        }
        var otherNonce = nonce
        otherNonce[23] ^= 0x80
        #expect(throws: NaClBox.Failure.forged) {
            try NaClBox.open(box, nonce: otherNonce, senderPublicKey: alicePublic, secretKey: bobSecret)
        }
        let stranger = EphemeralKeyPair()
        #expect(throws: NaClBox.Failure.forged) {
            try NaClBox.open(box, nonce: nonce, senderPublicKey: alicePublic, recipient: stranger)
        }
        #expect(throws: NaClBox.Failure.forged) {
            try NaClBox.open(Array(box.dropLast()), nonce: nonce, senderPublicKey: alicePublic, secretKey: bobSecret)
        }
    }

    @Test("Wrong lengths are malformed, not a crash")
    func malformed() {
        #expect(throws: NaClBox.Failure.malformed) {
            try NaClBox.open(Array(repeating: 0, count: 15), nonce: nonce, senderPublicKey: alicePublic, secretKey: bobSecret)
        }
        #expect(throws: NaClBox.Failure.malformed) {
            try NaClBox.open(bytes(boxVector), nonce: Array(nonce.prefix(23)), senderPublicKey: alicePublic, secretKey: bobSecret)
        }
        #expect(throws: NaClBox.Failure.malformed) {
            try NaClBox.open(bytes(boxVector), nonce: nonce, senderPublicKey: Array(alicePublic.prefix(31)), secretKey: bobSecret)
        }
    }

    @Test("A tag-only box opens to an empty message")
    func emptyMessage() throws {
        let box = try NaClBox.seal([], nonce: nonce, recipientPublicKey: bobPublic, secretKey: aliceSecret)
        #expect(box.count == 16)
        #expect(try NaClBox.open(box, nonce: nonce, senderPublicKey: alicePublic, secretKey: bobSecret).isEmpty)
    }

    // MARK: Ephemeral key pairs

    @Test("Each key pair is new, its public key is base64url with padding, and it never prints")
    func ephemeralKeys() throws {
        let first = EphemeralKeyPair()
        let second = EphemeralKeyPair()
        #expect(first.publicKey != second.publicKey)
        #expect(first.publicKey.count == 32)
        #expect(first.publicKeyBase64URL.count == 44)
        #expect(first.publicKeyBase64URL.hasSuffix("="))
        #expect(!first.publicKeyBase64URL.contains("+") && !first.publicKeyBase64URL.contains("/"))
        #expect("\(first)" == "EphemeralKeyPair(<redacted>)")
        // A box sealed to it by another party opens.
        let sender = EphemeralKeyPair(secretKey: aliceSecret)
        let sealed = try NaClBox.seal(Array("hello".utf8), nonce: nonce, recipientPublicKey: first.publicKey, secretKey: aliceSecret)
        #expect(try NaClBox.open(sealed, nonce: nonce, senderPublicKey: sender.publicKey, recipient: first) == Array("hello".utf8))
    }

    @Test("Known public keys encode like Go's base64.URLEncoding")
    func publicKeyEncoding() {
        // Bob's public key has bytes that are '+' or '/' in standard base64.
        let pair = EphemeralKeyPair(secretKey: bobSecret)
        let standard = Data(pair.publicKey).base64EncodedString()
        #expect(pair.publicKeyBase64URL == standard.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_"))
        #expect(pair.publicKeyBase64URL == "3p7bfXt9wbTTW2HC7OQ1Nz-DQ8hbeGdNrfx-FG-IK08=")
    }
}

// MARK: - Vectors (NaCl, libsodium 1.0.20 test/default)

private let aliceSecret = bytes("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a")
private let alicePublic = bytes("8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a")
private let bobSecret = bytes("5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb")
private let bobPublic = bytes("de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f")
private let nonce = bytes("69696ee955b62b73cd62bda875fc73d68219e0036b7a0b37")
/// `box.c`'s message without its 32 leading zero bytes.
private let message =
    "be075fc53c81f2d5cf141316ebeb0c7b5228c52a4c62cbd44b66849b64244ffce5ecbaaf33bd751a1ac728d45e6c61296cdc3c01233561f41"
    + "db66cce314adb310e3be8250c46f06dceea3a7fa1348057e2f6556ad6b1318a024a838f21af1fde048977eb48f59ffd4924ca1c60902e52f0"
    + "a089bc76897040e082f937763848645e0705"
/// `box.exp` (and `box2.c`'s input without its 16 leading zero bytes): tag, then ciphertext.
private let boxVector =
    "f3ffc7703f9400e52a7dfb4b3d3305d98e993b9f48681273c29650ba32fc76ce48332ea7164d96a4476fb8c531a1186ac0dfc17c98dce87b4"
    + "da7f011ec48c97271d2c20f9b928fe2270d6fb863d51738b48eeee314a7cc8ab932164548e526ae90224368517acfeabd6bb3732bc0e9da9"
    + "9832b61ca01b6de56244a9e88d5f9b37973f622a43d14a6599b1f654cb45a74e355a5"

private func bytes(_ hex: String) -> [UInt8] {
    var result: [UInt8] = []
    var index = hex.startIndex
    while index < hex.endIndex {
        let next = hex.index(index, offsetBy: 2)
        result.append(UInt8(hex[index..<next], radix: 16) ?? 0)
        index = next
    }
    return result
}

private func hex(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
}
