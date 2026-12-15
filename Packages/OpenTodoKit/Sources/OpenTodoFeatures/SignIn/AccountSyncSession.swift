import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository

/// The lifetime of one open repository. The app can keep several of these alive
/// without consulting the foreground selection when a status arrives.
@MainActor
final class AccountSyncSession {
    let owner: AccountID
    let opened: OpenedRepository
    let channels: AccountSyncChannels
    private var observation: Task<Void, Never>?

    init(owner: AccountID, opened: OpenedRepository, channels: AccountSyncChannels) {
        self.owner = owner
        self.opened = opened
        self.channels = channels
    }

    /// Subscribe before the launch trigger. Report every status for credential
    /// recovery, but only report a new authentication error once.
    func start(onStatus: @escaping @MainActor (AccountID, AppError?) -> Void) {
        guard observation == nil else { return }
        let stream = opened.repository.status()
        observation = Task { [owner] in
            var previous: AppError?
            for await status in stream {
                guard !Task.isCancelled else { return }
                let error = status.lastError
                onStatus(owner, error != previous && error?.requiresSignIn == true ? error : nil)
                previous = error
            }
        }
        if let target = opened.sync { channels.sync.attach(target) }
        if let source = opened.live { channels.live.attach(source) }
    }

    /// The caller awaits engine cancellation before deleting the account folder.
    func stop() -> SyncTarget? {
        guard let observation else { return nil }
        observation.cancel()
        self.observation = nil
        channels.live.detach()
        return channels.sync.detach()
    }

    deinit { observation?.cancel() }
}

/// One set per account, available even before opening the database so an expired
/// credential can stop network activity before the first launch trigger.
@MainActor
final class AccountSyncChannels {
    let transport: PausableTransport
    let sync: SyncScheduler
    let live: LiveUpdates

    init(transport: PausableTransport, sync: SyncScheduler = SyncScheduler(), live: LiveUpdates? = nil) {
        self.transport = transport
        self.sync = sync
        self.live = live ?? LiveUpdates(scheduler: sync)
    }

    func pause(because error: AppError) {
        transport.pause(because: error)
        sync.setPaused(true)
        live.setPaused(true)
    }

    func resume() {
        transport.resume()
        sync.setPaused(false)
        live.setPaused(false)
    }
}
