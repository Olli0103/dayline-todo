/// Whether anybody can see the app right now, for work that is only worth doing in front
/// of someone: the foreground sync poll (issue #414).
///
/// - iPhone: the scene phase says it all; nothing is ever reported as covered.
/// - Mac: a scene stays active while its window is on screen, also when the window is
///   completely covered by other windows, on another Space, or behind the screen saver or
///   a sleeping display. AppKit reports that as the app's occlusion state. A covered app
///   is treated like one without an active window: the 30 s poll stops, the Mac's 5 min
///   background poll and the live-updates stream go on (``SyncScheduler/backgroundPoll()``),
///   and uncovering it syncs at once, like coming to the foreground.
public struct AppVisibility: Hashable, Sendable {
    /// Any scene of the app is active.
    public var isSceneActive: Bool
    /// Mac: none of the app's windows has a visible part.
    public var isCovered: Bool

    public init(isSceneActive: Bool = false, isCovered: Bool = false) {
        self.isSceneActive = isSceneActive
        self.isCovered = isCovered
    }

    /// What ``SyncScheduler/setSceneActive(_:)`` is told: active and not covered.
    public var isInFront: Bool { isSceneActive && !isCovered }
}
