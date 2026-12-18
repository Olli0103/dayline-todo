#if os(macOS)
import AppKit
import Observation

/// A screen as Quick Entry sees it: its frame and its visible frame (the part the menu bar
/// and the Dock leave), in AppKit's screen coordinates.
struct QuickEntryScreen: Equatable, Sendable {
    let frame: CGRect
    let visibleFrame: CGRect

    /// Where the panel goes on this screen, and how large it may get there.
    var placement: QuickEntryPlacement { QuickEntryPlacement(visibleFrame: visibleFrame) }
}

extension QuickEntryScreen {
    @MainActor
    init(_ screen: NSScreen) {
        self.init(frame: screen.frame, visibleFrame: screen.visibleFrame)
    }
}

/// Which screens there are and which one the user works on: the system's (``system``), or
/// invented ones in tests, so no test depends on the displays of the Mac it runs on.
struct QuickEntryScreens {
    /// Every connected screen.
    let all: @MainActor () -> [QuickEntryScreen]
    /// The screen the user is working on.
    let active: @MainActor () -> QuickEntryScreen?

    /// The connected screens. The active one is `NSScreen.main`, the screen with the keyboard
    /// focus, else the first.
    @MainActor static var system: QuickEntryScreens {
        QuickEntryScreens(
            all: { NSScreen.screens.map(QuickEntryScreen.init) },
            active: { (NSScreen.main ?? NSScreen.screens.first).map(QuickEntryScreen.init) })
    }
}

/// Where the Quick Entry panel goes on one screen, and how large it may get there (U4, issue
/// #47): inside the screen's visible frame, so the title, Add and Cancel are never behind the
/// menu bar or the Dock, or off the screen, also on a small display, a zoomed one or one with a
/// large Dock. Pure geometry in AppKit's screen coordinates, the origin at the bottom left.
struct QuickEntryPlacement: Equatable {
    /// The space kept between the panel and the visible frame's edges.
    static let margin: CGFloat = 12
    /// The share of the visible frame's height above the panel when it opens.
    static let topShare: CGFloat = 0.22
    /// How far a frame may reach past an edge before it counts as outside (rounding).
    private static let tolerance: CGFloat = 0.5

    /// The screen's visible frame.
    let visibleFrame: CGRect

    /// The visible frame less the margin; the visible frame itself on a screen too small for
    /// a margin.
    var room: CGRect {
        let inset = visibleFrame.insetBy(dx: Self.margin, dy: Self.margin)
        return inset.width > 0 && inset.height > 0 ? inset : visibleFrame
    }

    /// The largest size the panel may take on this screen: the room. The panel keeps its own,
    /// smaller width where the screen has more.
    var maxSize: CGSize { room.size }

    /// The frame of a panel of `size` when it opens: centred, its top a little more than a
    /// fifth of the visible frame's height below the visible frame's top, as before U4.
    /// Where that leaves the visible frame (a small one), it moves inside the margin
    /// (``reachable(_:)``).
    func openingFrame(for size: CGSize) -> CGRect {
        let origin = CGPoint(
            x: visibleFrame.midX - size.width / 2,
            y: visibleFrame.maxY - visibleFrame.height * Self.topShare - size.height)
        return reachable(CGRect(origin: origin, size: size))
    }

    /// `frame`, moved no more than needed: a frame inside the visible frame stays where it
    /// is (the user may have moved it there). Along an axis where it leaves the visible frame,
    /// it moves inside the margin. A frame larger than the room keeps its top-left corner
    /// there, where the title is. The size never changes; ``maxSize`` limits it.
    func reachable(_ frame: CGRect) -> CGRect {
        let room = room
        var result = frame
        if frame.minX < visibleFrame.minX - Self.tolerance || frame.maxX > visibleFrame.maxX + Self.tolerance {
            result.origin.x = max(room.minX, min(frame.minX, room.maxX - frame.width))
        }
        if frame.minY < visibleFrame.minY - Self.tolerance || frame.maxY > visibleFrame.maxY + Self.tolerance {
            result.origin.y = min(room.maxY - frame.height, max(frame.minY, room.minY))
        }
        return result
    }

    /// The screen `frame` is on: the one that shows the largest part of it, as
    /// `NSWindow.screen` says. `nil` when no screen shows any of it, for example after its
    /// display was disconnected.
    static func screen(for frame: CGRect, among screens: [QuickEntryScreen]) -> QuickEntryScreen? {
        var best: (screen: QuickEntryScreen, area: CGFloat)?
        for screen in screens {
            let overlap = screen.frame.intersection(frame)
            guard !overlap.isNull else { continue }
            let area = overlap.width * overlap.height
            if area > 0, area > best?.area ?? 0 { best = (screen, area) }
        }
        return best?.screen
    }
}

/// How large the panel's content may get on the screen the panel is on (U4). The controller
/// sets it when the panel opens, is brought back, or the screens change; the panel's views
/// read it, so content taller than this scrolls instead of reaching past the screen.
@MainActor
@Observable
final class QuickEntryRoom {
    /// ``QuickEntryPlacement/maxSize`` of the panel's screen; unlimited until the panel has
    /// one.
    var maxSize = CGSize(width: CGFloat.infinity, height: .infinity)
}
#endif
