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
/// **Who a run is for** (audit R3, `SyncRunOwners`). A run belongs to the callers that wait
/// for it (``sync(manual:)``, ``syncFollowingContinuations(manual:)``) and, when the engine
/// started it for its own reasons (a trigger, the debounce, a retry, the rest of a yielded
/// run), to the engine until ``cancelScheduledRuns()``. A caller whose task is cancelled
/// gives its run up at once. A run left without an owner is abandoned: the request on the
/// wire is cancelled, no further page is fetched, and a run that has not started never
/// sends. A store transaction it started still commits, so an answer the server gave is
/// kept, and the next run goes on from the stored cursor and outbox. Nothing is armed for an
/// abandoned run (no retry, no continuation); a `Retry-After` it received is still kept. A
/// caller that remains, such as the foreground's refresh, keeps the run going: the end of a
/// background task never cancels another caller's work.
///
/// **How a run ends** (audit R2). An exchange moves the run forward when the stored cursor
/// got newer, the answer is a catch-up page (`backfillSeq`) not acknowledged or seen before
/// in the run, it settled sent ops the exchange before had not (acknowledged, refused, kept
/// as failed), it restamped skewed ops, released held ones, or the server was restored
/// (once per run). Two exchanges in a row without any of it end the run as
/// ``SyncRunReport/Outcome/stalled``; an answer with a second new generation in the same run
/// is not applied, so the registers are not sent again a second time. Only `hasMore: false`
/// with nothing left to send is ``SyncRunReport/Outcome/completed``. A run that used up
/// ``SyncEngineConfiguration/maximumExchangesPerRun`` without stalling is
/// ``SyncRunReport/Outcome/yielded``: everything it applied is stored, and with automatic
/// sync the next run is queued at once, at most ``SyncEngineConfiguration/maximumContinuations``
/// in a row; ``cancelScheduledRuns()`` stops them.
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

    /// The run queued last (it may be running or have ended).
    private var tail: RunHandle?
    private var queued: QueuedRun?
    /// Who each queued or running run is for (audit R3).
    private let owners = SyncRunOwners()
    private var debounce: (id: UUID, task: Task<Void, Never>, firstRequest: Date)?
    private var retryTask: Task<Void, Never>?
    private var consecutiveFailures = 0
    /// Runs queued after a yielded run since the last run that a trigger or a caller started.
    private var continuations = 0
    /// Set by ``cancelScheduledRuns()``: no run is queued after a yielded one, and one queued
    /// already does not start. The next trigger, sync or Retry clears it.
    private var continuationsStopped = false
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
    private var interruptedAfterPull = false

    /// - Parameter afterPull: called at the end of every run that pulled ops of other
    ///   devices, after they were stored and the activity was updated, before the run
    ///   counts as finished. It inherits cancellation and, if interrupted, runs again after
    ///   the next successful exchange even if the cursor is current. `LiveRepository` repairs a series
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
    /// - Returns: the report of this run. ``SyncRunReport/Outcome/yielded`` says that work is
    ///   left; ``waitUntilIdle()`` also waits for the run queued after it.
    ///
    /// The caller owns the run while it waits (audit R3). When its task is cancelled it gives
    /// the run up at once; a run nobody else owns then stops (``SyncRunReport/Outcome/cancelled``,
    /// see "Who a run is for"), otherwise the call returns when the run ends. A caller that is
    /// cancelled already asks for nothing.
    @discardableResult
    public func sync(manual: Bool = true) async -> SyncRunReport {
        guard !Task.isCancelled else { return SyncRunReport(outcome: .cancelled) }
        continuationsStopped = false
        let caller = UUID()
        let run = enqueueRun(cursorHint: nil, manual: manual, claims: [.caller(caller, follows: false)])
        return await wait(for: run, as: caller)
    }

    /// Runs like ``sync(manual:)``, then stays with the rest of a yielded run: the runs the
    /// engine queues after it, at most ``SyncEngineConfiguration/maximumContinuations`` (with
    /// automatic sync only), which belong to this caller from the moment they are queued. They
    /// go on after ``cancelScheduledRuns()`` while the caller waits, and stop with it when its
    /// task is cancelled (audit R3). For work that has only the time it was given: the
    /// background refresh and flush, a notification's action, a series action.
    ///
    /// - Returns: the report of the last run it waited for; ``SyncRunReport/Outcome/yielded``
    ///   when work is still left once the continuations are used up.
    @discardableResult
    public func syncFollowingContinuations(manual: Bool = true) async -> SyncRunReport {
        guard !Task.isCancelled else { return SyncRunReport(outcome: .cancelled) }
        continuationsStopped = false
        let caller = UUID()
        // What it still owns when it stops waiting (a continuation it does not wait for) is
        // given up; a run nobody else owns then stops.
        defer { owners.withdraw(caller) }
        var observed = enqueueRun(cursorHint: nil, manual: manual, claims: [.caller(caller, follows: true)])
        var report = await wait(for: observed, as: caller)
        // The run queued after a yielded one is the newest (`tail`) and carries this caller
        // already; a run somebody queued meanwhile is joined like any run that has not ended.
        for _ in 0..<configuration.maximumContinuations {
            guard report.outcome == .yielded, !Task.isCancelled, let next = tail, next != observed else { break }
            _ = owners.claim(next.id, [.caller(caller, follows: true)])
            observed = next
            report = await wait(for: next, as: caller)
        }
        return report
    }

    /// A recurrence action needs a complete pull before it can interpret a missing record.
    /// Join the bounded follow-up work without issuing another manual request (which would
    /// reset the allowance and bypass Retry-After). A depleted allowance is not offline.
    /// The action owns the follow-up runs (``syncFollowingContinuations(manual:)``): the end
    /// of a background task elsewhere does not cut them off.
    @discardableResult
    package func syncForOccurrence() async throws -> SyncRunReport.Outcome {
        let outcome = await syncFollowingContinuations().outcome
        try Task.checkCancellation()
        if outcome == .yielded { throw currentActivity.lastError ?? AppError.timeout() }
        return outcome
    }

    /// Waits for `run` as `caller`. When the caller's task is cancelled it gives up its runs
    /// at once, from the cancelling thread (a run left without an owner is cancelled), and
    /// returns when the run ends.
    private func wait(for run: RunHandle, as caller: UUID) async -> SyncRunReport {
        let owners = owners
        return await withTaskCancellationHandler {
            await run.task.value
        } onCancel: {
            owners.withdraw(caller)
        }
    }

    /// Reports a reason to sync; returns at once.
    public func trigger(_ trigger: SyncTrigger) {
        continuationsStopped = false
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
        continuationsStopped = false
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
    /// retries that are still sleeping are not waited for. It watches and owns nothing; a
    /// cancelled waiter stops after the run it was waiting for.
    public func waitUntilIdle() async {
        while !Task.isCancelled {
            if let debounce {
                await debounce.task.value
                continue
            }
            guard let current = tail else { return }
            _ = await current.task.value
            if debounce == nil, tail == current { return }
        }
    }

    /// Stops what the engine would run by itself (sign-out, the end of background time):
    /// pending debounce and retry timers, the runs that would follow a yielded one, and the
    /// runs it queued or started for its own reasons (audit R3). Such a run that no caller
    /// waits for stops at its next safe point: its request on the wire is cancelled, a
    /// transaction it started commits, no further page is fetched, and one that has not
    /// started never sends. A run a caller still waits for goes on, and so does the rest of
    /// a yielded run that a caller follows (``syncFollowingContinuations(manual:)``).
    public func cancelScheduledRuns() {
        debounce?.task.cancel()
        debounce = nil
        retryTask?.cancel()
        retryTask = nil
        continuationsStopped = true
        owners.releaseEngine()
    }

    /// The callers of the run queued now and whether the engine wants it itself (tests).
    func queuedRunOwners() -> (callers: Int, engine: Bool)? {
        queued.flatMap { owners.owners(of: $0.handle.id) }
    }

    /// Queues a run with `claims` as its owners (and the followers of `followersOf`), or
    /// adds them to the run queued already, which then sees everything up to now. A queued
    /// run that was abandoned meanwhile is not joined: a new one is queued after it.
    private func enqueueRun(
        cursorHint: Int64?, manual: Bool = false, continuation: Bool = false,
        claims: [SyncRunOwners.Claim] = [.engine], followersOf source: UUID? = nil
    ) -> RunHandle {
        if let queued, owners.claim(queued.handle.id, claims, followersOf: source) {
            // A run that has not started will see everything up to now.
            if queued.cursorHint != nil, cursorHint == nil { self.queued?.cursorHint = nil }
            if manual { self.queued?.manual = true }
            // Somebody else asked for it too: no longer only the rest of a yielded run.
            if !continuation { self.queued?.continuation = false }
            return queued.handle
        }
        let previous = tail
        let id = UUID()
        let task = Task<SyncRunReport, Never> {
            _ = await previous?.task.value
            return await self.performRun(id)
        }
        // Before the run can start: it needs this actor, which is busy until we return.
        owners.register(id, task: task, claims: claims, followersOf: source)
        let handle = RunHandle(id: id, task: task)
        tail = handle
        queued = QueuedRun(handle: handle, cursorHint: cursorHint, manual: manual, continuation: continuation)
        return handle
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
        _ = await enqueueRun(cursorHint: nil).task.value
    }

    private func performRun(_ id: UUID) async -> SyncRunReport {
        defer { owners.finished(id) }
        await restoreServerRetryHint()
        if Task.isCancelled {
            // Abandoned before it started (audit R3): nobody wants it any more.
            if queued?.handle.id == id { queued = nil }
            return endWithoutExchange(.cancelled)
        }
        var hint: Int64?
        if let run = queued, run.handle.id == id {
            hint = run.cursorHint
            queued = nil
            // Only the rest of a yielded run counts against the continuations allowed in a
            // row; one stopped by cancelScheduledRuns() was abandoned unless a caller follows it.
            if !run.continuation { continuations = 0 }
            // A preceding exchange may have received a 429 after this run was queued.
            if !run.manual, deferredForServerRetryHint() { return endWithoutExchange(.skipped) }
        }
        if let hint, await isAlreadyAt(hint) {
            return endWithoutExchange(.skipped)
        }
        broadcast.update { $0.isSyncing = true }
        let (report, refusal) = await runLoop()
        // Abandoned on the way (audit R3): what it stored is kept, nothing is armed for it.
        record(report, refusal: refusal, run: id, abandoned: Task.isCancelled)
        await storeServerRetryHint()
        if let afterPull, report.opsPulled > 0 || (interruptedAfterPull && report.outcome == .completed) {
            // Repairs can ask the server for occurrence dates. They share the run's
            // lifetime even though the transaction that advanced the cursor has ended.
            await afterPull(report)
            interruptedAfterPull = Task.isCancelled
        }
        return report
    }

    /// A run that sends nothing. The status stops saying syncing, which a yielded run left
    /// on for the run queued after it.
    private func endWithoutExchange(_ outcome: SyncRunReport.Outcome) -> SyncRunReport {
        broadcast.update { $0.isSyncing = false }
        return SyncRunReport(outcome: outcome)
    }

    /// Queues the rest of the yielded run `id`, at most ``SyncEngineConfiguration/maximumContinuations``
    /// in a row; `true` when it did. Not before the server's `Retry-After`: the queued run is
    /// automatic. It belongs to the callers that follow run `id` and, unless
    /// ``cancelScheduledRuns()`` stopped the continuations, to the engine (audit R3).
    private func queueContinuation(after id: UUID) -> Bool {
        guard configuration.automaticSync, !continuationsStopped || owners.isFollowed(id),
            continuations < configuration.maximumContinuations
        else { return false }
        continuations += 1
        _ = enqueueRun(
            cursorHint: nil, continuation: true, claims: continuationsStopped ? [] : [.engine], followersOf: id)
        return true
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

    /// Takes in how run `id` ended. For a run its owners gave up (`abandoned`, audit R3) the
    /// status, the server's `Retry-After` and what it stored are kept, but nothing is armed:
    /// no retry and no continuation run without an owner; the next trigger runs.
    private func record(_ report: SyncRunReport, refusal: OpenTodoErrorCode?, run id: UUID, abandoned: Bool) {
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
        case .yielded:
            // A manual page can succeed during Retry-After. The remaining pages are
            // automatic, so preserve the deadline (also on disk) and its wake-up.
            if deferredForServerRetryHint(arming: !abandoned) {
                broadcast.update { $0.isSyncing = false }
                return
            }
            consecutiveFailures = 0
            retryTask?.cancel()
            retryTask = nil
            let continues = !abandoned && queueContinuation(after: id)
            broadcast.update { activity in
                activity = SyncActivity(isSyncing: continues)
            }
        case .stalled:
            // The server's answers do not move: nothing retries them by a timer (the
            // retry policy never retries `contract`); the next trigger runs again.
            consecutiveFailures += 1
            broadcast.update { activity in
                activity.isSyncing = false
                activity.isOffline = false
                activity.lastError = .contract()
                activity.lastRefusal = nil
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
            guard !abandoned else { return }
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
    /// named, unless one is already waiting. The ops stay pending with their IDs. With
    /// `arming` set to `false` (a run its owners gave up) nothing is armed: the next trigger
    /// after the time arms it.
    private func deferredForServerRetryHint(arming: Bool = true) -> Bool {
        guard let hint = serverRetryHint else { return false }
        let wait = Self.seconds(hint.deadline - clock.monotonicNow())
        guard wait > 0 else {
            clearServerRetryHint()
            return false
        }
        guard arming, configuration.automaticSync, retryTask == nil else { return true }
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
        let store = store
        let data: Data?
        do {
            // Read once per engine: a run abandoned meanwhile must not lose it (audit R3).
            data = try await Task { try await store.read { tx in try tx.syncMetadata(key) } }.value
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

    /// A store transaction of the run that its cancellation does not interrupt (audit R3):
    /// once started it commits, so a batch marked sent or an answer the server gave is
    /// stored whole (the app's store, GRDB, would roll a cancelled task's write back and the
    /// answer would be lost). The loop checks for cancellation between the steps.
    private func commit<R: Sendable>(
        _ body: @escaping @Sendable (any LocalStoreTransaction) throws -> R
    ) async throws -> R {
        let store = store
        return try await Task { try await store.write(body) }.value
    }

    private func runLoop() async -> (SyncRunReport, OpenTodoErrorCode?) {
        var report = SyncRunReport()
        var opLimit = configuration.opsPerRequest
        var restampRounds = 0
        // Held ops are released once per run, so a block that is still there stops it.
        var mayRelease = releaseNotBefore.map { clock.monotonicNow() >= $0 } ?? true
        var released = false
        var progress = RunProgress()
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
                plan = try await commit { tx in
                    try ExchangePlan.prepare(in: tx, opLimit: limit, byteLimit: bytes, timeZone: zone, now: now)
                }
            } catch {
                report.outcome = .localStoreFailure
                return (report, nil)
            }
            if Task.isCancelled {
                // Abandoned while the batch was planned: it waits in the outbox with its IDs.
                report.outcome = .cancelled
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
            guard plan.accountsForBatch(response) else {
                report.outcome = .stopped(.contract())
                return (report, nil)
            }

            let result: ExchangeResult
            var releasedNow = 0
            do {
                let sent = plan.sent
                let receivedAt = clock.now()
                let release = mayRelease
                let mayRestore = progress.restores < Self.maximumRestoresPerRun
                // The answer is in: it is stored whole even when the run is abandoned now.
                let applied: (ExchangeResult, Int)? = try await commit { tx in
                    // A second restore within one run is two servers answering in turn, not a
                    // backup: re-emitting every register again would only send it all twice.
                    // Not applied, as if the answer had been lost; the sent ops stay queued.
                    if !mayRestore, try Self.namesNewGeneration(response, in: tx) { return nil }
                    let result = try ExchangeApplier.apply(response, sent: sent, receivedAt: receivedAt, in: tx)
                    // The server answered: what blocked the held ops is gone.
                    let released = release && result.temporary == nil ? try HeldOps.release(in: tx) : 0
                    return (result, released)
                }
                guard let applied else {
                    report.outcome = .stalled
                    return (report, nil)
                }
                (result, releasedNow) = applied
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
            progress.record(
                plan, response: response, result: result, settled: Self.settledOps(response, sent: plan.sent),
                released: releasedNow)
            if result.regenerated { continue }
            if result.hasMore {
                // "A page always carries at least one op" and moves the cursor (or is a new
                // catch-up page); a page repeated without either would loop for ever.
                guard !progress.isStalled else {
                    report.outcome = .stalled
                    return (report, nil)
                }
                continue
            }
            if releasedNow > 0 { continue }
            do {
                // Ops that wait behind a held op are not sent, so they do not keep the run going.
                let more = try await commit { tx in try ExchangePlan.hasOpsToSend(in: tx) }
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
            // An exchange that sent nothing may be followed by changes made meanwhile; a
            // second one in a row that settles nothing will not move either.
            guard !progress.isStalled else {
                report.outcome = .stalled
                return (report, nil)
            }
        }
        // The requests are used up without a stall and work is left: the next run goes on
        // from the stored cursor and outbox.
        report.outcome = .yielded
        return (report, nil)
    }

    /// Restores (a changed `generation`) a run applies; a further one stops it as stalled.
    static let maximumRestoresPerRun = 1

    /// `true` when `response` names a generation other than the stored one (docs/sync.md,
    /// "Log generation"; ``ExchangeApplier`` resets for it).
    private static func namesNewGeneration(_ response: SyncResponse, in tx: any LocalStoreTransaction) throws -> Bool {
        guard !response.generation.isEmpty, let stored = try tx.syncCheckpoint().generation else { return false }
        return response.generation != stored
    }

    /// The sent ops the answer settled: acknowledged, refused for good, or kept as failed
    /// (`unknown_field`). Not those to be restamped or retried after a rate limit.
    private static func settledOps(_ response: SyncResponse, sent: [PendingOp]) -> Set<OpID> {
        let answer = ExchangeApplier.Classification(response, sent: sent)
        return Set(answer.acknowledged).union(answer.final.map(\.opID)).union(answer.unknownField)
    }

    /// Marks the ops of a blocked request failed and holds them (`HeldOps`). Each time ops
    /// were sent and blocked, the next release waits longer.
    private func hold(_ ops: [PendingOp], error: AppError) async -> Bool {
        guard !ops.isEmpty else { return true }
        do {
            try await commit { tx in try HeldOps.hold(ops, error: error, in: tx) }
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
        let ids = ops.map(\.id)
        do {
            // The server's verdict on these ops: stored even when the run is abandoned now.
            try await commit { tx in try tx.markOpsFailed(ids, error: error) }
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

/// A queued or running run (``SyncEngine``): its ID in ``SyncRunOwners`` and its task.
private struct RunHandle: Equatable, Sendable {
    let id: UUID
    let task: Task<SyncRunReport, Never>
}

/// A run waiting for the one before it (``SyncEngine``).
private struct QueuedRun {
    var handle: RunHandle
    /// The cursor of a wake-up: skipped when the store is there and nothing waits to be sent.
    var cursorHint: Int64?
    /// The user's own request: sent before the server's `Retry-After`.
    var manual: Bool
    /// Only the rest of a yielded run, which nobody else asked for since.
    var continuation: Bool
}

/// Whether the exchanges of one run move it forward (``SyncEngine``, "How a run ends").
private struct RunProgress {
    /// Exchanges in a row that moved nothing forward.
    private(set) var idleExchanges = 0
    /// New generations applied in this run.
    private(set) var restores = 0
    /// Catch-up pages (`backfillSeq`) answered in this run.
    private var catchUpPages: Set<Int64> = []
    /// The ops the exchange before settled: settling them again is no news.
    private var settledBefore: Set<OpID> = []

    /// `true` once two exchanges in a row moved nothing forward.
    var isStalled: Bool { idleExchanges >= 2 }

    /// Takes in one applied exchange.
    mutating func record(
        _ plan: ExchangePlan, response: SyncResponse, result: ExchangeResult, settled: Set<OpID>, released: Int
    ) {
        let cursorAdvanced = response.cursor > plan.cursor
        var newCatchUpPage = false
        if let page = response.backfillSeq, page != plan.request.backfillAck {
            newCatchUpPage = catchUpPages.insert(page).inserted
        }
        let newlySettled = !settled.isSubset(of: settledBefore)
        settledBefore = settled
        if result.regenerated { restores += 1 }
        let advanced =
            cursorAdvanced || newCatchUpPage || newlySettled || result.restamped > 0 || released > 0
            || result.regenerated
        idleExchanges = advanced ? 0 : idleExchanges + 1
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
