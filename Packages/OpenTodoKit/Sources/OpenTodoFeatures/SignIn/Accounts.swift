import Foundation
import OpenTodoCredentials
import OpenTodoModel
import Synchronization

/// Whether an account can sync, or which credential the user has to renew.
public enum AccountStatus: String, Hashable, Sendable, Codable {
    /// Both credentials work as far as the app knows.
    case active
    /// The Cloudflare Access session ended (`accessExpired`): sync and background work
    /// stop; "Sign in again" runs only the Access login, the OpenTodo token is kept.
    case accessExpired
    /// OpenTodo no longer accepts the token, or it may not sync (`expired`,
    /// `unauthorized`, `insufficientScope`): the user pastes a new token.
    case tokenRejected

    /// The status an error from sync or sign-in leads to, or `nil` when the error needs no
    /// new sign-in (offline, tunnel down, …).
    public init?(signInError error: AppError) {
        switch error {
        case .accessGate, .accessExpired: self = .accessExpired
        case .unauthorized, .expired, .insufficientScope: self = .tokenRejected
        default: return nil
        }
    }

    /// The error that describes this status to the user (the design system's "Sign in
    /// again" wording, naming which of the two expired), or `nil` when active.
    public var error: AppError? {
        switch self {
        case .active: nil
        case .accessExpired: .accessExpired
        case .tokenRejected: .expired
        }
    }
}

/// Why an account's ``AccountStatus`` last changed, kept with the account for Settings ›
/// Copy Diagnostics (issue #387): a tester can report what made the app ask for a new
/// sign-in. Holds no secret, no address and nothing from the server but an error's case
/// name.
public struct AccountStatusChange: Hashable, Sendable, Codable {
    /// What changed the status. An open set of short names (``Reason``), so a file written
    /// by a later build still decodes.
    public var reason: String
    /// The ``AppError`` case that asked for the sign-in (`unauthorized`, `expired`,
    /// `insufficientScope`, `accessGate`, `accessExpired`), when a request's answer did.
    public var errorCode: String?
    public var at: Date

    public init(_ reason: Reason, errorCode: String? = nil, at: Date) {
        self.reason = reason.rawValue
        self.errorCode = errorCode
        self.at = at
    }

    public enum Reason: String, Sendable {
        /// Launch: the account list names the account, the Keychain has no token for it.
        case tokenMissing
        /// Launch: no Access credential in the Keychain (mode B).
        case accessMissing
        /// Launch: the stored Access credential's own expiry has passed.
        case accessExpired
        /// A sync request's answer.
        case sync
        /// The check after an Access re-login.
        case accessLogin
        /// The launch's check of a stored "token rejected": the server accepted the token.
        case recheck
        /// A finished sign-in or Access re-login.
        case signedIn
    }
}

/// One signed-in server profile and account, as stored outside the Keychain. Holds no
/// secret: the credentials are Keychain items keyed by ``id``.
public struct StoredAccount: Hashable, Sendable, Codable, Identifiable {
    public var id: AccountID
    public var account: SignedInAccount
    public var status: AccountStatus
    public var signedInAt: Date
    /// Why ``status`` is what it is, when this build or a later one changed it; `nil` in a
    /// file an earlier build wrote.
    public var statusChange: AccountStatusChange?

    public init(
        id: AccountID, account: SignedInAccount, status: AccountStatus = .active, signedInAt: Date,
        statusChange: AccountStatusChange? = nil
    ) {
        self.id = id
        self.account = account
        self.status = status
        self.signedInAt = signedInAt
        self.statusChange = statusChange
    }
}

/// A sign-out whose deletion has not finished (security review S02): the account is off
/// the list, and its credentials, data folder and Access login web data are deleted, or
/// still have to be. Written to the account list before the sign-out is reported, so a
/// launch after an interruption finishes the deletion and never opens the account again.
/// Holds no secret.
public struct PendingSignOut: Hashable, Sendable, Codable {
    public var id: AccountID
    /// The account's server, whose Access login web data goes too.
    public var server: ServerAddress?

    public init(id: AccountID, server: ServerAddress? = nil) {
        self.id = id
        self.server = server
    }
}

