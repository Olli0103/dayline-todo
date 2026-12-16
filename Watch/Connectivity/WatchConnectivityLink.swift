import Foundation
import Observation
import OpenTodoModel
import OpenTodoWatchBridge
import Synchronization
import WatchConnectivity

/// The Watch's real link to the iPhone app (docs/architecture.md, "Watch"):
///
/// | Direction      | Channel                                          | Message                 |
/// |----------------|--------------------------------------------------|-------------------------|
/// | iPhone → Watch | application context (latest wins)                | ``TodaySnapshot``       |
/// | Watch → iPhone | `transferUserInfo`, plus `sendMessage` if reachable | commands, oldest first |
/// | iPhone → Watch | `transferUserInfo`, plus `sendMessage` if reachable | ``Ack``              |
/// | Watch → iPhone | `sendMessage` if reachable                       | ``WatchSnapshotRequest`` |
///
/// Every message is a versioned ``WatchEnvelope``, decoded here and handed to the model
/// as a ``WatchInbound``; the model's ``WatchTodayStore`` ignores messages of another
/// schema version and asks for the update. The Watch never talks to the server. What to
/// send, and when to send it again, is decided by the store's ``WatchCommandOutbox``.
///
/// In the background (issue #149) the app's `.backgroundTask(.watchConnectivity)` calls
/// ``finishPendingContent(limit:)``, so snapshots and acks are taken in and saved while the
/// app is not on screen, instead of at its next launch.
@Observable
@MainActor
final class WatchConnectivityLink: WatchPhoneLink {
    private(set) var isPhoneReachable = false

    @ObservationIgnored var inboundHandler: (@MainActor (WatchInbound) -> Void)?
    @ObservationIgnored var reachabilityHandler: (@MainActor (Bool) -> Void)?

    @ObservationIgnored private var queuedCommandIDs: Set<CommandID> = []
    @ObservationIgnored private let session: WCSession
    /// `WCSession` holds its delegate weakly.
    @ObservationIgnored private var delegate: SessionDelegate?

    init(session: WCSession = .default) {
        self.session = session
    }

    /// Starts the session. Call once, after the handlers are set.
    func activate() {
        guard WCSession.isSupported(), delegate == nil else { return }
        let delegate = SessionDelegate(link: self)
        self.delegate = delegate
        session.delegate = delegate
        session.activate()
    }

    /// Handles what WatchConnectivity holds for the app during a background task: returns
    /// once the session is active, has handed over everything pending, and every message
    /// handed over was taken in by the model (and so saved), or after `limit`.
    func finishPendingContent(limit: Duration = .seconds(20)) async {
        guard WCSession.isSupported() else { return }
        activate()
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: limit)
        while clock.now < deadline, !Task.isCancelled {
            let isDone =
                session.activationState == .activated && !session.hasContentPending
                && (delegate?.messagesInFlight ?? 0) == 0
            if isDone { return }
            // Releases the main actor, so the messages handed over meanwhile are handled.
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    func send(_ delivery: WatchDelivery) {
        guard session.activationState == .activated,
            let envelope = try? WatchEnvelope.commands(delivery.commands)
        else { return }
        let message = envelope.dictionary
        if delivery.needsGuaranteedDelivery {
            // The new batch starts with the oldest unconfirmed command. Only this head
            // needs a queued transfer. Later commands wait for acknowledgements.
            queuedCommandIDs = Set(delivery.unconfirmedCommandIDs)
            for transfer in session.outstandingUserInfoTransfers
            where WatchEnvelope(dictionary: transfer.userInfo)?.knownKind == .commands {
                transfer.cancel()
            }
            session.transferUserInfo(message)
        }
        if session.isReachable {
            // Failures are fine: the queued transfer or a later retry delivers it.
            session.sendMessage(message, replyHandler: nil, errorHandler: nil)
        }
    }

    /// `sendMessage` starts the iPhone app in the background when it is not running, which is
    /// when the Watch's snapshot grows old.
    func requestSnapshot(_ request: WatchSnapshotRequest) {
        guard session.activationState == .activated, session.isReachable,
            let envelope = try? WatchEnvelope.snapshotRequest(request)
        else { return }
        session.sendMessage(envelope.dictionary, replyHandler: nil, errorHandler: nil)
    }

    // MARK: Events from the session delegate

    fileprivate func activated(lastContext: WatchInbound?, isReachable: Bool) {
        if let lastContext { handle(lastContext) }
        isPhoneReachable = isReachable
        // Sends before activation went nowhere: let the model send its queue now.
        reachabilityHandler?(isReachable)
    }

    fileprivate func reachabilityChanged(_ reachable: Bool) {
        guard reachable != isPhoneReachable else { return }
        isPhoneReachable = reachable
        reachabilityHandler?(reachable)
    }

    fileprivate func handle(_ inbound: WatchInbound) {
        inboundHandler?(inbound)
        if case let .ack(ack) = inbound, queuedCommandIDs.remove(ack.id) != nil, queuedCommandIDs.isEmpty {
            // Receiving the whole head of the queue makes another batch eligible, also in the background.
            reachabilityHandler?(isPhoneReachable)
        }
    }
}

/// Receives `WCSession` callbacks (on a background queue), decodes the dictionaries right
/// there, and hands only `Sendable` values to the main actor.
private final class SessionDelegate: NSObject, WCSessionDelegate, Sendable {
    let link: WatchConnectivityLink
    /// Messages handed to the main actor and not handled yet (for a background task).
    private let inFlight = Mutex(0)

    init(link: WatchConnectivityLink) {
        self.link = link
    }

    var messagesInFlight: Int { inFlight.withLock { $0 } }

    func session(
        _ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: (any Error)?
    ) {
        guard activationState == .activated else { return }
        let context = session.receivedApplicationContext
        // The snapshot received before this launch, kept by the system.
        let lastContext = context.isEmpty ? nil : WatchEnvelope.decode(context)
        let isReachable = session.isReachable
        let link = link
        onMainActor { link.activated(lastContext: lastContext, isReachable: isReachable) }
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        let isReachable = session.isReachable
        let link = link
        Task { @MainActor in link.reachabilityChanged(isReachable) }
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        forward(WatchEnvelope.decode(applicationContext))
    }

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        forward(WatchEnvelope.decode(userInfo))
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        forward(WatchEnvelope.decode(message))
    }

    private func forward(_ inbound: WatchInbound) {
        let link = link
        onMainActor { link.handle(inbound) }
    }

    /// Runs `work` on the main actor, counted in ``messagesInFlight`` until it ran.
    private func onMainActor(_ work: @escaping @MainActor @Sendable () -> Void) {
        inFlight.withLock { $0 += 1 }
        Task { @MainActor [self] in
            work()
            inFlight.withLock { $0 -= 1 }
        }
    }
}
