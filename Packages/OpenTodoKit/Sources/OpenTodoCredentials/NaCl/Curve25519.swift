/// X25519 (RFC 7748, section 5): Diffie-Hellman on Curve25519, for the NaCl box of the
/// system-browser Access login (mode T, issue #115; docs/cloudflare.md, "Mode T in the app").
///
/// A Swift port of TweetNaCl's `crypto_scalarmult` (Bernstein, van Gastel, Janssen, Lange,
/// Schwabe, Smetsers, "TweetNaCl: a crypto library in 100 tweets", public domain). Field
/// elements are 16 signed 16-bit limbs in 64-bit lanes. Every step runs the same operations
/// whatever the key: the ladder swaps with a mask (``conditionalSwap(_:_:_:)``), never with a
/// branch on secret bits, and only loop indices decide branches.
///
/// Checked against RFC 7748 sections 5.2 and 6.1 and NaCl's `scalarmult` vectors
/// (Tests/OpenTodoCredentialsTests/NaClBoxTests.swift).
enum Curve25519 {
    /// A field element mod 2^255 - 19: 16 limbs of 16 bits (radix 2^16), in signed lanes so
    /// a subtraction can go below zero until the next carry.
    typealias FieldElement = SIMD16<Int64>

    /// The u-coordinate of the base point, 9 (RFC 7748, section 4.1).
    static let basePoint: [UInt8] = [9] + [UInt8](repeating: 0, count: 31)

    /// X25519(scalar, u): 32 bytes each, little-endian (RFC 7748, section 5). The scalar is
    /// clamped and the top bit of `u` is ignored, as the RFC requires.
    static func scalarMult(_ scalar: [UInt8], _ u: [UInt8]) -> [UInt8] {
        precondition(scalar.count == 32 && u.count == 32)
        var z = scalar
        z[31] = (z[31] & 127) | 64
        z[0] &= 248
        let x = unpack(u)
        var a = FieldElement()
        var b = x
        var c = FieldElement()
        var d = FieldElement()
        a[0] = 1
        d[0] = 1
        var e = FieldElement()
        var f = FieldElement()
        for i in stride(from: 254, through: 0, by: -1) {
            let bit = Int64((z[i >> 3] >> UInt8(i & 7)) & 1)
            conditionalSwap(&a, &b, bit)
            conditionalSwap(&c, &d, bit)
            e = a &+ c
            a = a &- c
            c = b &+ d
            b = b &- d
            d = square(e)
            f = square(a)
            a = multiply(c, a)
            c = multiply(b, e)
            e = a &+ c
            a = a &- c
            b = square(a)
            c = d &- f
            a = multiply(c, a24)
            a = a &+ d
            c = multiply(c, a)
            a = multiply(d, f)
            d = multiply(b, x)
            b = square(e)
            conditionalSwap(&a, &b, bit)
            conditionalSwap(&c, &d, bit)
        }
        return pack(multiply(a, invert(c)))
    }

    /// X25519(scalar, 9): the public key of a secret key.
    static func scalarMultBase(_ scalar: [UInt8]) -> [UInt8] {
        scalarMult(scalar, basePoint)
    }

    // MARK: - Field arithmetic (TweetNaCl)

    /// (486662 - 2) / 4 = 121665 = 0xDB41 + 1 * 2^16 (TweetNaCl's `_121665`).
    private static let a24: FieldElement = {
        var value = FieldElement()
        value[0] = 0xDB41
        value[1] = 1
        return value
    }()

    /// Brings every limb back to 16 bits, folding the carry out of the top limb back in
    /// times 38 (2^256 = 38 mod p). TweetNaCl's `car25519`.
    private static func carry(_ o: inout FieldElement) {
        for i in 0..<16 {
            o[i] &+= 1 &<< 16
            let c = o[i] >> 16
            if i < 15 {
                o[i + 1] &+= c &- 1
            } else {
                o[0] &+= 38 &* (c &- 1)
            }
            o[i] &-= c &<< 16
        }
    }

    /// Swaps `p` and `q` when `bit` is 1 and leaves them when it is 0, without a branch.
    /// TweetNaCl's `sel25519`.
    static func conditionalSwap(_ p: inout FieldElement, _ q: inout FieldElement, _ bit: Int64) {
        let mask = FieldElement(repeating: ~(bit &- 1))
        let t = mask & (p ^ q)
        p ^= t
        q ^= t
    }

    private static func multiply(_ a: FieldElement, _ b: FieldElement) -> FieldElement {
        // Raw buffers instead of SIMD subscripts: the same arithmetic, but fast enough in the
        // unoptimised builds the tests run in.
        var o = FieldElement()
        withUnsafeBytes(of: a) { rawA in
            withUnsafeBytes(of: b) { rawB in
                withUnsafeTemporaryAllocation(of: Int64.self, capacity: 31) { t in
                    let x = rawA.assumingMemoryBound(to: Int64.self)
                    let y = rawB.assumingMemoryBound(to: Int64.self)
                    t.initialize(repeating: 0)
                    for i in 0..<16 {
                        let xi = x[i]
                        for j in 0..<16 {
                            t[i + j] &+= xi &* y[j]
                        }
                    }
                    withUnsafeMutableBytes(of: &o) { rawO in
                        let out = rawO.assumingMemoryBound(to: Int64.self)
                        for i in 0..<15 {
                            out[i] = t[i] &+ 38 &* t[i + 16]
                        }
                        out[15] = t[15]
                    }
                }
            }
        }
        carry(&o)
        carry(&o)
        return o
    }

    private static func square(_ a: FieldElement) -> FieldElement {
        multiply(a, a)
    }

    /// a^(p - 2) = a^-1 (Fermat). TweetNaCl's `inv25519`.
    private static func invert(_ input: FieldElement) -> FieldElement {
        var c = input
        for a in stride(from: 253, through: 0, by: -1) {
            c = square(c)
            if a != 2 && a != 4 { c = multiply(c, input) }
        }
        return c
    }

    private static func unpack(_ n: [UInt8]) -> FieldElement {
        var o = FieldElement()
        for i in 0..<16 {
            o[i] = Int64(n[2 * i]) + (Int64(n[2 * i + 1]) << 8)
        }
        o[15] &= 0x7fff
        return o
    }

    /// The canonical 32-byte encoding: fully reduced mod p, in constant time.
    /// TweetNaCl's `pack25519`.
    private static func pack(_ n: FieldElement) -> [UInt8] {
        var t = n
        carry(&t)
        carry(&t)
        carry(&t)
        for _ in 0..<2 {
            var m = FieldElement()
            m[0] = t[0] &- 0xffed
            for i in 1..<15 {
                m[i] = t[i] &- 0xffff &- ((m[i - 1] >> 16) & 1)
                m[i - 1] &= 0xffff
            }
            m[15] = t[15] &- 0x7fff &- ((m[14] >> 16) & 1)
            let borrow = (m[15] >> 16) & 1
            m[14] &= 0xffff
            conditionalSwap(&t, &m, 1 &- borrow)
        }
        var out = [UInt8](repeating: 0, count: 32)
        for i in 0..<16 {
            out[2 * i] = UInt8(truncatingIfNeeded: t[i])
            out[2 * i + 1] = UInt8(truncatingIfNeeded: t[i] >> 8)
        }
        return out
    }
}
