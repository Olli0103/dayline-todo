/// Salsa20/20, HSalsa20 and XSalsa20 (Bernstein, "The Salsa20 family of stream ciphers";
/// "Extending the Salsa20 nonce"), for the NaCl box of the system-browser Access login
/// (mode T, issue #115).
///
/// Only additions, XORs and fixed rotations on 32-bit words: no table lookups and no
/// branches on key or message bytes. Checked against NaCl's `core1`, `core2` (HSalsa20) and
/// `box` vectors (Tests/OpenTodoCredentialsTests/NaClBoxTests.swift).
enum Salsa20 {
    /// "expand 32-byte k", the constant of the 256-bit key setup.
    private static let sigma: [UInt32] = [0x6170_7865, 0x3320_646e, 0x7962_2d32, 0x6b20_6574]

    /// The 20 rounds on a 16-word state, in place.
    private static func rounds(_ x: inout [UInt32]) {
        @inline(__always) func rotl(_ v: UInt32, _ c: UInt32) -> UInt32 { (v &<< c) | (v &>> (32 &- c)) }
        for _ in 0..<10 {
            // Column round.
            x[4] ^= rotl(x[0] &+ x[12], 7)
            x[8] ^= rotl(x[4] &+ x[0], 9)
            x[12] ^= rotl(x[8] &+ x[4], 13)
            x[0] ^= rotl(x[12] &+ x[8], 18)
            x[9] ^= rotl(x[5] &+ x[1], 7)
            x[13] ^= rotl(x[9] &+ x[5], 9)
            x[1] ^= rotl(x[13] &+ x[9], 13)
            x[5] ^= rotl(x[1] &+ x[13], 18)
            x[14] ^= rotl(x[10] &+ x[6], 7)
            x[2] ^= rotl(x[14] &+ x[10], 9)
            x[6] ^= rotl(x[2] &+ x[14], 13)
            x[10] ^= rotl(x[6] &+ x[2], 18)
            x[3] ^= rotl(x[15] &+ x[11], 7)
            x[7] ^= rotl(x[3] &+ x[15], 9)
            x[11] ^= rotl(x[7] &+ x[3], 13)
            x[15] ^= rotl(x[11] &+ x[7], 18)
            // Row round.
            x[1] ^= rotl(x[0] &+ x[3], 7)
            x[2] ^= rotl(x[1] &+ x[0], 9)
            x[3] ^= rotl(x[2] &+ x[1], 13)
            x[0] ^= rotl(x[3] &+ x[2], 18)
            x[6] ^= rotl(x[5] &+ x[4], 7)
            x[7] ^= rotl(x[6] &+ x[5], 9)
            x[4] ^= rotl(x[7] &+ x[6], 13)
            x[5] ^= rotl(x[4] &+ x[7], 18)
            x[11] ^= rotl(x[10] &+ x[9], 7)
            x[8] ^= rotl(x[11] &+ x[10], 9)
            x[9] ^= rotl(x[8] &+ x[11], 13)
            x[10] ^= rotl(x[9] &+ x[8], 18)
            x[12] ^= rotl(x[15] &+ x[14], 7)
            x[13] ^= rotl(x[12] &+ x[15], 9)
            x[14] ^= rotl(x[13] &+ x[12], 13)
            x[15] ^= rotl(x[14] &+ x[13], 18)
        }
    }

    /// The input state: constants on the diagonal, the key around them, the 16-byte input
    /// (nonce and counter, or HSalsa20's nonce prefix) in the middle.
    private static func state(key: [UInt8], input: [UInt8]) -> [UInt32] {
        precondition(key.count == 32 && input.count == 16)
        var x = [UInt32](repeating: 0, count: 16)
        for i in 0..<4 {
            x[5 * i] = sigma[i]
            x[1 + i] = load32(key, 4 * i)
            x[6 + i] = load32(input, 4 * i)
            x[11 + i] = load32(key, 16 + 4 * i)
        }
        return x
    }

    /// One 64-byte Salsa20 block (`crypto_core_salsa20`).
    static func block(key: [UInt8], input: [UInt8]) -> [UInt8] {
        let start = state(key: key, input: input)
        var x = start
        rounds(&x)
        var out = [UInt8](repeating: 0, count: 64)
        for i in 0..<16 { store32(x[i] &+ start[i], into: &out, at: 4 * i) }
        return out
    }

    /// HSalsa20 (`crypto_core_hsalsa20`): a 32-byte key derived from `key` and a 16-byte input.
    static func hsalsa20(key: [UInt8], input: [UInt8]) -> [UInt8] {
        var x = state(key: key, input: input)
        rounds(&x)
        var out = [UInt8](repeating: 0, count: 32)
        for (slot, word) in [0, 5, 10, 15, 6, 7, 8, 9].enumerated() {
            store32(x[word], into: &out, at: 4 * slot)
        }
        return out
    }

    /// XSalsa20 key stream XORed into `message` (`crypto_stream_xsalsa20_xor`), starting at
    /// byte `offset` of the stream. The nonce is 24 bytes: its first 16 derive the subkey
    /// (HSalsa20), its last 8 are the Salsa20 nonce; the block counter starts at 0.
    static func xsalsa20XOR(_ message: [UInt8], nonce: [UInt8], key: [UInt8], offset: Int = 0) -> [UInt8] {
        precondition(nonce.count == 24 && offset >= 0)
        let subkey = hsalsa20(key: key, input: Array(nonce[0..<16]))
        var input = Array(nonce[16..<24]) + [UInt8](repeating: 0, count: 8)
        var out = message
        var position = 0
        var counter = UInt64(offset / 64)
        var skip = offset % 64
        while position < message.count {
            for i in 0..<8 { input[8 + i] = UInt8(truncatingIfNeeded: counter >> (8 * UInt64(i))) }
            let stream = block(key: subkey, input: input)
            while skip < 64 && position < message.count {
                out[position] ^= stream[skip]
                skip += 1
                position += 1
            }
            skip = 0
            counter &+= 1
        }
        return out
    }

    static func load32(_ bytes: [UInt8], _ index: Int) -> UInt32 {
        UInt32(bytes[index]) | UInt32(bytes[index + 1]) << 8 | UInt32(bytes[index + 2]) << 16
            | UInt32(bytes[index + 3]) << 24
    }

    static func store32(_ value: UInt32, into bytes: inout [UInt8], at index: Int) {
        for i in 0..<4 { bytes[index + i] = UInt8(truncatingIfNeeded: value >> (8 * UInt32(i))) }
    }
}
