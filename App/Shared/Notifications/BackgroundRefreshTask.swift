import Foundation
import OpenTodoFeatures

#if os(iOS)
import BackgroundTasks
#endif

/// The app's background runs (issues #156 and #377; docs/architecture.md › Sync): a sync
/// run, then the reminder notifications, the widgets and the Watch, then the next requests
/// (``BackgroundRefreshRun``).
///
/// - **iPhone:** two tasks, both listed in `BGTaskSchedulerPermittedIdentifiers`
///   (Config/OpenTodo-Info.plist) with the background modes `fetch` and `processing`:
///   - a `BGAppRefreshTask`, `<bundle id>.refresh`, asked for at the earliest 15 min after
///     the request (``BackgroundSyncSchedule``);
///   - a `BGProcessingTask`, `<bundle id>.sync`, that requires a network (not external
///     power), asked for at the earliest an hour after the request: iOS gives it minutes,
///     typically while the iPhone is idle or charging, so the run syncs twice.
///
///   iOS decides whether and when either runs; nothing here can force a run. A task's
///   expiration handler stops the run and reports failure (`setTaskCompleted(success:
///   false)`). Both are registered at every launch, also without a live session; a request
///   is submitted only after the system took the registration (``BackgroundRefreshRequests``,
///   issue #303). Every request asks for both tasks.
/// - **Mac:** while the app runs, with or without a window, an `NSBackgroundActivityScheduler`
///   about every hour for the full run, and a second one about every 5 min for the poll
///   (``BackgroundSyncLifecycle/pollTimerFired()``).
enum BackgroundRefreshTask {
    /// `<bundle id>.refresh` or `<bundle id>.sync`; matches `BGTaskSchedulerPermittedIdentifiers`.
    static func identifier(for kind: BackgroundSyncKind) -> String {
        let bundleIdentifier = Bundle.main.bundleIdentifier ?? "opentodo"
        switch kind {
        case .refresh: return BackgroundRefreshRequests.identifier(bundleIdentifier: bundleIdentifier)
        case .processing: return BackgroundRefreshRequests.processingIdentifier(bundleIdentifier: bundleIdentifier)
        }
    }

    #if os(iOS)
    /// Remembers whether the system took each registration; requests are submitted only then.
    private static let requests = BackgroundSyncRequests(
        refresh: BackgroundRefreshRequests(
            interval: BackgroundSyncSchedule.earliestStart(for: .refresh)
        ) { earliestBeginDate in
            let request = BGAppRefreshTaskRequest(identifier: identifier(for: .refresh))
            request.earliestBeginDate = earliestBeginDate
            try BGTaskScheduler.shared.submit(request)
        },
        processing: BackgroundRefreshRequests(
            interval: BackgroundSyncSchedule.earliestStart(for: .processing)
        ) { earliestBeginDate in
            let request = BGProcessingTaskRequest(identifier: identifier(for: .processing))
            request.earliestBeginDate = earliestBeginDate
            // A sync run is all it does: no network, no run. Battery power is enough.
            request.requiresNetworkConnectivity = true
            request.requiresExternalPower = false
            try BGTaskScheduler.shared.submit(request)
        })

    /// Registers both handlers, once. Must run before the app finishes launching (the app's
    /// `init()`), with or without a live session: `steps` builds a run's steps on the main
    /// actor, `nil` when there is nothing to refresh (fixture data); the task then only asks
    /// for the next run and completes.
    @MainActor
    static func register(steps: @escaping @MainActor (BackgroundSyncKind) -> BackgroundRefreshSteps?) {
        for kind in [BackgroundSyncKind.refresh, .processing] {
            requests.requests(for: kind).register {
                // The main queue, so the handler runs on the main actor.
                BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier(for: kind), using: .main) { task in
                    MainActor.assumeIsolated {
                        let runSteps = steps(kind) ?? .idle(scheduleNext: { BackgroundRefreshTask.scheduleNext() })
                        start(task, steps: runSteps)
                    }
                }
            }
        }
    }

    /// Runs one refresh in `task`; its expiration handler stops it and reports failure.
    @MainActor
    private static func start(_ task: BGTask, steps: BackgroundRefreshSteps) {
        let refresh = BackgroundRefreshRun(steps: steps)
        task.expirationHandler = { refresh.expire() }
        // BGTask may be completed from any thread; it is not marked Sendable.
        nonisolated(unsafe) let backgroundTask = task
        Task { @MainActor in
            let success = await refresh.run()
            backgroundTask.setTaskCompleted(success: success)
        }
    }

    /// Asks iOS for the next run of both tasks; nothing for a task before the system took
    /// its registration (submitting an unregistered identifier raises an exception that ends
    /// the app). A request replaces the pending one of the same task, so asking often is
    /// safe. A failure (background refresh off in the system Settings, the simulator) is
    /// ignored: the app syncs again when it is opened.
    static func scheduleNext() {
        requests.scheduleNext()
    }
    #else
    @MainActor private static var activity: NSBackgroundActivityScheduler?
    @MainActor private static var pollActivity: NSBackgroundActivityScheduler?

    /// Starts the hourly refresh while the app runs; `steps` is `nil` when there is nothing
    /// to refresh (fixture data).
    @MainActor
    static func register(steps: @escaping @MainActor (BackgroundSyncKind) -> BackgroundRefreshSteps?) {
        guard activity == nil else { return }
        let interval = BackgroundSyncSchedule.macRefreshInterval
        let scheduler = NSBackgroundActivityScheduler(identifier: identifier(for: .refresh))
        scheduler.interval = interval
        scheduler.tolerance = interval / 4
        scheduler.repeats = true
        scheduler.qualityOfService = .utility
        scheduler.schedule { completion in
            // The system's completion handler may be called from any thread.
            Task { @MainActor in
                if let runSteps = steps(.refresh) { _ = await BackgroundRefreshRun(steps: runSteps).run() }
                completion(.finished)
            }
        }
        activity = scheduler
    }

    /// Starts the poll, about every 5 min while the app runs, with or without a window
    /// (issue #377). `poll` only reports the tick; ``SyncScheduler/backgroundPoll()``
    /// decides whether anything is sent.
    @MainActor
    static func startPoll(_ poll: @escaping @MainActor () -> Void) {
        guard pollActivity == nil else { return }
        let scheduler = NSBackgroundActivityScheduler(identifier: identifier(for: .refresh) + ".poll")
        scheduler.interval = BackgroundSyncSchedule.macPollInterval
        scheduler.tolerance = BackgroundSyncSchedule.macPollTolerance
        scheduler.repeats = true
        scheduler.qualityOfService = .utility
        scheduler.schedule { completion in
            Task { @MainActor in
                poll()
                completion(.finished)
            }
        }
        pollActivity = scheduler
    }

    /// The Mac's activities repeat by themselves.
    static func scheduleNext() {}
    #endif
}
