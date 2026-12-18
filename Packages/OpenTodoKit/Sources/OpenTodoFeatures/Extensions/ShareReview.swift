import Observation
import OpenTodoExtensionBridge

/// The app clears this when it stops following an account. No task text goes in scene storage.
@Observable
@MainActor
public final class ShareReview {
    public private(set) var editor: Editor?

    public init() {}

    public func show(_ command: ExtensionCommand?) {
        guard editor?.command != command else { return }
        editor = command.flatMap(Editor.init)
    }

    /// All windows edit the same in-memory copy. A refresh for the same command
    /// leaves unsaved edits alone. Each new command gets a separate editor.
    @Observable
    @MainActor
    public final class Editor {
        public let command: ExtensionCommand
        public var title: String
        public var notes: String
        public var saving = false
        public var failed = false

        init?(_ command: ExtensionCommand) {
            guard case let .create(_, title, notes) = command.action else { return nil }
            self.command = command
            self.title = title
            self.notes = notes ?? ""
        }
    }
}
