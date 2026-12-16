import Foundation
import OpenTodoModel

/// The folder the app and its extensions share: `OpenTodo/Extensions/` inside the App Group
/// container (``appGroup(_:)``), or any folder in tests.
///
/// - `today.json`: the latest ``SharedTodayState``. Only the app writes it.
/// - `queue/<command id>.json`: one ``ExtensionCommand`` per file. An extension adds a
///   file; only the app removes it, after the command is stored in the account's database.
///   One file per command means nobody ever rewrites a file another process may be
///   writing: every write is a new file put in place atomically.
/// - `open-request.json`: the latest ``SharedOpenRequest``.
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

    /// The latest Today state; `nil` when the app has not written one yet, or it is of
    /// another schema version or damaged.
    public func readState() -> SharedTodayState? {
        guard let data = try? Data(contentsOf: stateFile), Self.version(of: data) == ExtensionSchema.version else {
            return nil
        }
        return try? ExtensionCoder.decode(SharedTodayState.self, from: data)
    }

    /// Writes `state` unless the stored one already shows the same content.
    /// - Returns: `true` when the file changed (the widgets should reload).
    @discardableResult
    public func writeState(_ state: SharedTodayState) throws -> Bool {
        if let stored = readState(), stored.hasSameContent(as: state) { return false }
        try write(ExtensionCoder.encode(state), to: stateFile)
        return true
    }

    // MARK: - Queue (extensions → app)

    /// Adds `command` to the queue. Adding the same command again replaces its file.
    public func enqueue(_ command: ExtensionCommand) throws {
        guard command.id.isWellFormed else { throw SharedContainerError.malformedCommandID }
        try write(ExtensionCoder.encode(command), to: queueFile(command.id))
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

    /// Removes a command from the queue (the app stored it, or it can never be applied).
    public func removeCommand(_ id: CommandID) {
        guard id.isWellFormed else { return }
        try? FileManager.default.removeItem(at: queueFile(id))
    }

    /// Removes every queued command (sign-out: nothing is kept for a later account).
    public func removeAllCommands() {
        try? FileManager.default.removeItem(at: queueFolder)
    }

    // MARK: - Open requests (extensions → app)

    /// Asks the app to open `place` (the latest request wins).
    public func requestOpen(_ place: SharedOpenRequest.Place, at date: Date) throws {
        try write(ExtensionCoder.encode(SharedOpenRequest(place: place, requestedAt: date)), to: openRequestFile)
    }

    /// Takes the waiting request; it is gone afterwards. `nil` when there is none, or it is
    /// not fresh at `now` (``SharedOpenRequest/isFresh(at:)``).
    public func takeOpenRequest(now: Date) -> SharedOpenRequest? {
        guard let data = try? Data(contentsOf: openRequestFile) else { return nil }
        try? FileManager.default.removeItem(at: openRequestFile)
        guard Self.version(of: data) == ExtensionSchema.version,
            let request = try? ExtensionCoder.decode(SharedOpenRequest.self, from: data), request.isFresh(at: now)
        else { return nil }
        return request
    }

    // MARK: - Sign-out

    /// What sign-out leaves: the signed-out state, no queued commands and no open request.
    public func reset() throws {
        removeAllCommands()
        try? FileManager.default.removeItem(at: openRequestFile)
        try writeState(.signedOut)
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
}
