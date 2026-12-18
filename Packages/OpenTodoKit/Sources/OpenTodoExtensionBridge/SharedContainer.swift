import Foundation
import OpenTodoModel
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The folder the app and its extensions share: `OpenTodo/Extensions/` inside the App Group
/// container (``appGroup(_:)``), or any folder in tests.
///
/// - `today.json`: the latest ``SharedTodayState``. Only the app writes it; a state of a
///   retired account reads as signed out (``readState()``, audit 6).
/// - `queue/<command id>.json`: one ``ExtensionCommand`` per file. An extension adds a
///   file; only the app removes it, after the command is stored in the account's database.
///   An edit to a share from an older app replaces its original file under the queue
///   lock only if it still matches the draft shown to the user.
/// - `open-request.json`: the latest ``SharedOpenRequest``.
/// - `retired-accounts.json`: the accounts signed out on this device (``retire(_:if:)``).
///   An account ID is generated at sign-in and never reused, so it is the account's one
///   generation: once retired, nothing is queued and no Today state is written for it again,
///   and what is still stored for it is not shown.
/// - `queue.lock`: the queue's lock between the app and its extensions (``withQueueLock(waiting:_:)``).
///
/// None of it is part of the device's backups (``keepOutOfBackups(_:)``), and all of it is
/// encrypted until the device is unlocked once after a restart (``protectExistingFiles(_:)``).
///
/// Every write is atomic (written next to the target, then moved over it), so a reader in
/// another process sees the old file or the new one, never half of one. A file that does
/// not decode is treated as missing; a queued command that does not decode is removed
/// (it can never be applied) unless it is of another schema version, which a newer app may
/// still understand.
public struct SharedContainer: Hashable, Sendable {
    /// The folder itself.
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    #if os(iOS) || os(macOS) || os(watchOS)
    /// The folder in the App Group container `identifier` (the build setting
    /// `OPENTODO_APP_GROUP`, read from the Info.plist key `OpenTodoAppGroup`); `nil` when
    /// the identifier is empty or the process has no such group (an unsigned build).
    public static func appGroup(_ identifier: String) -> SharedContainer? {
        let identifier = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !identifier.isEmpty,
            let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
        else { return nil }
        return SharedContainer(
            url: base.appendingPathComponent("OpenTodo", isDirectory: true)
                .appendingPathComponent("Extensions", isDirectory: true))
    }
    #endif

