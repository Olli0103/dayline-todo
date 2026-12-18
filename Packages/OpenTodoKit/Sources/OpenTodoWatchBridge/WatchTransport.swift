import Foundation
import Synchronization

/// The three WatchConnectivity channels the bridge uses, as the iPhone side sees them.
/// `WCSession` implements it in the iPhone app (App/iOS/WatchLink); tests use a fake.
///
/// Every method returns at once and never throws for "not reachable": the bridge's own
/// durable state decides what to send again, not the transport.
public protocol WatchTransport: Sendable {
    /// Whether an immediate message can reach the counterpart app right now.
    var isReachable: Bool { get }
    /// Latest wins (`updateApplicationContext`). For ``TodaySnapshot``. Says what became
    /// of the snapshot, so the bridge reports "Last sent" only for one that was taken
    /// (issue #405).
    @discardableResult
    func updateLatest(_ envelope: WatchEnvelope) -> WatchHandoff
    /// Queued and delivered in order, also while the counterpart app is not running
    /// (`transferUserInfo`).
    func transfer(_ envelope: WatchEnvelope)
    /// Immediate, only when ``isReachable`` (`sendMessage`); dropped otherwise.
    func sendNow(_ envelope: WatchEnvelope)
}

/// What became of a snapshot handed to the transport (``WatchTransport/updateLatest(_:)``).
public enum WatchHandoff: Hashable, Sendable {
    /// WatchConnectivity took it: the Watch gets it when it next can.
    case accepted
    /// Not handed over: no session is active, no Watch is paired or the Watch app is not
    /// installed. The bridge publishes again once that changes.
    case skipped
    /// WatchConnectivity refused it.
    case failed
}

/// Where the bridge keeps its small state (the Watch's command queue, the iPhone's
/// ledger of Watch commands): one blob of data, written whole.
public protocol WatchBridgeStorage: Sendable {
    /// The stored data, or `nil` if nothing was stored yet. Throws when there is something
    /// that cannot be read right now: that is not the same as nothing.
    func load() throws -> Data?
    /// Replaces the stored data.
    func save(_ data: Data) throws
    /// Moves the stored data out of the way, kept as a copy under a new name, so the next
    /// ``save(_:)`` does not overwrite it.
    func setAside() throws
    /// The names of the copies set aside, oldest first.
    func setAsideNames() -> [String]
    /// When the copy `name` was set aside; `nil` when that is not known.
    func setAsideDate(_ name: String) -> Date?
    /// The data of a copy set aside.
    func loadSetAside(_ name: String) throws -> Data
    /// Deletes a copy set aside (its content was taken over).
    func removeSetAside(_ name: String) throws
}

