import Foundation
import OpenTodoCredentials
import OpenTodoModel

/// Keeps the account's time reminders in step with committed data, permission, settings
/// and the scheduling window. Account cleanup and notification writes are serialized.
@MainActor
public final class ReminderCoordinator {
    public let scheduler: ReminderScheduler
    public let settings: ReminderSettingsModel
    public private(set) var source: (any ReminderSource)?
    public private(set) var account: AccountID?

    private var tail: Task<Void, Never>?
    private var replan: Task<Void, Never>?
    private var changes: Task<Void, Never>?
    private var boundary: Task<Void, Never>?
    private var generation = 0
    private var checkedRevision: UInt64?
    private var lastWanted: [ReminderNotificationRequest]?
    private var lastReconcile: ContinuousClock.Instant?
    private var reconcileSince: ContinuousClock.Instant?
    /// The next replan writes every pending notification again (``textFormatChanged()``).
    private var rewritesText = false

    public init(scheduler: ReminderScheduler, settings: ReminderSettingsModel) {
        self.scheduler = scheduler
        self.settings = settings
        settings.onChange = { [weak self] preferences in self?.settingsChanged(preferences) }
    }

    deinit {
        changes?.cancel()
        boundary?.cancel()
    }

    /// Removes the previous account's pending and delivered reminders before scheduling
    /// the new account's. Every notification names `account`.
    public func follow(_ source: (any ReminderSource)?, account: AccountID? = nil) {
        resetSchedule()
        changes?.cancel()
        changes = nil
        self.source = source
        self.account = source == nil ? nil : account
        enqueue { coordinator in await coordinator.scheduler.removeAll() }
        guard let source else { return }
        let updates = source.reminderChanges()
        changes = Task { [weak self] in
            for await _ in updates {
                guard let self, !Task.isCancelled else { return }
                if self.settings.preferences.isEnabled, source.reminderRevision != self.checkedRevision {
                    self.reschedule()
                }
            }
        }
        reschedule()
    }

    /// Foreground entry or a system clock change rechecks permission and the OS queue.
    public func appBecameActive() {
        requestReplan(reconcileSince: .now)
    }

    /// The device's language, region, 12/24-hour setting or time zone changed (issue #416):
    /// the second line of a notification is written when it is scheduled, so every pending
    /// reminder and snoozed notification is written again, with the same identifier and
    /// firing time. The requests themselves are unchanged, which is why the plan's
    /// difference alone would leave them as they are.
    public func textFormatChanged() {
        rewritesText = true
        requestReplan(reconcileSince: .now)
    }

    /// Requests the latest plan. If one is already running, it checks for a newer
    /// committed revision before it finishes.
    @discardableResult
    public func reschedule() -> Task<Void, Never> {
        requestReplan()
    }

    /// The caller can require an OS reconciliation since the start of its refresh.
    /// A reconciliation already performed during that refresh also satisfies it.
    public func rescheduleNow(reconcileSince: ContinuousClock.Instant? = nil) async {
        guard !Task.isCancelled else { return }
        await requestReplan(reconcileSince: reconcileSince).value
    }

    /// Waits until every operation asked for so far is done.
    public func waitUntilIdle() async {
        while let current = tail {
            await current.value
            if tail == current { return }
        }
    }

    private func settingsChanged(_ preferences: ReminderPreferences) {
        if preferences.isEnabled {
            requestReplan(reconcileSince: .now)
        } else {
            resetSchedule()
            enqueue { coordinator in await coordinator.scheduler.removeAll() }
        }
    }

    private func resetSchedule() {
        generation += 1
        replan = nil
        boundary?.cancel()
        boundary = nil
        checkedRevision = nil
        lastWanted = nil
        lastReconcile = nil
        reconcileSince = nil
        rewritesText = false
    }

