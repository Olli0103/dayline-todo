import CryptoKit
import Foundation

// The wire format of Labs access (docs/labs-access.md): the request code an installation
// shows, the unlock code the owner signs for it, and the check of that signature.
//
// This file is compiled twice: into the app, and into the owner's signing tool
// (scripts/labs/labs-sign), so both always agree on the format. It therefore uses only
// Foundation and CryptoKit, and it only verifies: nothing here can sign, and the app
// holds no private key.

/// Base32 (RFC 4648 alphabet, no padding): what request and unlock codes are written in.
/// Reading ignores case, spaces, line breaks and dashes, and takes `0` for `O` and `1` for
/// `I`, so a code survives being typed or wrapped by a mail program.
enum LabsBase32 {
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".utf8)

    static func encode(_ data: Data) -> String {
        var output: [UInt8] = []
        var buffer: UInt32 = 0
        var bits = 0
        for byte in data {
            buffer = (buffer << 8) | UInt32(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                output.append(alphabet[Int((buffer >> UInt32(bits)) & 31)])
            }
            buffer &= (1 << UInt32(bits)) - 1
        }
        if bits > 0 {
            output.append(alphabet[Int((buffer << UInt32(5 - bits)) & 31)])
        }
        return String(decoding: output, as: UTF8.self)
    }

    /// `nil` when `text` holds anything but Base32 and separators, or leftover bits that
    /// are not zero.
    static func decode(_ text: String) -> Data? {
        var output = Data()
        var buffer: UInt32 = 0
        var bits = 0
        for scalar in text.unicodeScalars {
            if scalar.properties.isWhitespace || scalar == "-" { continue }
            let value: UInt32
            switch scalar {
            case "A"..."Z": value = scalar.value - 65
            case "a"..."z": value = scalar.value - 97
            case "2"..."7": value = scalar.value - 50 + 26
            case "0": value = 14  // O
            case "1": value = 8  // I
            default: return nil
            }
            buffer = (buffer << 5) | value
            bits += 5
            if bits >= 8 {
                bits -= 8
                output.append(UInt8((buffer >> UInt32(bits)) & 0xFF))
                buffer &= (1 << UInt32(bits)) - 1
            }
        }
        return buffer == 0 ? output : nil
    }
}

/// The request code of one installation: random bytes made on the device the first time
/// Labs is revealed there. An unlock code is signed for exactly one request code.
struct LabsChallenge: Equatable, Sendable {
    static let byteCount = 10

    let bytes: Data

    init?(bytes: Data) {
        guard bytes.count == Self.byteCount else { return nil }
        self.bytes = bytes
    }

    /// From what a tester sent, in any grouping or case.
    init?(text: String) {
        guard let bytes = LabsBase32.decode(text) else { return nil }
        self.init(bytes: bytes)
    }

    /// A new one from the system's random number generator.
    static func random() -> LabsChallenge {
        var generator = SystemRandomNumberGenerator()
        let bytes = Data((0..<byteCount).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
        return LabsChallenge(fixedLength: bytes)
    }

    private init(fixedLength bytes: Data) {
        self.bytes = bytes
    }

    /// Sixteen characters in groups of four: `ABCD-EFGH-IJKL-MNOP`.
    var text: String { LabsBase32.grouped(LabsBase32.encode(bytes), by: 4) }
}

extension LabsBase32 {
    static func grouped(_ text: String, by size: Int) -> String {
        var groups: [Substring] = []
        var rest = Substring(text)
        while !rest.isEmpty {
            groups.append(rest.prefix(size))
            rest = rest.dropFirst(size)
        }
        return groups.joined(separator: "-")
    }
}

/// What an unlock code opens. A bit per Labs feature, so a tester gets only what the
/// owner chose.
struct LabsFeatures: OptionSet, Sendable {
    let rawValue: UInt8

    /// More than one server and account at once.
    static let multiServer = LabsFeatures(rawValue: 1 << 0)

    static let all: LabsFeatures = [.multiServer]
}

/// The owner's public key, as the build is provisioned with it (Info.plist key
/// `DaylineLabsPublicKey`, from the untracked Config/Labs.xcconfig): a P-256 key in
/// compressed form, 33 bytes as 66 hexadecimal digits.
struct LabsPublicKey: Sendable {
    let key: P256.Signing.PublicKey

