import Foundation
import Observation
import OpenTodoModel
import OpenTodoRepository

/// The repository's sync status, shared by every screen: the banner above lists,
/// "offline" hints in Search, and the "unavailable" state of empty lists.
@Observable
@MainActor
public final class StatusModel {
    /// The latest status, `nil` until the first one has arrived.
    public private(set) var status: RepositoryStatus?
    /// How many tasks with changes that were not sent yet were deleted because the server
    /// purged them or their shared project left the account
    /// (``Repository/purgedUnsentChanges()``, issue #299): above 0, the lists show a
    /// one-time notice until ``dismissPurgeNotice()``.
    public private(set) var purgedUnsentTasks = 0

    @ObservationIgnored private let repository: any Repository

    public init(repository: any Repository) {
        self.repository = repository
    }

    /// The banner to show above lists, if any. Errors that need a sign-in are left to the
    /// sign-in gate's own banner (``StatusBanner/leavingSignInToGate``, issue #123).
    public var banner: StatusBanner? { StatusBanner(status)?.leavingSignInToGate }

    /// `true` while the server can't be reached.
    public var isOffline: Bool { status?.isOffline ?? false }

    /// The one-time notice of tasks deleted with unsent changes, if any (issue #299).
    public var purgeNotice: PurgeNotice? { PurgeNotice(taskCount: purgedUnsentTasks) }

    /// Observes the repository's status and purge notice until the calling task is
    /// cancelled.
    public func run() async {
        await withDiscardingTaskGroup { group in
            group.addTask { await self.observeStatus() }
            group.addTask { await self.observePurges() }
        }
    }

    /// Dismisses the purge notice: it shows again only after the next such purge.
    public func dismissPurgeNotice() async {
        purgedUnsentTasks = 0
        await repository.dismissPurgedUnsentChanges()
    }

    private func observeStatus() async {
        for await status in repository.status() {
            self.status = status
        }
    }

    private func observePurges() async {
        for await count in repository.purgedUnsentChanges() where count != purgedUnsentTasks {
            purgedUnsentTasks = count
        }
    }

    /// Retries every change that failed to sync (the banner's and rows' Retry).
    public func retryFailedChanges() async {
        await repository.retryFailed()
    }
}

/// The one-time notice that tasks with changes not sent yet were deleted on the server
/// (issue #299): the server purged them, or their shared project left the account. The
/// changes are gone; the notice says so once and is dismissed by the user.
public struct PurgeNotice: Hashable, Sendable {
    /// How many such tasks, at least 1.
    public var taskCount: Int

    /// `nil` for no task.
    public init?(taskCount: Int) {
        guard taskCount > 0 else { return nil }
        self.taskCount = taskCount
    }
}
