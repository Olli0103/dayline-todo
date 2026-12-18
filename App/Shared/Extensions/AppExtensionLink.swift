import CoreFoundation
import Foundation
import OpenTodoExtensionBridge
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import WidgetKit

/// The app's side of the App Group folder it shares with the widget extension (WP-51;
/// docs/architecture.md, "Widgets and extensions"). One for the app's lifetime.
///
/// - **Today state:** while a live account is open, its Today list is written to the
///   folder (``SharedTodayPublisher``) and the widgets reload when it changed. Like the
///   Watch's, it leaves out the tasks assigned to others while the lists do
///   (``SharedTodayFeed``). Sign-out writes the signed-out state and removes the account's
///   commands; the sign-out question counted them and its confirmation retired the account
///   in the folder already (``ExtensionSaves``, audit 1). Another account's commands stay.
/// - **Queue:** a completion queued by a widget, or a task saved from the share sheet, is
///   taken into the account's repository (``ExtensionCommandIntake``), which sends it like
///   any other change. Taken in when the account opens, when a scene becomes active, at
///   every background run and on the way to the background (issue #377), and at once when an extension tells the running app (a Darwin
///   notification).
/// - **Open requests:** the New Task control asks the app to open Quick Add; taken when a
///   scene becomes active.
///
/// Only ever started for a live account (`AppLaunchMode.sharesDataWithExtensions`):
/// fixture data and the fake sign-in never read or write the shared folder, so demo tasks
/// never reach the widgets of a device that has a live account.
@MainActor
final class AppExtensionLink {
    static let shared = AppExtensionLink()

    let shareReview = ShareReview()

    /// Set by the first ``follow(_:account:ledger:)``; `nil` before, and when the build has
    /// no App Group.
    private var container: SharedContainer?
    private var isFollowing = false
    private var publisher: SharedTodayPublisher?
    private var publishing: Task<Void, Never>?
    /// The latest change of account, in order: the previous publisher stops before the
    /// folder is reset and before the next account's Today list is written.
    private var transition: Task<Void, Never>?
    /// The account the folder follows now (``SharedAccount/id``): its sign-out removes its
    /// commands only.
    private var followedAccount: String?
    private var intake: ExtensionCommandIntake?
    /// The repository the publisher follows, for ``publishNow()``.
    private var repository: (any Repository)?
    private var isObserving = false
    private var isActive = false

    private init() {}

    /// The open account's repository (`AppAccounts`, live mode only).
    ///
    /// - Parameters:
    ///   - repository: the open account's repository; `nil` while none is open.
    ///   - account: the signed-in account's ID; `nil` once signed out, which resets the folder
    ///     (signed-out state, the account's commands removed and the account retired; every
    ///     command when no account was followed, a launch while signed out). While the
    ///     account has no open repository (an account switch, a database that could not be
    ///     opened) the widgets show the signed-out state and the queue is kept; the next
    ///     account drops what is not its own.
    ///   - ledger: where the IDs of the commands taken in are kept
    ///     (`AccountDataFolder.extensionCommandLedger`).
    func follow(_ repository: (any Repository)?, account: String?, ledger: URL?) {
        if !isFollowing {
            isFollowing = true
            container = AppGroup.container
            // The shared folder holds the account's Today list: out of backups, like the
            // account's data (security review S07).
            container?.keepOutOfBackups(AccountManager.excludeFromBackupOnDisk)
            container?.protectExistingFiles()
            observeQueue()
        }
        publishing?.cancel()
        publishing = nil
        intake = nil
        shareReview.show(nil)
        self.repository = nil
        guard let container else { return }
        let previous = publisher
        publisher = nil
        let before = transition
        let retiring = followedAccount
        followedAccount = account
        guard let account, let repository else {
            let signedOut = account == nil
            transition = Task {
                await before?.value
                await previous?.stop()
                if signedOut {
                    try? container.reset(retiring: retiring)
                } else {
                    _ = try? container.writeState(.signedOut)
                }
                AppExtensionLink.reloadWidgets()
            }
            return
        }
        let live = repository as? LiveRepository
        let next = SharedTodayPublisher(
            container: container, account: SharedAccount(id: account),
            dayStartMinutes: { live?.dayStartMinutes },
            onChange: { Task { @MainActor in AppExtensionLink.reloadWidgets() } })
        publisher = next
        self.repository = repository
        let today = SharedTodayFeed.updates(of: repository)
        let started = Task {
            await before?.value
            await previous?.stop()
        }
        transition = started
        publishing = Task {
            await started.value
            await next.run(today: today)
        }
        intake = ExtensionCommandIntake(
            container: container, accountID: account, repository: repository, ledgerFile: ledger)
        Task { await takeIn() }
        // The New Task control opened the app before the account's database was open.
        takeOpenRequest()
    }

