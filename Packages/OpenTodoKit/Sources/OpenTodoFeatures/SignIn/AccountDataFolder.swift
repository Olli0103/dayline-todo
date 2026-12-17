import Foundation
import OpenTodoRepository

/// The folder that holds one account's local data: `<data directory>/<account ID>/`
/// (``AccountManager/dataFolder(for:)``). Sign-out deletes the whole folder, so whatever
/// is kept here goes with the account (issue #123): the SQLite store with the outbox, the
/// Quick Add draft, the Mac's Quick Entry draft, unsaved task edits, the iPhone's ledger of Watch commands and
/// the cached profile pictures (issue #397).
public struct AccountDataFolder: Hashable, Sendable {
    /// The folder itself.
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// The account's SQLite store (``LiveRepository``).
    public var database: URL {
        url.appendingPathComponent("store.sqlite", isDirectory: false)
    }

    /// The account's cached profile pictures (issue #397): its own and those of the people
    /// it shares projects with, where ``LiveRepository`` keeps them for ``database``.
    public var avatars: URL {
        LiveRepository.avatarFolder(forDatabaseAt: database)
    }

    /// The account's Quick Add draft (``AccountQuickAddDraftStore``).
    public var quickAddDraft: URL {
        url.appendingPathComponent("QuickAdd", isDirectory: true)
            .appendingPathComponent("draft.json", isDirectory: false)
    }

    /// The account's draft of the Mac's Quick Entry panel (``AccountSession/quickEntryDraftStore``),
    /// apart from the windows' draft so the two never overwrite each other.
    public var quickEntryDraft: URL {
        url.appendingPathComponent("QuickAdd", isDirectory: true)
            .appendingPathComponent("quick-entry-draft.json", isDirectory: false)
    }

    /// The account's unsaved title, notes, subtask and comment text (``TaskEditDraftStore``).
    public var taskEditDrafts: URL {
        url.appendingPathComponent("TaskEdits", isDirectory: true)
            .appendingPathComponent("drafts.json", isDirectory: false)
    }

    /// The iPhone's ledger of the Watch commands it took in for this account
    /// (`PhoneWatchBridge`'s storage).
    public var watchCommandLedger: URL {
        url.appendingPathComponent("WatchBridge", isDirectory: true)
            .appendingPathComponent("phone-ledger.json", isDirectory: false)
    }

    /// The ledger of the commands the app took in from its extensions' queue for this
    /// account (``ExtensionCommandIntake``, WP-51).
    public var extensionCommandLedger: URL {
        url.appendingPathComponent("Extensions", isDirectory: true)
            .appendingPathComponent("intake-ledger.json", isDirectory: false)
    }

    /// Marks the folder of a sign-in that could not be stored because the account list was
    /// unreadable (``AccountManager/store(_:)``, issue #387): who signed in, so the launch
    /// that reads the list again does not delete the folder as left over, and the same
    /// user's next sign-in gets its data and unsent changes back. Holds no secret.
    public var unsavedSignIn: URL {
        url.appendingPathComponent("unsaved-sign-in.json", isDirectory: false)
    }

    /// Hands a file the app kept outside any account (before issue #123, the Quick Add
    /// draft and the Watch command ledger) to the account that is open now: moved to
    /// `destination` in its folder unless the account has its own copy already. Without a
    /// destination (signed out), or when the account has its own, the file is deleted, so
    /// nothing of a signed-out account stays behind.
    public static func adoptUnscopedFile(at file: URL, as destination: URL?) {
        let files = FileManager.default
        guard files.fileExists(atPath: file.path) else { return }
        if let destination, !files.fileExists(atPath: destination.path) {
            try? files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? files.moveItem(at: file, to: destination)) != nil { return }
        }
        try? files.removeItem(at: file)
    }
}
