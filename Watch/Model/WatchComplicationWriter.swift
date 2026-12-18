import Foundation
import OpenTodoExtensionBridge
import OpenTodoModel
import OpenTodoWatchBridge
import WidgetKit

/// Keeps what the complications and the Smart Stack card show up to date (audit G-20;
/// docs/architecture.md, "Watch"): ``WatchTodayModel`` calls ``update(snapshot:queue:calendar:)``
/// at launch and whenever its snapshot, its queue of changes or the day changes. The writer
/// makes a ``WatchComplicationSnapshot`` of the Today list, writes it to the Watch's App Group
/// folder (``WatchAppGroup/complicationFile``) and reloads the complications, but only when it
/// shows something else, and never over one made from a newer snapshot
/// (``WatchComplicationFile/update(to:now:)``: the series rule of audit G-6).
///
/// Titles reach the file only for an account's Today: signed out on the iPhone, with its sample
/// data or before the first snapshot it holds none.
@MainActor
final class WatchComplicationWriter {
    private let file: WatchComplicationFile
    private let now: () -> Date
    private let reload: @MainActor () -> Void
    /// The last one made, so an unchanged Today does not read the file again.
    private var lastMade: WatchComplicationSnapshot?

    /// - Parameter reload: asks the complications to read the file again (default: the Today
    ///   complication's timeline and the Smart Stack cards).
    init(
        file: WatchComplicationFile, now: @escaping () -> Date = { Date() },
        reload: @escaping @MainActor () -> Void = { WatchComplicationWriter.reloadComplications() }
    ) {
        self.file = file
        self.now = now
        self.reload = reload
    }

    /// The writer of the Watch's App Group folder; `nil` without one (an unsigned build). Keeps
    /// the folder out of the backups and encrypted until the first unlock, like the Watch's
    /// Today.
    static func appGroup() -> WatchComplicationWriter? {
        guard let container = WatchAppGroup.container, let file = WatchAppGroup.complicationFile else { return nil }
        container.keepOutOfBackups { url in
            var url = url
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try url.setResourceValues(values)
        }
        container.protectExistingFiles()
        return WatchComplicationWriter(file: file)
    }

    /// Writes what the complications show of `snapshot` with the Watch's own changes (`queue`)
    /// at this moment, and reloads them when the file changed.
    func update(snapshot: TodaySnapshot, queue: WatchCommandQueue, calendar: Calendar) {
        let date = now()
        let made = WatchComplicationSnapshot(snapshot: snapshot, queue: queue, now: date, calendar: calendar)
        guard made != lastMade else { return }
        lastMade = made
        if file.update(to: made, now: date) { reload() }
    }

    static func reloadComplications() {
        WidgetCenter.shared.reloadTimelines(ofKind: WatchComplicationKind.today)
        WidgetCenter.shared.invalidateRelevance(ofKind: WatchComplicationKind.dueTask)
    }
}
