/// Where the iPhone's capture accessory puts the status of the latest change ("Completed:
/// Buy milk", "Added to Inbox") that its Undo undoes (docs/design.md, "Add Task"; plan U2).
///
/// The tab bar's accessory has a fixed height, and like the tab bar it stops growing at the
/// largest standard text size, so its one line cut a long status short ("Erledig…" at AX5).
/// At the accessibility text sizes the status therefore leaves the accessory for a bar of
/// its own just above it, where it wraps at the user's text size over the full width.
/// Undo and Add Task stay in the accessory in every placement, side by side, each with its
/// large content viewer.
///
/// - While the status shows, it is on screen or, where it is not beside Undo, Undo's
///   accessibility value, so VoiceOver finds it with Undo, also with the tab bar minimised.
/// - The wide layout's capture bar (iPad, the open iPhone Duo) keeps the status in its
///   capsule.
/// - Only what is on screen changes: the success is announced once, when the change is
///   stored, wherever the status shows.
public struct CaptureStatusPlacement: Equatable, Sendable {
    /// What holds the accessory.
    public enum Host: Equatable, Sendable, CaseIterable {
        /// The tab bar, expanded: the accessory above it.
        case tabBar
        /// The tab bar, minimised: the accessory inline with it.
        case tabBarInline
        /// The wide layout's Add Task bar, below a list.
        case captureBar
    }

    /// The status beside Undo, on one line.
    public let showsTextBesideUndo: Bool
    /// The status in the bar above the accessory, wrapping.
    public let showsTextAbove: Bool
    /// Undo's accessibility value is the status.
    public let undoCarriesText: Bool

    /// The most lines the status takes above the accessory, so a very long title leaves
    /// most of the list in sight while the status shows (it stays while VoiceOver runs):
    /// four, and two in a window of compact height (an iPhone in landscape). A longer
    /// status ends with "…"; VoiceOver reads it whole.
    public static func lineLimitAbove(isCompactHeight: Bool) -> Int {
        isCompactHeight ? 2 : 4
    }

    /// - Parameters:
    ///   - host: What holds the accessory.
    ///   - showsText: Whether the status shows at all: it times out after a few seconds
    ///     (Undo stays), and stays while VoiceOver runs.
    ///   - isAccessibilitySize: Whether the text size is one of the accessibility sizes.
    public init(host: Host, showsText: Bool, isAccessibilitySize: Bool) {
        let above =
            host != .captureBar
            && Self.showsTextAboveTabBar(showsText: showsText, isAccessibilitySize: isAccessibilitySize)
        let beside = showsText && host != .tabBarInline && !above
        showsTextBesideUndo = beside
        showsTextAbove = above
        undoCarriesText = !beside
    }

    /// Whether the bar above the tab bar's accessory shows the status. It sits in the tabs'
    /// content, so it is the same with the tab bar expanded and minimised.
    public static func showsTextAboveTabBar(showsText: Bool, isAccessibilitySize: Bool) -> Bool {
        showsText && isAccessibilitySize
    }
}
