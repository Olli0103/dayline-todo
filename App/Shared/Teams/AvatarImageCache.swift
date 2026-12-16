import CoreGraphics
import OpenTodoDesignSystem
import SwiftUI

/// The bitmaps of the toolbar's account button. A toolbar item draws its icon again on every
/// update of the bar, and rendering a view into a bitmap each time is work on the main
/// actor; the same look is drawn once.
///
/// In memory only, and only the latest few looks (light and dark, with and without the
/// sync-problem dot).
@MainActor
final class AvatarImageCache {
    /// The account button of every screen and window.
    static let toolbar = AvatarImageCache()

    /// Everything the bitmap shows besides the picture itself.
    struct Look: Hashable {
        /// The name the initial is taken from.
        var name: String?
        var hasSyncProblem: Bool
        var accent: AccentColorChoice
        var colorScheme: ColorScheme
        var contrast: ColorSchemeContrast
        var displayScale: CGFloat
        var dynamicTypeSize: DynamicTypeSize
        /// Bold Text.
        var legibilityWeight: LegibilityWeight?
        var layoutDirection: LayoutDirection

        init(name: String?, hasSyncProblem: Bool, in environment: EnvironmentValues) {
            self.name = name
            self.hasSyncProblem = hasSyncProblem
            accent = environment.accentColorChoice
            colorScheme = environment.colorScheme
            contrast = environment.colorSchemeContrast
            displayScale = environment.displayScale
            dynamicTypeSize = environment.dynamicTypeSize
            legibilityWeight = environment.legibilityWeight
            layoutDirection = environment.layoutDirection
        }
    }

    private struct Entry {
        var look: Look
        /// Kept with the bitmap, so that its identity stays its own while it is compared.
        var picture: CGImage?
        var image: CGImage
    }

    /// The latest used last.
    private var entries: [Entry] = []
    private let capacity: Int

    init(capacity: Int = 4) {
        self.capacity = capacity
    }

    /// The bitmap of `look` with `picture`, drawn with `render` when it is not there yet. A
    /// failed drawing (`nil`) is tried again the next time.
    func image(for look: Look, picture: CGImage?, render: () -> CGImage?) -> CGImage? {
        if let index = entries.firstIndex(where: { $0.look == look && $0.picture === picture }) {
            let entry = entries.remove(at: index)
            entries.append(entry)
            return entry.image
        }
        guard let image = render() else { return nil }
        entries.append(Entry(look: look, picture: picture, image: image))
        if entries.count > capacity { entries.removeFirst() }
        return image
    }
}