/// A ``WatchBridgeStorage`` in a file, written atomically. On iPhone and Watch the file
/// is readable after the first unlock (like the app's database), so commands arriving
/// while the device is locked can still be stored.
public struct FileWatchBridgeStorage: WatchBridgeStorage {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func load() throws -> Data? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        return try Data(contentsOf: fileURL)
    }

    public func save(_ data: Data) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS) || os(watchOS)
        try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: fileURL, options: .atomic)
        #endif
    }

    /// What copies set aside are called: the file's name, then when (to sort them) and a
    /// random part (two in the same moment).
    private var setAsidePrefix: String { fileURL.lastPathComponent + ".unreadable-" }

    /// How many digits of milliseconds since 1970 follow ``setAsidePrefix`` (`%013.0f`).
    private static let setAsideTimeDigits = 13

    public func setAside() throws {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        let time = String(format: "%013.0f", max(0, Date().timeIntervalSince1970) * 1_000)
        let name = "\(setAsidePrefix)\(time)-\(UUID().uuidString.prefix(8))"
        try FileManager.default.moveItem(
            at: fileURL, to: fileURL.deletingLastPathComponent().appendingPathComponent(name, isDirectory: false))
    }

    public func setAsideNames() -> [String] {
        let names = try? FileManager.default.contentsOfDirectory(atPath: fileURL.deletingLastPathComponent().path)
        return (names ?? []).filter { $0.hasPrefix(setAsidePrefix) }.sorted()
    }

    /// Read from the name: the milliseconds since 1970 it starts with.
    public func setAsideDate(_ name: String) -> Date? {
        guard name.hasPrefix(setAsidePrefix) else { return nil }
        let digits = name.dropFirst(setAsidePrefix.count).prefix(Self.setAsideTimeDigits)
        guard digits.count == Self.setAsideTimeDigits, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
            let milliseconds = Double(digits)
        else { return nil }
        return Date(timeIntervalSince1970: milliseconds / 1_000)
    }

    public func loadSetAside(_ name: String) throws -> Data {
        try Data(contentsOf: setAsideURL(name))
    }

    public func removeSetAside(_ name: String) throws {
        try FileManager.default.removeItem(at: setAsideURL(name))
    }

    private func setAsideURL(_ name: String) throws -> URL {
        guard name.hasPrefix(setAsidePrefix), !name.contains("/") else { throw CocoaError(.fileNoSuchFile) }
        return fileURL.deletingLastPathComponent().appendingPathComponent(name, isDirectory: false)
    }

    /// `<Caches>/OpenTodo/WatchBridge/<name>`: for state that must not come back from a
    /// backup and may be lost (``WatchSnapshotSequence``).
    public static func caches(named name: String) throws -> FileWatchBridgeStorage {
        let base = try FileManager.default.url(
            for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return FileWatchBridgeStorage(
            fileURL: base.appendingPathComponent("OpenTodo", isDirectory: true)
                .appendingPathComponent("WatchBridge", isDirectory: true)
                .appendingPathComponent(name, isDirectory: false))
    }

    /// `<Application Support>/OpenTodo/WatchBridge/<name>`: never purged by the system.
    public static func applicationSupport(named name: String) throws -> FileWatchBridgeStorage {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return FileWatchBridgeStorage(
            fileURL: base.appendingPathComponent("OpenTodo", isDirectory: true)
                .appendingPathComponent("WatchBridge", isDirectory: true)
                .appendingPathComponent(name, isDirectory: false))
    }
}

/// A ``FileWatchBridgeStorage`` whose folder is looked up when the file is used, and again at
/// every use until it is found (audit 3). While the folder cannot be found, reading and saving
/// throw: a queue kept here counts as not readable yet, and nothing counts as saved. A stand-in
/// in memory would be taken for saved and lose a dictated task when the app stops.
public final class LocatedFileWatchBridgeStorage: WatchBridgeStorage {
    private let name: String
    private let locateFolder: @Sendable () throws -> URL
    /// The file, once its folder was found.
    private let file = Mutex<FileWatchBridgeStorage?>(nil)

    /// - Parameters:
    ///   - name: The file's name in the folder.
    ///   - locateFolder: The folder; throws while it cannot be found.
    public init(named name: String, in locateFolder: @escaping @Sendable () throws -> URL) {
        self.name = name
        self.locateFolder = locateFolder
    }

    /// `<Application Support>/OpenTodo/WatchBridge/<name>`, as
    /// ``FileWatchBridgeStorage/applicationSupport(named:)``.
    public static func applicationSupport(named name: String) -> LocatedFileWatchBridgeStorage {
        LocatedFileWatchBridgeStorage(named: name) {
            try FileWatchBridgeStorage.applicationSupport(named: name).fileURL.deletingLastPathComponent()
        }
    }

    private func located() throws -> FileWatchBridgeStorage {
        try file.withLock { file in
            if let file { return file }
            let found = FileWatchBridgeStorage(
                fileURL: try locateFolder().appendingPathComponent(name, isDirectory: false))
            file = found
            return found
        }
    }