    @discardableResult
    private func requestReplan(reconcileSince: ContinuousClock.Instant? = nil) -> Task<Void, Never> {
        if let reconcileSince {
            self.reconcileSince = max(self.reconcileSince ?? reconcileSince, reconcileSince)
        }
        if let replan { return replan }
        let current = generation
        let task = enqueue { coordinator in
            guard current == coordinator.generation else { return }
            repeat {
                let revision = coordinator.source?.reminderRevision
                let reconcileSince = coordinator.reconcileSince
                coordinator.reconcileSince = nil
                await coordinator.performReschedule(
                    generation: current, revision: revision, reconcileSince: reconcileSince)
                guard current == coordinator.generation else { return }
                coordinator.checkedRevision = revision
                if let pending = coordinator.reconcileSince, let last = coordinator.lastReconcile, last >= pending {
                    coordinator.reconcileSince = nil
                }
            } while coordinator.reconcileSince != nil
                || coordinator.checkedRevision != coordinator.source?.reminderRevision
            coordinator.replan = nil
        }
        replan = task
        return task
    }

    private func performReschedule(
        generation current: Int, revision: UInt64?, reconcileSince: ContinuousClock.Instant?
    ) async {
        boundary?.cancel()
        boundary = nil
        guard settings.preferences.isEnabled, let source else { return }
        let started = ContinuousClock.now
        await settings.refreshAuthorization()
        guard current == generation else { return }
        guard settings.schedulesReminders else {
            lastWanted = nil
            lastReconcile = nil
            return
        }
        guard let snapshot = try? await source.reminderSnapshot(), current == generation, settings.schedulesReminders
        else { return }
        let now = scheduler.now()
        let wanted = scheduler.wanted(
            snapshot, at: now, showsTitles: settings.preferences.showsTitles, account: account)
        let needsReconcile =
            reconcileSince.map { requested in
                lastReconcile.map { $0 < requested } ?? true
            } ?? false
        let snoozes: [SnoozedReminderRequest]
        if wanted != lastWanted || needsReconcile {
            let pending = await scheduler.center.pendingReminderSchedule()
            guard current == generation else { return }
            let plan = await scheduler.apply(wanted, pending: pending.reminders)
            guard current == generation else { return }
            let rewritesSnoozes = rewritesText
            if rewritesText {
                rewritesText = false
                // Those the plan just added already have the new text.
                let added = Set(plan.add.map(\.identifier))
                let kept = wanted.filter { !added.contains($0.identifier) }
                if !kept.isEmpty { await scheduler.center.add(kept) }
            }
            // A snoozed notification is no reminder the plan writes: it is written again for
            // a new text format, and without its title and project once titles are off
            // (finding D-2), so none shows the task after the user turned titles off.
            let showsTitles = settings.preferences.showsTitles
            for snooze in pending.snoozes where rewritesSnoozes || (!showsTitles && snooze.showsTask) {
                await scheduler.center.addSnooze(showsTitles ? snooze : snooze.hidingTask())
            }
            guard current == generation else { return }
            lastWanted = wanted
            lastReconcile = started
            snoozes = pending.snoozes
        } else if revision != checkedRevision {
            snoozes = await scheduler.center.pendingSnoozes()
        } else {
            snoozes = []
        }
        guard current == generation else { return }
        // A snooze can outlive its original reminder. Check only the tasks named by
        // pending snoozes, since the scheduling snapshot omits tasks without candidates.
        let stale = await scheduler.staleSnoozeIdentifiers(snoozes, isTaskOpen: source.isTaskOpenForSnooze)
        guard current == generation else { return }
        if revision == source.reminderRevision, !stale.isEmpty {
            await scheduler.center.removePending(stale)
            guard current == generation else { return }
        }
        if let next = ReminderSelection.nextBoundary(
            snapshot, now: now, window: scheduler.window, limit: scheduler.limit, scheduled: wanted)
        {
            let delay = max(0, next.timeIntervalSince(scheduler.now()))
            boundary = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                self?.reschedule()
            }
        }
    }

    @discardableResult
    private func enqueue(
        _ operation: @escaping @Sendable @MainActor (ReminderCoordinator) async -> Void
    ) -> Task<Void, Never> {
        let previous = tail
        let task = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            await operation(self)
        }
        tail = task
        return task
    }
}
