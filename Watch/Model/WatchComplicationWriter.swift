import Foundation
import OpenTodoExtensionBridge
import OpenTodoModel
import OpenTodoWatchBridge
import WidgetKit

/// Keeps what the complications and the Smart Stack card show up to date (audit G-20;
/// docs/architecture.md, "Watch"): ``WatchTodayModel`` calls ``update(snapshot:queue:calendar:)``
/// at launch and whenever its snapshot, its queue of changes or the day changes. The writer
/// makes a ``WatchComplicationSnapshot`` of the Today list, writes it to the Watch's App Group
/// folder (``WatchAppGroup/complicationFileName``) and reloads the complications, but only when
/// it shows something else, and never over one made from a newer snapshot
/// (``WatchComplicationFile/update(to:now:)``: the series rule of audit G-6).
///
/// A write that failed is not forgotten (audit 6, ``WatchComplicationPublisher``): the same
/// snapshot handed over again is written, and ``retryPendingWrite()`` tries it again whenever the
/// model publishes without a change (when the app becomes active, at every refresh and message).
/// What it says is "done" only once the file holds it; then the same Today again does nothing.
///
/// Titles reach the file only for an account's Today: signed out on the iPhone, with its sample
/// data or before the first snapshot it holds none.
@MainActor
final class WatchComplicationWriter {
    private let publisher: WatchComplicationPublisher
    private let now: () -> Date

    /// - Parameter reload: asks the complications to read the file again (default: the Today
    ///   complication's timeline and the Smart Stack cards).
    init(
        file: WatchComplicationFile, now: @escaping () -> Date = { Date() },
        reload: @escaping @MainActor () -> Void = { WatchComplicationWriter.reloadComplications() }
    ) {
        publisher = WatchComplicationPublisher(file: file, reload: reload)
        self.now = now
    }

    /// The writer of the Watch's App Group folder; `nil` when the build names no App Group.
    ///
    /// The folder is looked up when the file is used, and again at every use until it is found
    /// (``LocatedFileWatchBridgeStorage``): while it cannot be found, writing fails and stays
    /// pending instead of being taken for done. Once found, it is kept out of the backups and
    /// encrypted until the first unlock, like the Watch's Today.
    static func appGroup() -> WatchComplicationWriter? {
        guard !WatchAppGroup.identifier.isEmpty else { return nil }
        let storage = LocatedFileWatchBridgeStorage(named: WatchAppGroup.complicationFileName) {
            guard let container = WatchAppGroup.container else { throw CocoaError(.fileNoSuchFile) }
            container.keepOutOfBackups { url in
                var url = url
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try url.setResourceValues(values)
            }
            container.protectExistingFiles()
            return container.url
        }
        return WatchComplicationWriter(file: WatchComplicationFile(storage: storage))
    }

    /// Writes what the complications show of `snapshot` with the Watch's own changes (`queue`)
    /// at this moment, and reloads them when the file changed or a failed write was settled.
    ///
    /// The forecast is made only when what it is made of changed (audit R7,
    /// ``WatchComplicationSnapshot/Inputs``): a resend, an ack or a dictated task, which the
    /// model publishes as a change of its queue, costs one pass over the queue and no forecast.
    @discardableResult
    func update(snapshot: TodaySnapshot, queue: WatchCommandQueue, calendar: Calendar) -> WatchComplicationWrite {
        let date = now()
        let inputs = WatchComplicationSnapshot.Inputs(snapshot: snapshot, queue: queue, now: date, calendar: calendar)
        return publisher.publish(inputs, now: date) {
            WatchComplicationSnapshot(inputs: inputs, now: date, calendar: calendar)
        }
    }

    /// Whether a write failed and is still to be done.
    var hasPendingWrite: Bool { publisher.pending != nil }

    /// Tries a failed write again; `nil`, without any work, when nothing is pending.
    @discardableResult
    func retryPendingWrite() -> WatchComplicationWrite? {
        guard hasPendingWrite else { return nil }
        return publisher.retryPending(now: now())
    }

    /// The Today complication's timeline, and the Smart Stack: its cards ask for their entry
    /// again (a card of a task that is gone shows Today), and the system for the tasks due soon.
    static func reloadComplications() {
        WidgetCenter.shared.reloadTimelines(ofKind: WatchComplicationKind.today)
        WidgetCenter.shared.reloadTimelines(ofKind: WatchComplicationKind.dueTask)
        WidgetCenter.shared.invalidateRelevance(ofKind: WatchComplicationKind.dueTask)
    }
}