    public func load() throws -> Data? { try located().load() }
    public func save(_ data: Data) throws { try located().save(data) }
    public func setAside() throws { try located().setAside() }
    public func setAsideNames() -> [String] { (try? located())?.setAsideNames() ?? [] }
    public func setAsideDate(_ name: String) -> Date? { (try? located())?.setAsideDate(name) }
    public func loadSetAside(_ name: String) throws -> Data { try located().loadSetAside(name) }
    public func removeSetAside(_ name: String) throws { try located().removeSetAside(name) }
}

/// A ``WatchBridgeStorage`` in memory, for tests and previews. Share one instance
/// between two owners to simulate a restart.
public final class InMemoryWatchBridgeStorage: WatchBridgeStorage {
    private struct State {
        var data: Data?
        var saveFailure: (any Error & Sendable)?
        var loadFailure: (any Error & Sendable)?
        var setAsideFailure: (any Error & Sendable)?
        var setAside: [(name: String, data: Data, date: Date)] = []
        var setAsideCount = 0
    }

    private let state: Mutex<State>
    private let now: @Sendable () -> Date

    /// - Parameter now: the clock that dates copies set aside (``setAsideDate(_:)``).
    public init(data: Data? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        state = Mutex(State(data: data))
        self.now = now
    }

    public var data: Data? { state.withLock { $0.data } }

    /// Makes every later `save` throw `error` (`nil` clears it).
    public func setSaveFailure(_ error: (any Error & Sendable)?) {
        state.withLock { $0.saveFailure = error }
    }

    /// Makes every later `load`, also of a copy set aside, throw `error`: the data is there,
    /// but cannot be read (`nil` clears it).
    public func setLoadFailure(_ error: (any Error & Sendable)?) {
        state.withLock { $0.loadFailure = error }
    }

    /// Makes every later `setAside` throw `error` (`nil` clears it).
    public func setSetAsideFailure(_ error: (any Error & Sendable)?) {
        state.withLock { $0.setAsideFailure = error }
    }

    public func load() throws -> Data? {
        try state.withLock { state in
            if let failure = state.loadFailure { throw failure }
            return state.data
        }
    }

    public func setAside() throws {
        try state.withLock { state in
            if let failure = state.setAsideFailure { throw failure }
            guard let data = state.data else { return }
            state.setAsideCount += 1
            state.setAside.append(("copy-\(state.setAsideCount)", data, now()))
            state.data = nil
        }
    }

    public func setAsideNames() -> [String] {
        state.withLock { $0.setAside.map(\.name) }
    }

    public func setAsideDate(_ name: String) -> Date? {
        state.withLock { $0.setAside.first { $0.name == name }?.date }
    }

    public func loadSetAside(_ name: String) throws -> Data {
        try state.withLock { state in
            if let failure = state.loadFailure { throw failure }
            guard let copy = state.setAside.first(where: { $0.name == name }) else {
                throw CocoaError(.fileNoSuchFile)
            }
            return copy.data
        }
    }

    public func removeSetAside(_ name: String) throws {
        state.withLock { $0.setAside.removeAll { $0.name == name } }
    }

    public func save(_ data: Data) throws {
        try state.withLock { state in
            if let failure = state.saveFailure { throw failure }
            state.data = data
        }
    }
}

extension WatchBridgeStorage {
    /// Decodes the stored value; `nil` when nothing is stored or it does not decode (a
    /// damaged file must not keep the app from starting; it is replaced on the next save).
    /// Only for values that can be had again; the Watch's unsent changes cannot
    /// (``WatchCommandOutbox``).
    func loadValue<Value: Decodable>(_ type: Value.Type) -> Value? {
        guard let data = try? load() else { return nil }
        return try? WatchMessageCoder.decode(type, from: data)
    }

    /// Encodes and stores `value`. Returns `false` when storing failed.
    @discardableResult
    func saveValue(_ value: some Encodable) -> Bool {
        do {
            try save(try WatchMessageCoder.encode(value))
            return true
        } catch {
            return false
        }
    }
}
