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
    /// The stored data, or `nil` if nothing was stored yet.
    func load() throws -> Data?
    /// Replaces the stored data.
    func save(_ data: Data) throws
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

/// A ``WatchBridgeStorage`` in memory, for tests and previews. Share one instance
/// between two owners to simulate a restart.
public final class InMemoryWatchBridgeStorage: WatchBridgeStorage {
    private let state: Mutex<(data: Data?, failure: (any Error & Sendable)?)>

    public init(data: Data? = nil) {
        state = Mutex((data, nil))
    }

    public var data: Data? { state.withLock { $0.data } }

    /// Makes every later `save` throw `error` (`nil` clears it).
    public func setSaveFailure(_ error: (any Error & Sendable)?) {
        state.withLock { $0.failure = error }
    }

    public func load() throws -> Data? {
        state.withLock { $0.data }
    }

    public func save(_ data: Data) throws {
        try state.withLock { state in
            if let failure = state.failure { throw failure }
            state.data = data
        }
    }
}

extension WatchBridgeStorage {
    /// Decodes the stored value; `nil` when nothing is stored or it does not decode (a
    /// damaged file must not keep the app from starting; it is replaced on the next save).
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
