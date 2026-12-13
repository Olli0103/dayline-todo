import Foundation
import Synchronization

/// The requests for the next background refresh (issue #303): a request is submitted only
/// after the system took the task's registration.
///
/// On iPhone, `BGTaskScheduler.submit` raises an Objective-C exception (not a Swift error,
/// so `try?` does not catch it) for an identifier without a registered launch handler, and
/// registering the same identifier twice raises one too. So the app registers once, at
/// every launch and before it finishes launching, whatever the account (a launch without
/// a live session completes the task at once), remembers the system's answer here, and
/// every request goes through ``scheduleNext(now:)``.
public final class BackgroundRefreshRequests: Sendable {
    private enum Registration {
        case notYet
        case registering
        case registered
        case refused
    }

    /// How long after a request the next refresh may start at the earliest.
    public let interval: TimeInterval
    private let submit: @Sendable (_ earliestBeginDate: Date) throws -> Void
    private let registration = Mutex(Registration.notYet)

    /// - Parameter submit: Submits a request to the system, to start at the earliest at
    ///   the given date (`BGTaskScheduler.submit` on iPhone).
    public init(interval: TimeInterval, submit: @escaping @Sendable (_ earliestBeginDate: Date) throws -> Void) {
        self.interval = interval
        self.submit = submit
    }

    /// The task's identifier for the app's bundle identifier: `<bundle id>.refresh`, as in
    /// the Info.plist's `BGTaskSchedulerPermittedIdentifiers`.
    public static func identifier(bundleIdentifier: String) -> String {
        "\(bundleIdentifier).refresh"
    }

    /// The identifier of the longer run that needs a network (the iPhone's
    /// `BGProcessingTask`, issue #377): `<bundle id>.sync`, as in the Info.plist's
    /// `BGTaskSchedulerPermittedIdentifiers`.
    public static func processingIdentifier(bundleIdentifier: String) -> String {
        "\(bundleIdentifier).sync"
    }

    /// Whether the system took the registration.
    public var isRegistered: Bool {
        registration.withLock { $0 == .registered }
    }

    /// Registers the task with `register` (the system's registration; `true` when it took
    /// it) and remembers the answer. Only the first call registers; a later one returns the
    /// first answer without calling `register`.
    @discardableResult
    public func register(_ register: () -> Bool) -> Bool {
        let isFirst = registration.withLock { state in
            guard state == .notYet else { return false }
            state = .registering
            return true
        }
        guard isFirst else { return isRegistered }
        let registered = register()
        registration.withLock { $0 = registered ? .registered : .refused }
        return registered
    }

    /// Asks the system for the next refresh, at the earliest ``interval`` after `now`;
    /// `true` when the request was submitted. Nothing is submitted before a registration
    /// the system took. A failure (background refresh off in the system Settings, the
    /// simulator) is ignored: the app syncs again when it is opened.
    @discardableResult
    public func scheduleNext(now: Date = Date()) -> Bool {
        guard isRegistered else { return false }
        do {
            try submit(now.addingTimeInterval(interval))
            return true
        } catch {
            return false
        }
    }
}
