import Foundation

/// A typed, opaque, String-backed identifier.
///
/// The phantom `Tag` keeps IDs of different kinds apart at compile time, so a
/// `TaskID` can never be passed where a `ProjectID` is expected.
///
/// Per docs/server-contract.md ("IDs"), server IDs are opaque strings of 1 to 64
/// characters from ASCII letters, digits and `. _ : @ + = ~ -` (UUIDs, `me`, derived
/// IDs). They are not `Foundation.UUID`s. Decoding accepts any string; use
/// ``isWellFormed`` before sending an ID, because the server rejects the whole sync
/// batch for a malformed one. Client-generated IDs (``generate()``) are lowercase
/// UUID v4 strings.
///
/// Encodes as a single JSON string, not as an object.
public struct Identifier<Tag>: RawRepresentable, Hashable, Sendable, Codable,
    Comparable, CustomStringConvertible, ExpressibleByStringLiteral
{
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    public init(stringLiteral value: String) {
        self.rawValue = value
    }

    /// A new, random, client-generated identifier (a lowercase UUID string).
    public static func generate() -> Identifier {
        Identifier(UUID().uuidString.lowercased())
    }

    public var description: String { rawValue }

    /// `true` when the ID is 1 to 64 characters from ASCII letters, digits and
    /// `. _ : @ + = ~ -`, the format the server accepts.
    public var isWellFormed: Bool {
        (1...64).contains(rawValue.utf8.count) && rawValue.utf8.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"):
                true
            default:
                Array("._:@+=~-".utf8).contains(byte)
            }
        }
    }

    public static func < (lhs: Identifier, rhs: Identifier) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.rawValue = try container.decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// Phantom tag for ``CommandID``.
public enum CommandTag {}
/// Phantom tag for ``SectionID`` (the section type is ``ProjectSection``).
public enum SectionTag {}
/// Phantom tag for ``LabelID`` (the label type is ``TaskLabel``).
public enum LabelTag {}
/// Phantom tag for ``UserID``.
public enum UserTag {}

/// Identifies a task.
public typealias TaskID = Identifier<TaskItem>
/// Identifies a project.
public typealias ProjectID = Identifier<Project>
/// Identifies a section inside a project.
public typealias SectionID = Identifier<SectionTag>
/// Identifies a label.
public typealias LabelID = Identifier<LabelTag>
/// Identifies a workspace (issue #196).
public typealias WorkspaceID = Identifier<Workspace>
/// Identifies an OpenTodo account on the server (`user.id` of `GET /api/v1/me`, a member's
/// `userId`, a task's `assignee_id`; issue #159). Not the app's local account ID.
public typealias UserID = Identifier<UserTag>
/// Identifies one user action (a `Command`, a `WatchCommand`).
///
/// Generated once by the client and kept stable across retries. The server
/// deduplicates sync operations by `(user, op id)` (server-contract.md, "Client ids
/// and idempotency"), and the iPhone drops duplicate Watch deliveries by this ID.
public typealias CommandID = Identifier<CommandTag>