    init(key: P256.Signing.PublicKey) {
        self.key = key
    }

    /// `nil` for an empty or malformed value: such a build has no Labs.
    init?(configuration: String) {
        let hex = configuration.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hex.count == 66, let bytes = Self.bytes(hex: hex),
            let key = try? P256.Signing.PublicKey(compressedRepresentation: bytes)
        else { return nil }
        self.key = key
    }

    /// The value to write into Config/Labs.xcconfig.
    var configuration: String {
        key.compressedRepresentation.map { String(format: "%02x", $0) }.joined()
    }

    private static func bytes(hex: String) -> Data? {
        var bytes = Data()
        var digits = hex.unicodeScalars.makeIterator()
        while let high = digits.next() {
            guard let low = digits.next(), let byte = UInt8(String(high) + String(low), radix: 16) else { return nil }
            bytes.append(byte)
        }
        return bytes
    }
}

/// An unlock code: what it grants, until when, and the owner's signature over that and
/// the request code of the installation it was made for.
///
/// Layout, Base32 of 70 bytes: version (1), expiry in seconds since 1970 (4, big-endian),
/// features (1), ECDSA P-256 signature over SHA-256 (64, r ‖ s). The request code is not
/// part of the code; it is part of what is signed (``signedMessage(challenge:expires:features:)``),
/// so a code checks out only on the installation that showed that request code.
struct LabsUnlockCode: Equatable, Sendable {
    static let version: UInt8 = 1
    private static let payloadByteCount = 6
    private static let signatureByteCount = 64
    private static let domain = Data("dayline-labs-unlock-v1\u{0}".utf8)

    /// To the second: the code holds whole seconds.
    let expires: Date
    let features: LabsFeatures
    let signature: Data

    init(expires: Date, features: LabsFeatures, signature: Data) {
        self.expires = Date(timeIntervalSince1970: Double(Self.seconds(expires)))
        self.features = features
        self.signature = signature
    }

    /// `nil` when `text` is not a whole code of this version.
    init?(text: String) {
        guard let bytes = LabsBase32.decode(text),
            bytes.count == Self.payloadByteCount + Self.signatureByteCount
        else { return nil }
        let payload = [UInt8](bytes.prefix(Self.payloadByteCount))
        guard payload[0] == Self.version else { return nil }
        let seconds = payload[1...4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        self.expires = Date(timeIntervalSince1970: Double(seconds))
        self.features = LabsFeatures(rawValue: payload[5])
        self.signature = Data(bytes.suffix(Self.signatureByteCount))
    }

    /// The code as the owner sends it: 112 characters in groups of eight.
    var text: String {
        LabsBase32.grouped(LabsBase32.encode(Self.payload(expires: expires, features: features) + signature), by: 8)
    }

    /// The bytes the owner signs: a fixed prefix, the request code, then version, expiry
    /// and features as in the code.
    static func signedMessage(challenge: LabsChallenge, expires: Date, features: LabsFeatures) -> Data {
        domain + challenge.bytes + payload(expires: expires, features: features)
    }

    /// Whether the owner signed this code for `challenge`. Says nothing about the expiry.
    func isSigned(for challenge: LabsChallenge, by publicKey: LabsPublicKey) -> Bool {
        guard let signature = try? P256.Signing.ECDSASignature(rawRepresentation: signature) else { return false }
        let message = Self.signedMessage(challenge: challenge, expires: expires, features: features)
        return publicKey.key.isValidSignature(signature, for: message)
    }

    private static func seconds(_ date: Date) -> UInt32 {
        UInt32(max(0, min(date.timeIntervalSince1970.rounded(.down), Double(UInt32.max))))
    }

    private static func payload(expires: Date, features: LabsFeatures) -> Data {
        let seconds = seconds(expires)
        return Data([
            version,
            UInt8(truncatingIfNeeded: seconds >> 24), UInt8(truncatingIfNeeded: seconds >> 16),
            UInt8(truncatingIfNeeded: seconds >> 8), UInt8(truncatingIfNeeded: seconds),
            features.rawValue,
        ])
    }
}