    /// Keeps the folder out of the device's backups (security review S07, "start clean"):
    /// the widgets' Today state, the queue and the open request are the account's local
    /// data like its database. The folder is created first and marked as a whole, because
    /// every write puts a new file in place, which would drop a mark on the file itself.
    /// The app calls it at every launch; a failure changes nothing else.
    /// - Parameter exclude: marks a folder (the app: `URLResourceValues.isExcludedFromBackup`).
    public func keepOutOfBackups(_ exclude: (URL) throws -> Void) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try? exclude(url)
    }

    // MARK: - File protection

    /// How every file is written. On iPhone, iPad and Watch with
    /// `completeUntilFirstUserAuthentication`, like the account's database: task titles are
    /// encrypted until the first unlock after a restart. The stricter `.complete` would
    /// leave the widgets without data whenever the device is locked, and a background sync
    /// could not update them. The Mac relies on FileVault.
    static let writingOptions: Data.WritingOptions = {
        #if os(iOS) || os(watchOS)
        [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        .atomic
        #endif
    }()

    /// Gives the folder and what an earlier build left in it the protection new files are
    /// written with (``writingOptions``). The app calls it at every launch; an item that
    /// fails is tried again at the next one and changes nothing for the others.
    /// - Parameter protect: sets the protection of one file or folder.
    public func protectExistingFiles(_ protect: (URL) throws -> Void = SharedContainer.protectOnDisk) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try? protect(url)
        let contents = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)
        while let item = contents?.nextObject() as? URL { try? protect(item) }
    }

    /// `completeUntilFirstUserAuthentication` for one file or folder; nothing on the Mac.
    public static func protectOnDisk(_ item: URL) throws {
        #if os(iOS) || os(watchOS)
        try FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: item.path)
        #endif
    }

    var stateFile: URL { url.appendingPathComponent("today.json", isDirectory: false) }
    var queueFolder: URL { url.appendingPathComponent("queue", isDirectory: true) }
    var openRequestFile: URL { url.appendingPathComponent("open-request.json", isDirectory: false) }

    // MARK: - Today (app → extensions)

    /// The latest Today state, as the extensions may show it; `nil` when the app has not
    /// written one yet, or it is of another schema version or damaged.
    ///
    /// Bound to the account's generation (audit 6): a state that names an account that signed
    /// out on this device (``isRetired(_:)``, also while that cannot be verified) reads as
    /// ``SharedTodayState/signedOut``. Its titles are never shown again, also when the
    /// signed-out state could not be written over them: the app writes it again later, and the
    /// next account's list replaces it.
    public func readState() -> SharedTodayState? {
        guard let stored = storedState() else { return nil }
        if let account = stored.account, isRetired(account.id) { return .signedOut }
        return stored
    }

    /// The state file as written, whichever account it names (``storeState(_:)`` compares with
    /// it, so a state that only reads as signed out is still replaced).
    private func storedState() -> SharedTodayState? {
        guard let data = try? Data(contentsOf: stateFile), Self.version(of: data) == ExtensionSchema.version else {
            return nil
        }
        return try? ExtensionCoder.decode(SharedTodayState.self, from: data)
    }

    /// Writes `state` unless the stored one already shows the same content. A state for an
    /// account that signed out on this device (``retire(_:if:)``) is refused with
    /// ``SharedContainerError/accountSignedOut``: a publisher that is still stopping never
    /// names the account to the extensions again.
    /// - Returns: `true` when the file changed (the widgets should reload).
    /// - Throws: when nothing was written: the file still holds what it held.
    @discardableResult
    public func writeState(_ state: SharedTodayState) throws -> Bool {
        try withQueueLock {
            if let account = state.account, isRetired(account.id) { throw SharedContainerError.accountSignedOut }
            return try storeState(state)
        }
    }

    /// ``writeState(_:)`` for a caller that holds the queue's lock.
    private func storeState(_ state: SharedTodayState) throws -> Bool {
        if let stored = storedState(), stored.hasSameContent(as: state) { return false }
        try write(ExtensionCoder.encode(state), to: stateFile)
        return true
    }

    // MARK: - Queue (extensions → app)

    /// Adds `command` to the queue. Adding the same command again replaces its file.
    ///
    /// Under the queue's lock, so it lands either before a sign-out looks at the queue for the
    /// last time or not at all: once the command's account signed out on this device
    /// (``retire(_:if:)``), it is refused with ``SharedContainerError/accountSignedOut`` and
    /// nothing is written. The extension then keeps what the user typed (audit 1).
    public func enqueue(_ command: ExtensionCommand) throws {
        guard command.id.isWellFormed else { throw SharedContainerError.malformedCommandID }
        let data = try ExtensionCoder.encode(command)
        try withQueueLock {
            guard !isRetired(command.accountID) else { throw SharedContainerError.accountSignedOut }
            try write(data, to: queueFile(command.id))
        }
    }

    /// Repairs a share queued before the size check. A second window cannot overwrite
    /// a newer edit, re-create a consumed command or move the draft to another account.
    public func reviseShare(_ original: ExtensionCommand, for account: String, with draft: SharedTaskDraft) throws
        -> Bool
    {
        guard original.id.isWellFormed, original.version == ExtensionSchema.version,
            original.accountID == account, original.source == .share,
            case let .create(taskID, _, _) = original.action, taskID.isWellFormed,
            !original.fieldsTooLongToSync.isEmpty, draft.canSave
        else { return false }
        let task = draft.taskDraft
        var updated = original
        updated.action = .create(taskID: taskID, title: task.trimmedTitle, notes: task.notes)
        let file = queueFile(original.id)
        let data = try ExtensionCoder.encode(updated)
        return try withQueueLock {
            guard !isRetired(account),
                try ExtensionCoder.decode(ExtensionCommand.self, from: Data(contentsOf: file)) == original
            else { return false }
            try write(data, to: file)
            return true
        }
    }

    /// The queued commands of this schema version, oldest first (by ``ExtensionCommand/issuedAt``,
    /// then ID). Files that can never be applied (damaged, or named after another ID) are
    /// removed on the way; files of another schema version are left for the app that
    /// understands them.
    public func queuedCommands() -> [ExtensionCommand] {
        let files =
            (try? FileManager.default.contentsOfDirectory(at: queueFolder, includingPropertiesForKeys: nil)) ?? []
        var commands: [ExtensionCommand] = []
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file) else { continue }
            let version = Self.version(of: data)
            if let version, version != ExtensionSchema.version { continue }
            guard version != nil, let command = try? ExtensionCoder.decode(ExtensionCommand.self, from: data),
                file.lastPathComponent == Self.fileName(command.id)
            else {
                try? FileManager.default.removeItem(at: file)
                continue
            }
            commands.append(command)
        }
        return commands.sorted { ($0.issuedAt, $0.id) < ($1.issuedAt, $1.id) }
    }

    /// The IDs of the commands queued for `account`, as the sign-out question counts them:
    /// those of this schema version, and those of another version whose file names the
    /// account (another build may still take them in). Damaged files and files named after
    /// another ID are left out, as they can never be applied; nothing is removed here.
    ///
    /// - Returns: `nil` when the queue could not be read: a folder or file that cannot be
    ///   read, or a file of another version that does not say whose it is, may hold the
    ///   account's saves, which is not the same as nothing waiting.
    public func queuedCommandIDs(for account: String) -> Set<CommandID>? {
        let files: [URL]
        do {
            // Some Foundation implementations return an empty listing for a regular file.
            // Only a missing queue or a readable directory can establish that no saves exist.
            let manager = FileManager.default
            // Query only the file kind, without requesting timestamps or assuming a trailing slash.
            let entry = URL(fileURLWithPath: queueFolder.path, isDirectory: false)
            let kind = try entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard kind.isDirectory == true, kind.isSymbolicLink == false else { return nil }
            files = try manager.contentsOfDirectory(at: queueFolder, includingPropertiesForKeys: nil)
        } catch {
            return Self.isMissing(error) ? [] : nil
        }
        var ids: Set<CommandID> = []
        for file in files where file.pathExtension == "json" {
            let data: Data
            do {
                data = try Data(contentsOf: file)
            } catch {
                // Taken in and removed since the folder was listed.
                if Self.isMissing(error) { continue }
                return nil
            }
            switch Self.owner(of: data, in: file) {
            case let .account(owner, id):
                if owner == account { ids.insert(id) }
            case .unknown:
                return nil
            case .neverApplied:
                continue
            }
        }
        return ids
    }

    /// Removes a command from the queue (the app stored it, or it can never be applied).
    public func removeCommand(_ id: CommandID) {
        guard id.isWellFormed else { return }
        try? FileManager.default.removeItem(at: queueFile(id))
    }

    /// Intake may have suspended after reading the queue. An ID alone does not
    /// authorize deleting a replacement from another account or a revised draft.
    package func removeCommand(ifMatching original: ExtensionCommand) {
        guard original.id.isWellFormed else { return }
        let file = queueFile(original.id)
        try? withQueueLock {
            let current = try ExtensionCoder.decode(ExtensionCommand.self, from: Data(contentsOf: file))
            guard current == original else { return }
            try FileManager.default.removeItem(at: file)
        }
    }

    /// Removes every queued command (sign-out: nothing is kept for a later account).
    public func removeAllCommands() {
        try? FileManager.default.removeItem(at: queueFolder)
    }

    // MARK: - Open requests (extensions → app)

    /// Asks the app to open `place` (the latest request wins).
    public func requestOpen(_ place: SharedOpenRequest.Place, at date: Date) throws {
        let data = try ExtensionCoder.encode(SharedOpenRequest(place: place, requestedAt: date))
        try withQueueLock { try write(data, to: openRequestFile) }
    }

    /// Takes the waiting request; it is gone afterwards. `nil` when there is none, or it is
    /// not fresh at `now` (``SharedOpenRequest/isFresh(at:)``).
    public func takeOpenRequest(now: Date) -> SharedOpenRequest? {
        // Claim the same file we read. A concurrent control must not lose its replacement
        // request, and a request that could not be removed must not be opened twice.
        let claimed = try? withQueueLock {
            let data = try Data(contentsOf: openRequestFile)
            try FileManager.default.removeItem(at: openRequestFile)
            return data
        }
        guard let data = claimed, Self.version(of: data) == ExtensionSchema.version,
            let request = try? ExtensionCoder.decode(SharedOpenRequest.self, from: data), request.isFresh(at: now)
        else { return nil }
        return request
    }

    // MARK: - Sign-out

    /// Signs `account` out of the shared folder for good, when the user confirmed a sign-out
    /// or an account switch (audit 1). Everything happens under the queue's lock, so no
    /// extension can queue anything for the account in between:
    /// 1. what the account has waiting is read (``queuedCommandIDs(for:)``, `nil` when
    ///    unreadable) and `confirm` decides whether the user was warned about it; when it
    ///    says no, nothing changes;
    /// 2. the account is recorded as retired: from now on ``enqueue(_:)`` refuses its
    ///    commands and ``writeState(_:)`` its Today state, in every process;
    /// 3. the signed-out state is written, and the account's commands and the open request
    ///    are removed. Other accounts' commands stay.
    ///
    /// - Parameter confirm: runs under the lock; it must not use this container.
    /// - Returns: `true` once the account is retired; `false` when `confirm` said no.
    /// - Throws: when the account could not be recorded as retired (the folder cannot be
    ///   written): then nothing was removed, and it can still be saved for.
    @discardableResult
    public func retire(_ account: String, if confirm: (Set<CommandID>?) -> Bool) throws -> Bool {
        try withQueueLock {
            guard confirm(queuedCommandIDs(for: account)) else { return false }
            try recordRetired(account)
            // The fence is up; a signed-out state that cannot be written now is written by
            // the app's reset after the sign-out, which tries again. Meanwhile the account's
            // state reads as signed out (``readState()``, audit 6).
            _ = try? storeState(.signedOut)
            removeCommands(of: account)
            try? FileManager.default.removeItem(at: openRequestFile)
            return true
        }
    }

    /// Also block access if the retirement record exists but cannot be verified.
    public func isRetired(_ account: String) -> Bool {
        (try? retiredAccounts().contains(account)) ?? true
    }

    /// What sign-out leaves, once the account closed in the app: the signed-out state and no
    /// open request.
    /// - Parameter account: the account that was open. It is retired (if the confirmation
    ///   did not do that already), and only its commands are removed: what another account
    ///   queued is never removed by this one's cleanup. `nil` when the app did not have an
    ///   account open (a launch while signed out): then every command goes, as nobody can
    ///   take it in.
    /// - Returns: `true` when the state file changed.
    /// - Throws: if the lock, retirement record or signed-out state is unavailable.
    @discardableResult
    public func reset(retiring account: String? = nil) throws -> Bool {
        try reset(retiring: account, preservingQueue: false)
    }

    /// A retry must still fence the old publisher but cannot discard any more saves.
    package func reset(retiring account: String?, preservingQueue: Bool) throws -> Bool {
        try withQueueLock {
            if let account {
                do {
                    try recordRetired(account)
                } catch {
                    // Hide titles if possible, but keep the retirement pending. A
                    // neutral snapshot alone cannot prevent a late write from A.
                    _ = try? storeState(.signedOut)
                    throw error
                }
            }
            if !preservingQueue {
                if let account {
                    removeCommands(of: account)
                } else {
                    removeAllCommands()
                }
                try? FileManager.default.removeItem(at: openRequestFile)
            }
            return try storeState(.signedOut)
        }
    }

    // MARK: - Coordination with the extensions

    /// Runs `body` while this process holds the queue's lock (`queue.lock`, `flock(2)`),
    /// which the app and every extension take for each change of the queue and the Today
    /// state, so a sign-out and a save never interleave (audit 1). Held only for `body`,
    /// which must be short and must not wait for anything: a process suspended while it
    /// holds a lock in the App Group container is ended by the system.
    /// - Parameter waiting: `false` fails at once with ``SharedContainerError/lockUnavailable``
    ///   while another holder has it (tests).
    func withQueueLock<T>(waiting: Bool = true, _ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let descriptor = open(lockFile.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw SharedContainerError.lockUnavailable }
        defer { close(descriptor) }
        let operation = waiting ? LOCK_EX : LOCK_EX | LOCK_NB
        while flock(descriptor, operation) != 0 {
            guard errno == EINTR else { throw SharedContainerError.lockUnavailable }
        }
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }

    var lockFile: URL { url.appendingPathComponent("queue.lock", isDirectory: false) }
    var retiredFile: URL { url.appendingPathComponent("retired-accounts.json", isDirectory: false) }

    /// How many signed-out accounts are remembered; only a publisher or an extension that is
    /// still finishing can name one, moments after its sign-out.
    static let retiredLimit = 32

    private struct RetiredAccounts: Codable {
        var version = ExtensionSchema.version
        var accounts: [String]
    }

    /// Only a missing file means no account has signed out yet.
    private func retiredAccounts() throws -> [String] {
        do {
            let data = try Data(contentsOf: retiredFile)
            return try ExtensionCoder.decode(RetiredAccounts.self, from: data).accounts
        } catch  where Self.isMissing(error) {
            return []
        }
    }

    /// For a caller that holds the queue's lock.
    private func recordRetired(_ account: String) throws {
        var accounts: [String]
        do {
            accounts = try retiredAccounts().filter { $0 != account }
        } catch is DecodingError {
            // Only a new retirement can replace a damaged record. Never overwrite one
            // we temporarily cannot read (for example while the device is locked).
            accounts = []
        }
        accounts.append(account)
        if accounts.count > Self.retiredLimit { accounts.removeFirst(accounts.count - Self.retiredLimit) }
        try write(ExtensionCoder.encode(RetiredAccounts(accounts: accounts)), to: retiredFile)
    }

    /// Removes the commands of `account`, of any schema version, and leaves the others. For a
    /// caller that holds the queue's lock.
    private func removeCommands(of account: String) {
        let files =
            (try? FileManager.default.contentsOfDirectory(at: queueFolder, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                case let .account(owner, _) = Self.owner(of: data, in: file), owner == account
            else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Whose a queued file is.
    private enum Owner {
        case account(String, CommandID)
        /// Of another schema version, without an account this build can read.
        case unknown
        /// Damaged, or named after another ID: never applied by anybody.
        case neverApplied
    }

    private static func owner(of data: Data, in file: URL) -> Owner {
        struct Envelope: Decodable {
            var version: Int
            var accountID: String?
        }
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else { return .neverApplied }
        guard envelope.version == ExtensionSchema.version else {
            return envelope.accountID.map { .account($0, CommandID(file.deletingPathExtension().lastPathComponent)) }
                ?? .unknown
        }
        guard let command = try? ExtensionCoder.decode(ExtensionCommand.self, from: data),
            file.lastPathComponent == fileName(command.id)
        else { return .neverApplied }
        return .account(command.accountID, command.id)
    }

    /// Whether `error` says that a file or folder does not exist.
    private static func isMissing(_ error: any Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
            return true
        }
        if error.domain == NSPOSIXErrorDomain, error.code == Int(ENOENT) { return true }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isMissing(underlying)
        }
        return false
    }

    // MARK: - Files

    private func queueFile(_ id: CommandID) -> URL {
        queueFolder.appendingPathComponent(Self.fileName(id), isDirectory: false)
    }

    static func fileName(_ id: CommandID) -> String {
        "\(id.rawValue).json"
    }

    private func write(_ data: Data, to file: URL) throws {
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: Self.writingOptions)
    }

    /// The `version` of a shared file, without decoding the rest; `nil` when unreadable.
    static func version(of data: Data) -> Int? {
        struct Header: Decodable { var version: Int }
        return (try? JSONDecoder().decode(Header.self, from: data))?.version
    }
}

public enum SharedContainerError: Error, Hashable, Sendable {
    /// A command ID that cannot be a file name (never generated by this app).
    case malformedCommandID
    /// The account signed out on this device (``SharedContainer/retire(_:if:)``): nothing is
    /// queued or published for it any more.
    case accountSignedOut
    /// The queue's lock could not be taken.
    case lockUnavailable
}
