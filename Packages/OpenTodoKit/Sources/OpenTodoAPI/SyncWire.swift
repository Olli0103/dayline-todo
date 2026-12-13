import Foundation

// `POST /api/v1/sync` envelope (docs/server-contract.md, section 5; upstream docs/sync.md).
// Only the envelope is typed. An op's `value` is any JSON value of the field's kind and is
// kept as ``JSONValue``: the op schema is the sync engine's business (WP-30), not this
// module's. Of `memberships` the project ID, the caller's role, the owner and each
// member's ID, name and role are decoded (issue #159); member e-mail addresses are personal
// data the client does not need and are never decoded. Of `workspaces` the directory
// entries are decoded (issue #196): a directory for partitioning the UI, not a sync scope.

/// Any JSON value.
public enum JSONValue: Sendable, Hashable, Codable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let value = try? c.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? c.decode(Double.self) {
            self = .number(value)
        } else if let value = try? c.decode(String.self) {
            self = .string(value)
        } else if let value = try? c.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try c.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case let .bool(value): try c.encode(value)
        case let .number(value): try c.encode(value)
        case let .string(value): try c.encode(value)
        case let .array(value): try c.encode(value)
        case let .object(value): try c.encode(value)
        }
    }
}

/// One field-level operation.
public struct SyncOp: Sendable, Hashable, Codable {
    /// UUID v4, generated once by the client and never changed.
    public var id: String
    public var entity: String
    public var entityId: String
    public var field: String
    public var value: JSONValue
    /// Hybrid logical clock, Unix milliseconds.
    public var ts: Int64
    public var device: String
    /// Served ops only; ignored on input.
    public var actor: String?
    /// Served ops only.
    public var seq: Int64?

    public init(
        id: String, entity: String, entityId: String, field: String, value: JSONValue, ts: Int64,
        device: String, actor: String? = nil, seq: Int64? = nil
    ) {
        self.id = id
        self.entity = entity
        self.entityId = entityId
        self.field = field
        self.value = value
        self.ts = ts
        self.device = device
        self.actor = actor
        self.seq = seq
    }
}

/// The request body of one exchange.
public struct SyncRequest: Sendable, Hashable, Encodable {
    public var device: String
    public var cursor: Int64
    public var ops: [SyncOp]
    public var features: [String]?
    public var backfillAck: Int64?
    /// Minutes east of UTC, −840…840.
    public var tzOffset: Int?

    public init(
        device: String, cursor: Int64, ops: [SyncOp], features: [String]? = nil, backfillAck: Int64? = nil,
        tzOffset: Int? = nil
    ) {
        self.device = device
        self.cursor = cursor
        self.ops = ops
        self.features = features
        self.backfillAck = backfillAck
        self.tzOffset = tzOffset
    }
}

/// The response of one exchange. Fields a v1.15.0 server may omit are optional.
public struct SyncResponse: Sendable, Hashable, Decodable {
    public struct Rejection: Sendable, Hashable, Decodable {
        public var id: String
        /// An open set (`forbidden`, `clock_skew`, `invalid`, `unknown_field`, …).
        public var reason: String
        public var serverTime: Int64?
    }

    public struct Purge: Sendable, Hashable, Decodable {
        public var entity: String
        public var entityId: String
    }

    /// One entry of `memberships`: a shared project the caller belongs to.
    ///
    /// Source: upstream docs/sync.md v1.15.0, "Exchange" (`"memberships": [ { "projectId":
    /// "…", "role": "editor", "ownerId": "…", "members": [ … ] } ]`) and "Sharing scopes"
    /// ("Every exchange returns the caller's `memberships`; a device purges a project (and
    /// its tasks) that it knew as shared and that is no longer listed"); pinned
    /// openapi.yaml v1.15.0, `postSync` 200: `memberships[]` with `projectId`, `role`,
    /// `ownerId`, `members`, `grants`, none of them required (example: `"memberships": []`).
    ///
    /// Teams (issue #159): `ownerId` and `members` are decoded too, each member with
    /// `userId`, `name` and `role` only. A member's `email` (upstream
    /// internal/sync/members.go v1.15.0, `Member`) is never decoded: it is not a key of
    /// ``Member``, so it is dropped while decoding and never stored or logged
    /// (docs/server-contract.md, "Teams"). `avatarVersion` (issue #397) is the version of
    /// the member's profile picture, left out for a member without one (upstream
    /// internal/sync/members.go v1.15.0, `omitempty`). `via` and `grants` are not decoded.
    /// A value of an unexpected type reads as absent.
    public struct Membership: Sendable, Hashable, Decodable {
        /// One entry of `members`. No `email`, on purpose.
        public struct Member: Sendable, Hashable, Decodable {
            public var userId: String?
            /// The display name; may be empty (upstream shows the email then, this client
            /// a neutral placeholder).
            public var name: String?
            /// `owner`, `admin`, `editor` or `viewer`; an open set.
            public var role: String?
            /// The version of the member's profile picture; absent (or 0) without one.
            public var avatarVersion: Int?

            public init(userId: String?, name: String?, role: String?, avatarVersion: Int? = nil) {
                self.userId = userId
                self.name = name
                self.role = role
                self.avatarVersion = avatarVersion
            }

