import Foundation
import OpenTodoModel

/// An OpenTodo server version `major.minor.patch`.
///
/// Parsing is lenient, as server-contract.md section 1 requires: the binary reports
/// whatever was injected at build time (`v1.16.0`, `1.16.0`, `dev`, `dev+<commit>`). A
/// leading `v` is stripped; `X.Y.Z` may carry a `-prerelease` or `+build` suffix, which is
/// ignored for comparison. Anything else (`dev`, `dev+…`, `1.16`, empty) is not a version,
/// and neither is `0.0.0` (`0.0.0-dev` is the placeholder of untagged builds).
public struct ServerVersion: Sendable, Hashable, Comparable, Codable, CustomStringConvertible {
    public var major: Int
    public var minor: Int
    public var patch: Int

    public init(_ major: Int, _ minor: Int, _ patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    /// Parses a reported version; `nil` means "unknown version".
    public init?(parsing reported: String) {
        var text = Substring(reported.trimmingCharacters(in: .whitespacesAndNewlines))
        if text.first == "v" || text.first == "V" { text = text.dropFirst() }
        if let suffix = text.firstIndex(where: { $0 == "-" || $0 == "+" }) { text = text[..<suffix] }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 9, part.allSatisfy(\.isASCIIDigit), let number = Int(part) else {
                return nil
            }
            numbers.append(number)
        }
        guard numbers != [0, 0, 0] else { return nil }
        self.init(numbers[0], numbers[1], numbers[2])
    }

    public static func < (lhs: ServerVersion, rhs: ServerVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    /// The hard floor (server-contract.md, "Proposed minimum supported version"): the first
    /// release that serves the OpenAPI schema and the sync feature `invalid_ops`.
    public static let minimumSupported = ServerVersion(1, 6, 0)
    /// The version the client is built and tested against: the owner's installed server,
    /// whose schema is pinned in `openapi.yaml`.
    public static let testedBaseline = ServerVersion(1, 15, 0)
}

/// How a reported server version relates to what this client supports.
public enum ServerCompatibility: Sendable, Hashable {
    /// At or above the floor and not newer than the tested baseline. Between the floor and
    /// the baseline some fields may be missing; the client tolerates that.
    case supported(ServerVersion)
    /// Newer than the tested baseline. Within 1.x the API only grows, so this works; the
    /// app may mention that this server version is untested.
    case newerThanTested(ServerVersion)
    /// The server reported no parsable version (`dev`, a commit build). Not blocked:
    /// nothing is known to be missing.
    case unknown
}

extension ServerCompatibility {
    /// Checks the `version` from `GET /api/v1/health`.
    ///
    /// - Throws: `AppError.contract(serverVersion:minimumVersion:)` when the version is
    ///   below ``ServerVersion/minimumSupported``.
    public static func evaluate(
        reported: String?, minimum: ServerVersion = .minimumSupported, tested: ServerVersion = .testedBaseline
    ) throws(AppError) -> ServerCompatibility {
        guard let reported, let version = ServerVersion(parsing: reported) else { return .unknown }
        if version < minimum {
            throw AppError.contract(serverVersion: version.description, minimumVersion: minimum.description)
        }
        return version > tested ? .newerThanTested(version) : .supported(version)
    }
}
