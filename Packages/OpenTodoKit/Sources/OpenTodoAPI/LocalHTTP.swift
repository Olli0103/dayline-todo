import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// The explicit addresses to which Dayline may send an OpenTodo token over HTTP.
/// Check the typed authority before Foundation can decode escapes or map an IDN to ASCII.
public enum LocalHTTP {
    public static func allows(_ address: String) -> Bool {
        guard address.prefix(7).lowercased() == "http://" else { return false }
        let authority = address.dropFirst(7).prefix { !"/?#".contains($0) }
        let host: Substring
        if authority.first == "[", let end = authority.firstIndex(of: "]") {
            host = authority[...end]
        } else {
            host = authority.prefix { $0 != ":" }
        }
        let port = authority.dropFirst(host.count)
        guard port.isEmpty || (port.first == ":" && validPort(port.dropFirst())) else { return false }

        if host.hasPrefix("[") && host.hasSuffix("]") {
            return localIPv6(String(host.dropFirst().dropLast()))
        }
        if host.utf8.allSatisfy({ $0 < 128 }), host.lowercased() == "localhost" { return true }
        if host.lowercased().hasSuffix(".local") {
            // Validate both the spelling and the DNS labels after IDNA conversion.
            guard host.unicodeScalars.allSatisfy({ !$0.isASCII || $0.isASCIIAlphanumeric || $0 == "-" || $0 == "." }),
                let dns = URLComponents(string: address)?.encodedHost?.lowercased(),
                dns.hasSuffix(".local"), dns.utf8.count <= 253
            else { return false }
            return dns.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
                (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-"
                    && label.unicodeScalars.allSatisfy { $0.isASCIIAlphanumeric || $0 == "-" }
            }
        }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        let bytes = parts.compactMap { part -> UInt8? in
            guard let byte = UInt8(part), String(byte) == part else { return nil }
            return byte
        }
        guard bytes.count == 4 else { return false }
        return bytes[0] == 10 || bytes[0] == 127 || (bytes[0] == 172 && (16...31).contains(bytes[1]))
            || (bytes[0] == 192 && bytes[1] == 168)
    }

    private static func validPort(_ port: Substring) -> Bool {
        guard let number = UInt16(port), number > 0 else { return false }
        return port.utf8.allSatisfy { (48...57).contains($0) }
    }

    private static func localIPv6(_ literal: String) -> Bool {
        let parts = literal.components(separatedBy: "%25")
        guard parts.count <= 2, !literal.utf8.contains(0) else { return false }
        var parsed = in6_addr()
        guard inet_pton(AF_INET6, parts[0], &parsed) == 1 else { return false }
        return withUnsafeBytes(of: parsed) { bytes in
            let linkLocal = bytes[0] == 0xfe && bytes[1] & 0xc0 == 0x80
            if parts.count == 2 {
                let zone = parts[1]
                return linkLocal && !zone.isEmpty
                    && zone.unicodeScalars.allSatisfy { $0.isASCIIAlphanumeric || "-._~".unicodeScalars.contains($0) }
            }
            return linkLocal || bytes[0] & 0xfe == 0xfc || (bytes.dropLast().allSatisfy { $0 == 0 } && bytes.last == 1)
        }
    }
}