            enum CodingKeys: String, CodingKey {
                case userId, name, role, avatarVersion
            }

            public init(from decoder: any Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                userId = try? c.decodeIfPresent(String.self, forKey: .userId)
                name = try? c.decodeIfPresent(String.self, forKey: .name)
                role = try? c.decodeIfPresent(String.self, forKey: .role)
                avatarVersion = try? c.decodeIfPresent(Int.self, forKey: .avatarVersion)
            }
        }

        public var projectId: String?
        /// The caller's role: `owner`, `admin`, `editor` or `viewer`; an open set.
        public var role: String?
        /// The project owner's account id.
        public var ownerId: String?
        /// The project's members, the owner first. `nil` when the key is absent.
        public var members: [Member]?

        public init(projectId: String?, role: String?, ownerId: String? = nil, members: [Member]? = nil) {
            self.projectId = projectId
            self.role = role
            self.ownerId = ownerId
            self.members = members
        }

        enum CodingKeys: String, CodingKey {
            case projectId, role, ownerId, members
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            projectId = try? c.decodeIfPresent(String.self, forKey: .projectId)
            role = try? c.decodeIfPresent(String.self, forKey: .role)
            ownerId = try? c.decodeIfPresent(String.self, forKey: .ownerId)
            members = try? c.decodeIfPresent([Member].self, forKey: .members)
        }
    }

    /// One entry of `workspaces`: a workspace the caller is a member of (issue #196).
    ///
    /// Source: upstream docs/sync.md v1.15.0, "Sharing scopes" ("Every exchange returns
    /// `workspaces: [{id, name, icon, color, default, role, ownerId, members: [{userId,
    /// name, role}], groups: [{id, name, members}]}]` …; devices replace their cached copy
    /// each time"); docs/openapi.json v1.15.0, `postSync` 200 `workspaces[]`, no field
    /// required. Members, groups, `ownerId` and `features` are not decoded.
    public struct WorkspaceEntry: Sendable, Hashable, Decodable {
        public var id: String?
        public var name: String?
        public var icon: String?
        public var color: String?
        /// `default`: the account's default workspace.
        public var isDefault: Bool?
        /// `owner`, `admin` or `member`; an open set.
        public var role: String?

        public init(
            id: String?, name: String?, icon: String? = nil, color: String? = nil, isDefault: Bool? = nil,
            role: String? = nil
        ) {
            self.id = id
            self.name = name
            self.icon = icon
            self.color = color
            self.isDefault = isDefault
            self.role = role
        }

        enum CodingKeys: String, CodingKey {
            case id, name, icon, color, role
            case isDefault = "default"
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            // A value of an unexpected type reads as absent: the directory is display data.
            id = try? c.decodeIfPresent(String.self, forKey: .id)
            name = try? c.decodeIfPresent(String.self, forKey: .name)
            icon = try? c.decodeIfPresent(String.self, forKey: .icon)
            color = try? c.decodeIfPresent(String.self, forKey: .color)
            isDefault = try? c.decodeIfPresent(Bool.self, forKey: .isDefault)
            role = try? c.decodeIfPresent(String.self, forKey: .role)
        }
    }

    public var applied: Int
    public var duplicates: Int
    public var ops: [SyncOp]
    public var cursor: Int64
    public var hasMore: Bool
    public var serverTime: Int64
    public var generation: String
    public var rejected: [Rejection]
    public var purged: [Purge]
    public var trashRetentionDays: Int?
    public var backfillSeq: Int64?
    /// `nil` when the key is absent (the answer says nothing about memberships); an empty
    /// array when the server lists none.
    public var memberships: [Membership]?
    /// The account's workspaces (issue #196). `nil` when the key is absent (a server from
    /// before workspaces); an empty array when the server lists none.
    public var workspaces: [WorkspaceEntry]?

    enum CodingKeys: String, CodingKey {
        case applied, duplicates, ops, cursor, hasMore, serverTime, generation, rejected, purged
        case trashRetentionDays, backfillSeq, memberships, workspaces
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        applied = try c.decodeIfPresent(Int.self, forKey: .applied) ?? 0
        duplicates = try c.decodeIfPresent(Int.self, forKey: .duplicates) ?? 0
        ops = try c.decodeIfPresent([SyncOp].self, forKey: .ops) ?? []
        cursor = try c.decode(Int64.self, forKey: .cursor)
        hasMore = try c.decodeIfPresent(Bool.self, forKey: .hasMore) ?? false
        serverTime = try c.decode(Int64.self, forKey: .serverTime)
        generation = try c.decodeIfPresent(String.self, forKey: .generation) ?? ""
        rejected = try c.decodeIfPresent([Rejection].self, forKey: .rejected) ?? []
        purged = try c.decodeIfPresent([Purge].self, forKey: .purged) ?? []
        trashRetentionDays = try c.decodeIfPresent(Int.self, forKey: .trashRetentionDays)
        backfillSeq = try c.decodeIfPresent(Int64.self, forKey: .backfillSeq)
        memberships = try c.decodeIfPresent([Membership].self, forKey: .memberships)
        workspaces = try c.decodeIfPresent([WorkspaceEntry].self, forKey: .workspaces)
    }
}
