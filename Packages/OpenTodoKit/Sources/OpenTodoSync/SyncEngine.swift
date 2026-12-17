import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence

/// Keeps the local store and the OpenTodo server in sync with the official protocol
/// (`POST /api/v1/sync`; upstream docs/sync.md v1.15.0, docs/build-a-client.md "Path 3").
///
/// **One run** is the upstream client loop: plan a request from the outbox, send it with
/// the stored cursor, apply the answer in one store transaction, and "repeat while
/// `hasMore` or the outbox is not empty". Every exchange pushes and pulls; there is no
/// separate push or REST read.
///
/// **Atomicity.** Each step is one ``LocalStore`` transaction: (1) planning marks the
/// batch as sent; (2) applying an answer acknowledges or refuses the sent ops, records
/// the pulled ops by the winner rule, purges, rewrites the touched rows, and stores the
/// cursor, generation, clock and catch-up progress. A crash between any two steps leaves
/// the ops in the outbox with their IDs; the next run resends them and the server counts
/// them as duplicates, and pulls again from the stored cursor, which is idempotent.
///
/// **Runs** never overlap. ``sync(manual:)`` joins a run that has not started yet, or
/// queues one after the current run, so a run always starts after the call.
/// ``trigger(_:)`` decides when to run: at once, debounced after a local change, or
/// skipped for a wake-up the device has already seen. After a transient failure the engine
/// retries with backoff (``SyncEngineConfiguration/retry``) until the policy gives up;
/// `offline` waits for ``SyncTrigger/networkAvailable``.
///
/// **The server's `Retry-After`** (issue #31): no automatic run is sent before the time a
/// `429` named, at most an hour away; one retry is armed for that time while the retry
/// policy has attempts left. Only the user's own request (``sync(manual:)`` with `true`,
/// ``SyncTrigger/manual``, ``resetFailures()``) is sent before it. The wait is measured on
/// a monotonic clock, so setting the device's clock neither ends nor stretches it, and is
/// kept for the next launch (`sync_meta`), no longer than the server asked for.
///
/// **A blocked request** (issues #31 and #14): a failure that is neither transient nor a
/// verdict of OpenTodo on the ops (a Cloudflare challenge, an HTML or proxy answer, a server
/// below the supported version, Access, a rejected token) marks the sent ops failed and
/// holds them. Later ops of the same entities wait behind them, other entities are sent.
/// The first exchange that succeeds afterwards, in this run or after a restart, makes the
/// held ops sendable again in outbox order; when they are blocked again the next attempt
/// waits (``SyncEngineConfiguration/heldRetryDelay``). Ops the server refused (413,
/// `invalid_op`, another refused request, `unknown_field`, a `rejected` reason) are never
/// sent again by the engine. The table and the limits for ops failed by earlier versions
/// are in `HeldOps`.
///
/// **What the app must call:** ``trigger(_:)`` with `.launch` once the repository is
/// open, `.foreground` when a scene becomes active, `.networkAvailable` when the network
/// path becomes satisfied, `.pushHint(cursor:)` for a live-channel or push wake-up, and
/// `.periodic` from a 30 s timer while in the foreground (5 min while a live channel is
/// connected). `LiveRepository` sends `.localChange` itself.
public actor SyncEngine {
    private let store: any LocalStore
    private let transport: any SyncTransport
    private let clock: SyncEngineClock
    private let configuration: SyncEngineConfiguration
    private let broadcast = ActivityBroadcast()
    private let signals = TeamSignalBroadcast()

    private var tail: Task<SyncRunReport, Never>?
    private var queued: (id: UUID, task: Task<SyncRunReport, Never>, cursorHint: Int64?, manual: Bool)?
    private var debounce: (id: UUID, task: Task<Void, Never>, firstRequest: Date)?
    private var retryTask: Task<Void, Never>?
    private var consecutiveFailures = 0
    /// Held ops that were sent again and blocked again, in a row; and the earliest time of
    /// the next release (`HeldOps`).
    private var blockedReleases = 0
    private var releaseNotBefore: ContinuousClock.Instant?
    /// The server's `Retry-After` while it lasts (issue #31). Automatic triggers before it
    /// wait for the scheduled retry instead of sending; ``sync(manual:)`` with `true`,
    /// `.manual` and ``resetFailures()`` are the user's own request.
    private var serverRetryHint: ServerRetryHint?
    /// Changes whenever ``serverRetryHint`` is set or cleared, so a stored hint read
    /// meanwhile is not applied over a newer answer or Retry.
    private var serverRetryHintVersion = 0
    /// Whether the hint an earlier launch stored was read (or replaced) yet.
    private var restoredServerRetryHint = false
    /// What the store holds under ``serverRetryHintKey``, once known.
    private var storedServerRetryHint: StoredServerRetryHint?
    private var storedServerRetryHintIsKnown = false
    /// The write of the stored hint in progress. Writes follow one another, so the store
    /// ends with the latest hint.
    private var serverRetryHintWrite: Task<Void, Never>?
    private var recentDiagnostics: [SyncDiagnostic] = []
    /// Called at the end of every run that pulled ops of other devices (``afterPull``).
    private let afterPull: (@Sendable (SyncRunReport) async -> Void)?

    /// - Parameter afterPull: called at the end of every run that pulled ops of other
    ///   devices, after they were stored and the activity was updated, before the run
    ///   counts as finished: ``sync(manual:)`` returns after it. `LiveRepository` repairs a series
    ///   that stands on a recorded date there (issue #223). It may write to the store and
    ///   call ``trigger(_:)``, but must not wait for a run (``sync(manual:)``,
    ///   ``waitUntilIdle()``): that run would wait for this one.
    public init(
        store: any LocalStore,
        transport: any SyncTransport,
        clock: SyncEngineClock = .system,
        configuration: SyncEngineConfiguration = SyncEngineConfiguration(),
        afterPull: (@Sendable (SyncRunReport) async -> Void)? = nil
    ) {
        self.store = store
        self.transport = transport
        self.clock = clock
        self.configuration = configuration
        self.afterPull = afterPull
    }

    // MARK: - Status

    /// The current activity, then every change.
    public nonisolated func activity() -> AsyncStream<SyncActivity> {
        broadcast.stream()
    }

    /// The current activity.
    public nonisolated var currentActivity: SyncActivity {
        broadcast.value
    }

    /// What others changed on shared tasks, per exchange that pulled such a change (issue
    /// #159, ``TeamSignal``): the signals of every exchange after the call. Never from a
    /// first copy or a new member's catch-up pages.
    public nonisolated func teamSignals() -> AsyncStream<[TeamSignal]> {
        signals.stream()
    }

    /// Diagnostics of recent runs, oldest first, without repeats; at most 100.
    public func diagnostics() -> [SyncDiagnostic] {
        recentDiagnostics
    }

    /// This installation's sync device ID (`device` in every exchange), which the
    /// live-updates stream names as well (`GET /api/v1/sync/events?device=<id>`).
    public nonisolated func deviceID() async throws -> String {
        try await store.syncCheckpoint().deviceID
    }

    // MARK: - Running

    /// Runs the client loop and returns its report. Joins a run that has not started yet;
    /// otherwise queues a run after the current one.
    ///
    /// - Parameter manual: `true` (the default) for the user's own request (pull to refresh,
    ///   ⌘R, Sync Now, Retry): it is sent even before the server's `Retry-After` has passed.
    ///   A run the app starts itself passes `false` (the background flush and refresh, a
    ///   change from Siri, a Shortcut or a widget, a notification's action, docs/architecture.md,
    ///   "Error taxonomy"): before the server's time it sends nothing and reports
    ///   ``SyncRunReport/Outcome/skipped``, and the retry armed for that time sends the
    ///   changes.
    @discardableResult
    public func sync(manual: Bool = true) async -> SyncRunReport {
        await enqueueRun(cursorHint: nil, manual: manual).value
    }

    /// Reports a reason to sync; returns at once.
    public func trigger(_ trigger: SyncTrigger) {
        if trigger != .manual, deferredForServerRetryHint() { return }
        switch trigger {
        case .localChange:
            guard configuration.automaticSync else { return }
            scheduleDebounced()
        case .networkAvailable:
            retryTask?.cancel()
            retryTask = nil
            consecutiveFailures = 0
            _ = enqueueRun(cursorHint: nil)
        case let .pushHint(cursor):
            _ = enqueueRun(cursorHint: cursor)
        case .launch, .foreground, .periodic, .manual:
            _ = enqueueRun(cursorHint: nil, manual: trigger == .manual)
        }
    }

    /// Clears the last error, the backoff and the server's `Retry-After`, also the one kept
    /// for the next launch (the "Retry" action, before ``sync(manual:)``).
    public func resetFailures() async {
        consecutiveFailures = 0
        blockedReleases = 0
        releaseNotBefore = nil
        // Retry is the user's answer to the hint, wherever it was read from.
        restoredServerRetryHint = true
        clearServerRetryHint()
        retryTask?.cancel()
        retryTask = nil
        broadcast.update { activity in
            activity.lastError = nil
            activity.lastRefusal = nil
            activity.isOffline = false
        }
        await storeServerRetryHint()
    }

    /// Waits until no run is queued or running and no debounced run is pending. Backoff
    /// retries that are still sleeping are not waited for.
    public func waitUntilIdle() async {
        while true {
            if let debounce {
                await debounce.task.value
                continue
            }
            guard let current = tail else { return }
            _ = await current.value
            if debounce == nil, tail == current { return }
        }
    }

    /// Stops pending debounce and retry timers (sign-out). A running exchange finishes.
    public func cancelScheduledRuns() {
        debounce?.task.cancel()
        debounce = nil
        retryTask?.cancel()
        retryTask = nil
    }

    private func enqueueRun(cursorHint: Int64?, manual: Bool = false) -> Task<SyncRunReport, Never> {
        if let queued {
            // A run that has not started will see everything up to now.
            if queued.cursorHint != nil, cursorHint == nil { self.queued?.cursorHint = nil }
            if manual { self.queued?.manual = true }
            return queued.task
        }
        let previous = tail
        let id = UUID()
        let task = Task<SyncRunReport, Never> {
            _ = await previous?.value
            return await self.performRun(id)
        }
        tail = task
        queued = (id, task, cursorHint, manual)
        return task
    }

    private func scheduleDebounced() {
        let now = clock.now()
        let first = debounce?.firstRequest ?? now
        let deadline = min(
            now.addingTimeInterval(configuration.localChangeDelay),
            first.addingTimeInterval(configuration.localChangeMaximumDelay))
        debounce?.task.cancel()
        let id = UUID()
        let sleep = clock.sleep
        let delay = max(0, deadline.timeIntervalSince(now))
        let task = Task {
            do {
                try await sleep(delay)
            } catch {
                return
            }
            await self.fireDebounce(id)
        }
        debounce = (id, task, first)
    }

    private func fireDebounce(_ id: UUID) async {
        guard debounce?.id == id else { return }
        debounce = nil
        if deferredForServerRetryHint() { return }
        _ = await enqueueRun(cursorHint: nil).value
    }

    private func performRun(_ id: UUID) async -> SyncRunReport {
        await restoreServerRetryHint()
        var hint: Int64?
        if queued?.id == id {
            hint = queued?.cursorHint
            let manual = queued?.manual == true
            queued = nil
            // A preceding exchange may have received a 429 after this run was queued.
            if !manual, deferredForServerRetryHint() { return SyncRunReport(outcome: .skipped) }
        }
        if let hint, await isAlreadyAt(hint) {
            return SyncRunReport(outcome: .skipped)
        }
        broadcast.update { $0.isSyncing = true }
        let (report, refusal) = await runLoop()
        record(report, refusal: refusal)
        await storeServerRetryHint()
        if report.opsPulled > 0, let afterPull { await afterPull(report) }
        return report
    }

    /// `true` when the stored cursor has reached `cursor` and nothing waits to be sent
    /// ("on an `ops` event the client compares the cursor with its stored one and runs
    /// an exchange only when it is newer", docs/sync.md, "Live updates").
    private func isAlreadyAt(_ cursor: Int64) async -> Bool {
        guard let stored = try? await store.syncCheckpoint().cursor, stored >= cursor,
            let sendable = try? await store.pendingOps(.sendable, limit: 1)
        else { return false }
        return sendable.isEmpty
    }

    private func record(_ report: SyncRunReport, refusal: OpenTodoErrorCode?) {
        for diagnostic in report.diagnostics where !recentDiagnostics.contains(diagnostic) {
            recentDiagnostics.append(diagnostic)
        }
        recentDiagnostics = Array(recentDiagnostics.suffix(100))
        switch report.outcome {
        case .completed:
            consecutiveFailures = 0
            clearServerRetryHint()
            retryTask?.cancel()
            retryTask = nil
            broadcast.update { activity in
                activity = SyncActivity()
            }
        case let .stopped(error):
            consecutiveFailures += 1
            broadcast.update { activity in
                activity.isSyncing = false
                activity.isOffline = Self.meansOffline(error)
                activity.lastError = error
                activity.lastRefusal = refusal
            }
            if case let .rateLimited(retryAfter?) = error {
                let wait = min(retryAfter, Self.maximumServerRetryHint)
                holdAutomaticRuns(for: wait, retryAfter: wait)
            }
            scheduleRetry(after: error)
            // A hint longer than the policy waits for itself still gets its one retry, but
            // not once the policy has given up: the next trigger after the hint runs then.
            if consecutiveFailures < configuration.retry.maximumAttempts {
                _ = deferredForServerRetryHint()
            }
        case .skipped, .localStoreFailure, .credentialsUnavailable, .cancelled:
            broadcast.update { $0.isSyncing = false }
        }
    }

    private func scheduleRetry(after error: AppError) {
        guard configuration.automaticSync else { return }
        // RetryPolicy obeys `Retry-After` when present ("obey `Retry-After` when present",
        // docs/build-a-client.md, "Classify what came back") and never retries `offline`.
        guard
            let delay = configuration.retry.delay(
                after: error, attempt: consecutiveFailures, safeToRetry: true, jitter: configuration.jitter())
        else { return }
        retryTask?.cancel()
        let sleep = clock.sleep
        retryTask = Task {
            do {
                try await sleep(delay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self.retryNow()
        }
    }

    private func retryNow() {
        retryTask = nil
        // A manual refresh may have extended the wait since this timer was armed.
        if deferredForServerRetryHint() { return }
        _ = enqueueRun(cursorHint: nil)
    }

    /// The longest `Retry-After` the engine keeps automatic triggers back for. A longer
    /// hint (a misconfigured proxy) must not stop sync for the whole session.
    static let maximumServerRetryHint: TimeInterval = 3_600

    /// The key of the hint kept for the next launch in `sync_meta`.
    static let serverRetryHintKey = "server_retry_hint"

    /// `true` while the server's `Retry-After` has not passed (issue #31): the poll, a
    /// wake-up, the network path or a local change would only be refused again and could
    /// prolong the limit. The trigger is not lost: a retry is armed for the time the server
    /// named, unless one is already waiting. The ops stay pending with their IDs.
    private func deferredForServerRetryHint() -> Bool {
        guard let hint = serverRetryHint else { return false }
        let wait = Self.seconds(hint.deadline - clock.monotonicNow())
        guard wait > 0 else {
            clearServerRetryHint()
            return false
        }
        guard configuration.automaticSync, retryTask == nil else { return true }
        let sleep = clock.sleep
        retryTask = Task {
            do {
                try await sleep(wait)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self.retryNow()
        }
        return true
    }

    /// Holds automatic runs back for `wait` seconds of the server's `retryAfter`.
    private func holdAutomaticRuns(for wait: TimeInterval, retryAfter: TimeInterval) {
        serverRetryHintVersion += 1
        serverRetryHint = ServerRetryHint(
            deadline: clock.monotonicNow().advanced(by: .seconds(wait)),
            stored: StoredServerRetryHint(notBefore: clock.now().addingTimeInterval(wait), retryAfter: retryAfter))
    }

    private func clearServerRetryHint() {
        serverRetryHintVersion += 1
        serverRetryHint = nil
    }

    /// Reads the hint an earlier launch stored, once per engine. The wait left is what the
    /// wall clock says, but never more than the server's `Retry-After`: a clock set back
    /// since then does not stretch it (and the hint is stored again with that end, so a
    /// second launch does not start it over).
    private func restoreServerRetryHint() async {
        guard !restoredServerRetryHint else { return }
        restoredServerRetryHint = true
        let version = serverRetryHintVersion
        let key = Self.serverRetryHintKey
        let data: Data?
        do {
            data = try await store.read { tx in try tx.syncMetadata(key) }
        } catch {
            return
        }
        let stored = data.flatMap { try? JSONDecoder().decode(StoredServerRetryHint.self, from: $0) }
        // A newer answer or Retry took its place meanwhile.
        guard serverRetryHintVersion == version else { return }
        storedServerRetryHint = stored
        // A value that does not decode is replaced by the next write.
        storedServerRetryHintIsKnown = data == nil || stored != nil
        guard let stored else { return }
        let wait = min(max(0, stored.notBefore.timeIntervalSince(clock.now())), stored.retryAfter)
        guard wait > 0 else { return }
        holdAutomaticRuns(for: wait, retryAfter: stored.retryAfter)
        await storeServerRetryHint()
    }

    /// Keeps ``serverRetryHint`` for the next launch, after the writes before it.
    private func storeServerRetryHint() async {
        let previous = serverRetryHintWrite
        if previous == nil, storedServerRetryHintIsKnown, serverRetryHint?.stored == storedServerRetryHint { return }
        let write = Task {
            await previous?.value
            await self.writeServerRetryHint()
        }
        serverRetryHintWrite = write
        await write.value
        if serverRetryHintWrite == write { serverRetryHintWrite = nil }
    }

    private func writeServerRetryHint() async {
        let hint = serverRetryHint?.stored
        guard !storedServerRetryHintIsKnown || hint != storedServerRetryHint else { return }
        storedServerRetryHint = hint
        storedServerRetryHintIsKnown = true
        let key = Self.serverRetryHintKey
        let data = hint.flatMap { try? JSONEncoder().encode($0) }
        do {
            try await store.write { tx in try tx.setSyncMetadata(data, for: key) }
        } catch {
            // Only the next launch misses it; the next write tries again.
            storedServerRetryHintIsKnown = false
        }
    }

    /// A duration in seconds.
    private static func seconds(_ duration: Duration) -> TimeInterval {
        let (seconds, attoseconds) = duration.components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }

    /// Offline for the status: the server cannot be reached at all.
    static func meansOffline(_ error: AppError) -> Bool {
        switch error {
        case .offline, .tunnelUnavailable, .timeout: true
        default: false
        }
    }

    // MARK: - The client loop

    private func runLoop() async -> (SyncRunReport, OpenTodoErrorCode?) {
        var report = SyncRunReport()
        var opLimit = configuration.opsPerRequest
        var restampRounds = 0
        // Held ops are released once per run, so a block that is still there stops it.
        var mayRelease = releaseNotBefore.map { clock.monotonicNow() >= $0 } ?? true
        var released = false
        for _ in 0..<configuration.maximumExchangesPerRun {
            if Task.isCancelled {
                report.outcome = .cancelled
                return (report, nil)
            }
            let plan: ExchangePlan
            do {
                let limit = opLimit
                let bytes = configuration.bytesPerRequest
                let zone = configuration.timeZone()
                let now = clock.now()
                plan = try await store.write { tx in
                    try ExchangePlan.prepare(in: tx, opLimit: limit, byteLimit: bytes, timeZone: zone, now: now)
                }
            } catch {
                report.outcome = .localStoreFailure
                return (report, nil)
            }
            report.diagnostics += plan.caughtUp + plan.unsendable
            report.opsSent += plan.sent.count

            let response: SyncResponse
            do {
                response = try await transport.exchange(plan.request)
            } catch let error as AppError {
                // Not a verdict on the ops: kept as failed and held until an exchange succeeds.
                if HeldOps.holds(error), !(await hold(plan.sent, error: error)) {
                    report.outcome = .localStoreFailure
                    return (report, nil)
                }
                report.outcome = .stopped(error)
                return (report, nil)
            } catch let refusal as OpenTodoRefusal {
                report.diagnostics.append(.refusedRequest(statusCode: refusal.statusCode, code: refusal.code))
                let entities = Set(plan.sent.map(\.entity)).count
                if refusal.statusCode == 413 || refusal.code == .invalidOp, entities > 1 {
                    // "HTTP 413 `too_large`: Split the batch"; a 400 `invalid_op` is
                    // narrowed down the same way, so one bad entity does not hold the rest.
                    opLimit = max(1, plan.sent.count / 2)
                    continue
                }
                let error = Self.appError(for: refusal)
                // A rejected token says nothing about the ops: held until the sign-in works.
                // Every other refusal is the server's answer to this request: failed for good.
                let kept =
                    error.requiresSignIn
                    ? await hold(plan.sent, error: error) : await markFailed(plan.sent, error: error)
                guard kept else {
                    report.outcome = .localStoreFailure
                    return (report, nil)
                }
                if refusal.statusCode == 413 || refusal.code == .invalidOp {
                    // One entity the server will not take: kept as failed, the rest goes on.
                    continue
                }
                report.outcome = .stopped(error)
                return (report, refusal.code)
            } catch is CancellationError {
                report.outcome = .cancelled
                return (report, nil)
            } catch {
                // The AuthProvider could not produce credentials (a Keychain that cannot be
                // read): nothing was sent and the ops stay pending. Not a rejected token, so
                // no error that asks for a sign-in (issue #387); the next trigger tries again.
                report.outcome = .credentialsUnavailable
                return (report, nil)
            }
            report.exchanges += 1

            let result: ExchangeResult
            var releasedNow = 0
            do {
                let sent = plan.sent
                let receivedAt = clock.now()
                let release = mayRelease
                (result, releasedNow) = try await store.write { tx in
                    let result = try ExchangeApplier.apply(response, sent: sent, receivedAt: receivedAt, in: tx)
                    // The server answered: what blocked the held ops is gone.
                    let released = release && result.temporary == nil ? try HeldOps.release(in: tx) : 0
                    return (result, released)
                }
            } catch {
                report.outcome = .localStoreFailure
                return (report, nil)
            }
            report.opsAcknowledged += result.acknowledged
            report.opsPulled += result.pulled
            report.refused += result.refused
            report.diagnostics += result.diagnostics
            signals.send(result.signals)
            opLimit = configuration.opsPerRequest

            if let temporary = result.temporary {
                report.outcome = .stopped(temporary)
                return (report, nil)
            }
            mayRelease = false
            if releasedNow > 0 { released = true }
            if result.restamped > 0 {
                restampRounds += 1
                if restampRounds > 3 {
                    // The server keeps refusing the corrected clock: stop, retry later.
                    report.outcome = .stopped(.contract())
                    return (report, nil)
                }
            }
            if result.regenerated { continue }
            if result.hasMore {
                // "A page always carries at least one op" or moves the cursor; a page that
                // does neither would loop for ever.
                let progressed =
                    response.cursor > plan.cursor || !response.ops.isEmpty || response.backfillSeq != nil
                    || result.acknowledged > 0
                guard progressed else {
                    report.outcome = .stopped(.contract())
                    return (report, nil)
                }
                continue
            }
            if releasedNow > 0 { continue }
            do {
                // Ops that wait behind a held op are not sent, so they do not keep the run going.
                let more = try await store.write { tx in try ExchangePlan.hasOpsToSend(in: tx) }
                if !more {
                    if released {
                        blockedReleases = 0
                        releaseNotBefore = nil
                    }
                    report.outcome = .completed
                    return (report, nil)
                }
            } catch {
                report.outcome = .localStoreFailure
                return (report, nil)
            }
        }
        // Still more to do: the next trigger continues from the stored cursor.
        report.outcome = .completed
        return (report, nil)
    }

    /// Marks the ops of a blocked request failed and holds them (`HeldOps`). Each time ops
    /// were sent and blocked, the next release waits longer.
    private func hold(_ ops: [PendingOp], error: AppError) async -> Bool {
        guard !ops.isEmpty else { return true }
        do {
            try await store.write { tx in try HeldOps.hold(ops, error: error, in: tx) }
        } catch {
            return false
        }
        blockedReleases += 1
        let delay = min(
            configuration.heldRetryMaximumDelay,
            configuration.heldRetryDelay * pow(2, Double(min(blockedReleases - 1, 20))))
        releaseNotBefore = clock.monotonicNow().advanced(by: .seconds(delay))
        return true
    }

    private func markFailed(_ ops: [PendingOp], error: AppError) async -> Bool {
        guard !ops.isEmpty else { return true }
        do {
            try await store.markOpsFailed(ops.map(\.id), error: error)
            return true
        } catch {
            return false
        }
    }

    /// The failure recorded for a refused request: `insufficient_scope` and
    /// `token_restricted` (a token that may not sync, server-contract.md "Scopes") are
    /// ``AppError/insufficientScope`` (issue #51); another 401 makes the UI ask for another
    /// token (`unauthorized`). Any other 403 (`forbidden`: "Account or project role does
    /// not allow it", server-contract.md "401 and 403") says nothing against the token, so
    /// it never asks for a sign-in (issue #387): the changes are kept as failed. The code
    /// is kept in ``SyncActivity/lastRefusal``.
    static func appError(for refusal: OpenTodoRefusal) -> AppError {
        if refusal.isScopeProblem { return .insufficientScope }
        switch refusal.statusCode {
        case 401: return .unauthorized
        default: return .contract()
        }
    }
}

/// The server's `Retry-After` while it lasts (``SyncEngine``).
private struct ServerRetryHint {
    /// When automatic runs may be sent again, on the monotonic clock.
    var deadline: ContinuousClock.Instant
    /// What the next launch reads back.
    var stored: StoredServerRetryHint
}

/// The server's `Retry-After` as kept for the next launch (`sync_meta`): the monotonic
/// clock does not survive a restart of the device, so its end is kept on the wall clock,
/// beside the wait the server asked for, which caps it.
struct StoredServerRetryHint: Codable, Hashable, Sendable {
    /// When the wait ends on the wall clock.
    var notBefore: Date
    /// The wait the server asked for (at most an hour): the longest a launch waits,
    /// whatever the wall clock says.
    var retryAfter: TimeInterval
}