    /// The app's scene phase (`AppAccounts`). Becoming active takes in the queue and a
    /// waiting New Task request.
    func scenePhaseChanged(isActive: Bool) {
        self.isActive = isActive
        guard isActive else { return }
        Task { await takeIn() }
        takeOpenRequest()
    }

    /// Opens Quick Add for a fresh New Task request, while the app is in front and an
    /// account is open; a request that finds the app signed out is dropped.
    private func takeOpenRequest() {
        guard isActive, let container else { return }
        if container.takeOpenRequest(now: Date()) != nil, intake != nil {
            QuickAddIntentBridge.shared.requestQuickAdd()
        }
    }

    /// Takes the queued commands into the open account's repository and sends what was
    /// stored. Returns once they are stored.
    ///
    /// - Parameter sendsChanges: `false` when the caller runs a sync right after (a
    ///   background run, the flush on the way to the background; issue #377).
    func takeIn(sendsChanges: Bool = true) async {
        guard let intake else { return }
        let report = await intake.takeIn()
        let draft = await intake.shareForReview
        guard self.intake === intake else { return }
        shareReview.show(draft)
        if report.hasChanges, sendsChanges {
            AppIntentBridge.shared.syncAfterWrite()
        }
    }

    /// Settings may be open in more than one window. Only the intake that presented
    /// this share can replace its file, and only while it belongs to the live account.
    func reviseShare(_ original: ExtensionCommand, with draft: SharedTaskDraft) async -> Bool {
        guard let intake, followedAccount == original.accountID,
            (try? await intake.reviseShare(original, with: draft)) == true,
            self.intake === intake
        else { return false }
        shareReview.show(nil)
        await takeIn()
        return true
    }

    /// After a background sync (issue #377): writes the open account's Today list as it is
    /// now, without the publisher's usual wait (the app may be suspended before it). The
    /// publisher compares it with the stored state and reloads the Today widget (its
    /// `onChange`) only when what the widget shows changed, which saves WidgetKit's reload
    /// budget. Nothing while no account is open: the signed-out state was written when the
    /// account closed.
    func publishNow() async {
        guard let publisher, let repository, let ahead = await SharedTodayFeed.current(of: repository) else { return }
        await publisher.publishNow(ahead)
    }

    /// Shows what a tapped widget asks for (`onOpenURL`); `false` for any other URL.
    ///
    /// A task is opened for the account the widget drew it for (issue #60), so only a
    /// window of that account shows it; when another account is open by now the app just
    /// comes to the front. A task link without an account (a widget entry of an earlier
    /// build) opens Today: its ID is never looked up (``OpenRequest/widget(_:)``).
    @discardableResult
    static func open(_ url: URL) -> Bool {
        guard let link = ExtensionLink(url: url) else { return false }
        if let (request, owner) = OpenRequest.widget(link) {
            AppIntentBridge.shared.request(request, owner: owner)
        } else {
            QuickAddIntentBridge.shared.requestQuickAdd()
        }
        return true
    }

    /// Today's open tasks as the Today widget counts them now, for the app icon's quick
    /// actions (WP-24, ``HomeScreenQuickAction/todayCount(state:queued:now:calendar:)``):
    /// `nil` while signed out, with nothing open, and before the link started, which it
    /// never does on fixture data.
    func todayCount(now: Date = Date()) -> Int? {
        guard let container else { return nil }
        return HomeScreenQuickAction.todayCount(
            state: container.readState(), queued: container.queuedCommands(), now: now, calendar: .autoupdatingCurrent)
    }

    /// After the widgets' Today state changed (a new list, sign-out, another account).
    private static func reloadWidgets() {
        WidgetCenter.shared.reloadTimelines(ofKind: "TodayWidget")
        #if os(iOS)
        // Today's number in the app icon's menu is the widget's (WP-24).
        AppQuickActions.shared.update()
        #endif
    }

    /// Listens for the "queue changed" notification of a widget or the New Task control
    /// while the app runs. Never removed: the link lives as long as the app.
    private func observeQueue() {
        guard !isObserving, container != nil else { return }
        isObserving = true
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(),
            { _, _, _, _, _ in
                Task { @MainActor in
                    await AppExtensionLink.shared.queueChanged()
                }
            },
            AppGroup.queueChangedNotificationName as CFString, nil, .deliverImmediately)
    }

    private func queueChanged() async {
        // The control's intent may run after the app became active (it opens the app first).
        takeOpenRequest()
        await takeIn()
    }
}
