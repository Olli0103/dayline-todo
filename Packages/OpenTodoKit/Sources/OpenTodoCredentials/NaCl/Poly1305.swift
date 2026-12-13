/// Poly1305 (Bernstein, "The Poly1305-AES message-authentication code"; RFC 8439, section
/// 2.5), the one-time authenticator of the NaCl box (`crypto_onetimeauth_poly1305`).
///
/// The 32-bit "donna" layout (Andrew Moon, poly1305-donna, public domain): five 26-bit limbs
/// with 64-bit products, and a final reduction that selects with a mask instead of a branch.
/// Checked against RFC 8439, section 2.5.2, and NaCl's `onetimeauth` vector
/// (Tests/OpenTodoCredentialsTests/NaClBoxTests.swift).
enum Poly1305 {
    /// The 16-byte tag of `message` under the one-time `key` (32 bytes: r, then s).
    static func tag(_ message: [UInt8], key: [UInt8]) -> [UInt8] {
        precondition(key.count == 32)
        let load = Salsa20.load32
        let r0 = load(key, 0) & 0x3ff_ffff
        let r1 = (load(key, 3) >> 2) & 0x3ff_ff03
        let r2 = (load(key, 6) >> 4) & 0x3ff_c0ff
        let r3 = (load(key, 9) >> 6) & 0x3f0_3fff
        let r4 = (load(key, 12) >> 8) & 0x00f_ffff
        let s1 = r1 &* 5
        let s2 = r2 &* 5
        let s3 = r3 &* 5
        let s4 = r4 &* 5
        var h0: UInt32 = 0
        var h1: UInt32 = 0
        var h2: UInt32 = 0
        var h3: UInt32 = 0
        var h4: UInt32 = 0

        var offset = 0
        while offset < message.count {
            var block = [UInt8](repeating: 0, count: 16)
            let length = min(16, message.count - offset)
            for i in 0..<length { block[i] = message[offset + i] }
            let hibit: UInt32
            if length == 16 {
                hibit = 1 << 24
            } else {
                // The last, short block: a 1 byte after the message, then zeros.
                block[length] = 1
                hibit = 0
            }
            offset += length

            h0 &+= load(block, 0) & 0x3ff_ffff
            h1 &+= (load(block, 3) >> 2) & 0x3ff_ffff
            h2 &+= (load(block, 6) >> 4) & 0x3ff_ffff
            h3 &+= (load(block, 9) >> 6) & 0x3ff_ffff
            h4 &+= (load(block, 12) >> 8) | hibit

            func mul(_ a: UInt32, _ b: UInt32) -> UInt64 { UInt64(a) &* UInt64(b) }
            let d0 = mul(h0, r0) &+ mul(h1, s4) &+ mul(h2, s3) &+ mul(h3, s2) &+ mul(h4, s1)
            var d1 = mul(h0, r1) &+ mul(h1, r0) &+ mul(h2, s4) &+ mul(h3, s3) &+ mul(h4, s2)
            var d2 = mul(h0, r2) &+ mul(h1, r1) &+ mul(h2, r0) &+ mul(h3, s4) &+ mul(h4, s3)
            var d3 = mul(h0, r3) &+ mul(h1, r2) &+ mul(h2, r1) &+ mul(h3, r0) &+ mul(h4, s4)
            var d4 = mul(h0, r4) &+ mul(h1, r3) &+ mul(h2, r2) &+ mul(h3, r1) &+ mul(h4, r0)

            var c = UInt32(truncatingIfNeeded: d0 >> 26)
            h0 = UInt32(truncatingIfNeeded: d0) & 0x3ff_ffff
            d1 &+= UInt64(c)
            c = UInt32(truncatingIfNeeded: d1 >> 26)
            h1 = UInt32(truncatingIfNeeded: d1) & 0x3ff_ffff
            d2 &+= UInt64(c)
            c = UInt32(truncatingIfNeeded: d2 >> 26)
            h2 = UInt32(truncatingIfNeeded: d2) & 0x3ff_ffff
            d3 &+= UInt64(c)
            c = UInt32(truncatingIfNeeded: d3 >> 26)
            h3 = UInt32(truncatingIfNeeded: d3) & 0x3ff_ffff
            d4 &+= UInt64(c)
            c = UInt32(truncatingIfNeeded: d4 >> 26)
            h4 = UInt32(truncatingIfNeeded: d4) & 0x3ff_ffff
            h0 &+= c &* 5
            c = h0 >> 26
            h0 &= 0x3ff_ffff
            h1 &+= c
        }

        // Fully carry h.
        var c = h1 >> 26
        h1 &= 0x3ff_ffff
        h2 &+= c
        c = h2 >> 26
        h2 &= 0x3ff_ffff
        h3 &+= c
        c = h3 >> 26
        h3 &= 0x3ff_ffff
        h4 &+= c
        c = h4 >> 26
        h4 &= 0x3ff_ffff
        h0 &+= c &* 5
        c = h0 >> 26
        h0 &= 0x3ff_ffff
        h1 &+= c

        // g = h + -p; keep g when h >= p, selected with a mask.
        var g0 = h0 &+ 5
        c = g0 >> 26
        g0 &= 0x3ff_ffff
        var g1 = h1 &+ c
        c = g1 >> 26
        g1 &= 0x3ff_ffff
        var g2 = h2 &+ c
        c = g2 >> 26
        g2 &= 0x3ff_ffff
        var g3 = h3 &+ c
        c = g3 >> 26
        g3 &= 0x3ff_ffff
        var g4 = h4 &+ c &- (1 << 26)

        var mask = (g4 >> 31) &- 1
        g0 &= mask
        g1 &= mask
        g2 &= mask
        g3 &= mask
        g4 &= mask
        mask = ~mask
        h0 = (h0 & mask) | g0
        h1 = (h1 & mask) | g1
        h2 = (h2 & mask) | g2
        h3 = (h3 & mask) | g3
        h4 = (h4 & mask) | g4

        // h mod 2^128, then + s.
        let w0 = h0 | (h1 &<< 26)
        let w1 = (h1 >> 6) | (h2 &<< 20)
        let w2 = (h2 >> 12) | (h3 &<< 14)
        let w3 = (h3 >> 18) | (h4 &<< 8)
        var f = UInt64(w0) &+ UInt64(load(key, 16))
        var out = [UInt8](repeating: 0, count: 16)
        Salsa20.store32(UInt32(truncatingIfNeeded: f), into: &out, at: 0)
        f = UInt64(w1) &+ UInt64(load(key, 20)) &+ (f >> 32)
        Salsa20.store32(UInt32(truncatingIfNeeded: f), into: &out, at: 4)
        f = UInt64(w2) &+ UInt64(load(key, 24)) &+ (f >> 32)
        Salsa20.store32(UInt32(truncatingIfNeeded: f), into: &out, at: 8)
        f = UInt64(w3) &+ UInt64(load(key, 28)) &+ (f >> 32)
        Salsa20.store32(UInt32(truncatingIfNeeded: f), into: &out, at: 12)
        return out
    }

    /// Compares two tags in time that depends only on their length.
    static func constantTimeEquals(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return false }
        var difference: UInt8 = 0
        for i in 0..<a.count { difference |= a[i] ^ b[i] }
        return difference == 0
    }
}