/// The stored accounts and the one the UI shows. Since issue #154 (owner decision D7: one
/// account per device) the list holds at most one account, and it is current; a list an
/// earlier build left with more is trimmed at launch (``AccountManager``).
public struct AccountList: Hashable, Sendable, Codable {
    public var accounts: [StoredAccount]
    public var currentID: AccountID?
    /// Signed-out accounts whose deletion is not finished (``PendingSignOut``). None of
    /// them is in ``accounts``. A file written by an earlier build has no such entry.
    public var pendingSignOuts: [PendingSignOut]

    public init(
        accounts: [StoredAccount] = [], currentID: AccountID? = nil, pendingSignOuts: [PendingSignOut] = []
    ) {
        self.accounts = accounts
        self.currentID = currentID
        self.pendingSignOuts = pendingSignOuts
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        accounts = try container.decode([StoredAccount].self, forKey: .accounts)
        currentID = try container.decodeIfPresent(AccountID.self, forKey: .currentID)
        pendingSignOuts = try container.decodeIfPresent([PendingSignOut].self, forKey: .pendingSignOuts) ?? []
    }

    /// The account the UI shows; `nil` after sign-out. Never another stored account
    /// (issue #154), and never one whose sign-out is on record.
    public var current: StoredAccount? {
        guard let currentID, !pendingSignOuts.contains(where: { $0.id == currentID }) else { return nil }
        return accounts.first { $0.id == currentID }
    }

    public subscript(id: AccountID) -> StoredAccount? {
        get { accounts.first { $0.id == id } }
        set {
            accounts.removeAll { $0.id == id }
            if let newValue { accounts.append(newValue) }
        }
    }
}

/// Persists the ``AccountList``. Not secret, so not in the Keychain.
///
/// ``load()`` answers an empty list only when it knows that none is stored. When it cannot
/// tell (the directory is not available, the file cannot be read), it throws: the account
/// store is then unavailable, and ``AccountManager`` deletes and overwrites nothing
/// (security review S03).
public protocol AccountRegistry: Sendable {
    func load() throws -> AccountList
    func save(_ list: AccountList) throws
}

/// The registry of a launch whose storage directory could not be found: nothing can be
/// read or written. Never an empty list, which would read as "no account is stored" and
/// let the launch delete the stored account's credentials as left over (security review
/// S03).
public struct UnavailableAccountRegistry: AccountRegistry {
    public struct Unavailable: Error, Hashable, Sendable {}

    public init() {}

    public func load() throws -> AccountList { throw Unavailable() }

    public func save(_ list: AccountList) throws { throw Unavailable() }
}

/// The ``AccountList`` as a JSON file (in the app: `<Application Support>/OpenTodo/
/// accounts.json`). Written atomically; on iOS and watchOS protected until the first
/// unlock, like the database.
///
/// The file is kept out of backups like the accounts' data (security review S07, "start
/// clean"): a restored device has no account list and starts at the sign-in. An atomic
/// write puts a new file in place, so the file is marked after every write, and after
/// every read for the file an earlier build wrote. A mark that fails changes nothing else.
public final class FileAccountRegistry: AccountRegistry {
    public let fileURL: URL
    private let excludeFromBackup: AccountManager.ExcludeFromBackup

    /// - Parameter excludeFromBackup: keeps the file out of backups (tests: a recorder).
    public init(
        fileURL: URL,
        excludeFromBackup: @escaping AccountManager.ExcludeFromBackup = AccountManager.excludeFromBackupOnDisk
    ) {
        self.fileURL = fileURL
        self.excludeFromBackup = excludeFromBackup
    }

    /// The stored list; an empty one only when the file is known not to exist. A file that
    /// exists but cannot be read (still protected before the first unlock, damaged), or one
    /// whose existence cannot be checked, throws.
    public func load() throws -> AccountList {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return AccountList()
        }
        try? excludeFromBackup(fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(AccountList.self, from: data)
    }

    public func save(_ list: AccountList) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let data = try encoder.encode(list)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS) || os(watchOS)
        try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: fileURL, options: .atomic)
        #endif
        try? excludeFromBackup(fileURL)
    }
}

/// An ``AccountRegistry`` in memory (tests, previews).
public final class InMemoryAccountRegistry: AccountRegistry {
    private let list: Mutex<AccountList>

    public init(_ list: AccountList = AccountList()) {
        self.list = Mutex(list)
    }

    public func load() throws -> AccountList { list.withLock { $0 } }

    public func save(_ list: AccountList) throws { self.list.withLock { $0 = list } }
}
