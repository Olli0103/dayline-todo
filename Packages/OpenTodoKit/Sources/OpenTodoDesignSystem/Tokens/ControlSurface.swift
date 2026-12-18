import Foundation

#if canImport(SwiftUI)
import SwiftUI
#endif

/// The surface of a control the app draws on glass itself: the wide layout's Add Task
/// bar, the Mac's Quick Entry panel, and the outline of a chip (issue #413). Pure, so the
/// contrast is tested on Linux.
///
/// The system's own glass (tab bar and its accessory, toolbars, the sidebar, sheets,
/// `safeAreaBar`, the glass button styles) follows Reduce Transparency and Increase
/// Contrast by itself. A surface the app draws with `glassEffect` gets the same two
/// answers here, from the app's own colours, so the text on it keeps the contrast the
/// text tokens promise:
///
/// - **Reduce Transparency:** an opaque fill instead of glass. The fill is one of the
///   backgrounds ``SecondaryTextPalette`` and ``AccentPalette`` are checked on, with a
///   hairline around it, since the fill alone is close to the list behind it.
/// - **Increase Contrast:** on the opaque fill, and around a chip's faint fill, an outline
///   of at least 3:1 against the fill and against every background the control floats
///   over (WCAG 1.4.11). Glass gets no line of its own: with Increase Contrast the
///   system's glass draws its own border, and a second one doubled it (audit H-8).
///
/// Something that only shows (``Role/decoration``), such as the badge after Move to
/// Tomorrow, is never glass: glass marks the control layer (docs/design.md, "Visual
/// language"; audit U1). It always gets the opaque fill and its line, so it does not look
/// like a control and keeps the same contrast whatever is behind it.
public enum ControlSurfacePalette {
    /// What the surface is made of.
    public enum Treatment: Hashable, Sendable {
        /// Liquid Glass.
        case glass
        /// The opaque ``fill(isDark:)``.
        case opaque
    }

    /// What the surface is behind.
    public enum Role: Hashable, Sendable {
        /// A control the app floats on glass of its own (the Add Task bar, Quick Entry).
        case control
        /// Decoration that is neither hit nor read (the completion feedback's badge).
        case decoration
    }

    /// The treatment of a control: glass, or the opaque fill with Reduce Transparency.
    public static func treatment(reduceTransparency: Bool) -> Treatment {
        reduceTransparency ? .opaque : .glass
    }

    /// The treatment of a surface for `role`: a control's
    /// (``treatment(reduceTransparency:)``), or for decoration always the opaque fill.
    public static func treatment(for role: Role, reduceTransparency: Bool) -> Treatment {
        switch role {
        case .control: treatment(reduceTransparency: reduceTransparency)
        case .decoration: .opaque
        }
    }

    /// The opaque fill that replaces glass: the grouped background in light mode, the
    /// elevated background in dark mode.
    public static func fill(isDark: Bool) -> SRGBColor {
        isDark ? SRGBColor(hex: 0x2C2C2E) : SRGBColor(hex: 0xF2F2F7)
    }

    /// The line around a surface of `treatment`, or `nil` for glass, which draws its own:
    /// none normally, a border of the system's with Increase Contrast (audit H-8).
    ///
    /// Around the opaque fill it is, with Increase Contrast, the control's boundary at 3:1
    /// or more (``minimumOutlineContrast``); without it, a hairline in the separator's grey
    /// that only sets the fill off from the list.
    public static func outline(isDark: Bool, increasedContrast: Bool, treatment: Treatment) -> SRGBColor? {
        switch treatment {
        case .glass: nil
        case .opaque:
            increasedContrast ? boundary(isDark: isDark) : isDark ? SRGBColor(hex: 0x48484A) : SRGBColor(hex: 0xC6C6C8)
        }
    }

    /// The line around a control that keeps its own faint fill (a chip): the boundary of
    /// ``outline(isDark:increasedContrast:treatment:)`` with Increase Contrast, otherwise
    /// none.
    public static func chipOutline(isDark: Bool, increasedContrast: Bool) -> SRGBColor? {
        increasedContrast ? boundary(isDark: isDark) : nil
    }

    /// The Increase Contrast line. 4.69:1 on #F2F2F7 and 3.81:1 on #DCDCDC; 4.85:1 on
    /// #2C2C2E and 3.29:1 on #464646.
    private static func boundary(isDark: Bool) -> SRGBColor {
        isDark ? SRGBColor(hex: 0x98989D) : SRGBColor(hex: 0x6C6C70)
    }

    /// The outline's width in points: 1.5 with Increase Contrast, otherwise 1.
    public static func outlineWidth(increasedContrast: Bool) -> Double {
        increasedContrast ? 1.5 : 1
    }

    /// The lowest contrast the Increase Contrast outline keeps against the fill and the
    /// backgrounds around it (WCAG 2.2, 1.4.11 Non-text Contrast).
    public static let minimumOutlineContrast = 3.0

    /// The backgrounds a floating control sits over: the ones information text is
    /// checked on (``SecondaryTextPalette``).
    public static func surroundings(isDark: Bool) -> [SRGBColor] {
        isDark ? SecondaryTextPalette.darkBackgrounds : SecondaryTextPalette.lightBackgrounds
    }
}

#if canImport(SwiftUI)
extension Color {
    fileprivate init(_ color: SRGBColor) {
        self.init(.sRGB, red: color.red, green: color.green, blue: color.blue)
    }
}

private struct ControlSurfaceModifier<Surface: InsettableShape>: ViewModifier {
    let shape: Surface
    let role: ControlSurfacePalette.Role
    let isInteractive: Bool

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let treatment = ControlSurfacePalette.treatment(for: role, reduceTransparency: reduceTransparency)
        surface(content, treatment: treatment, isDark: colorScheme == .dark)
            .overlay {
                ControlSurfaceOutline(shape: shape, kind: .surface(treatment))
            }
    }

    @ViewBuilder
    private func surface(_ content: Content, treatment: ControlSurfacePalette.Treatment, isDark: Bool) -> some View {
        switch treatment {
        case .glass:
            content.glassEffect(isInteractive ? .regular.interactive() : .regular, in: shape)
        case .opaque:
            content.background(Color(ControlSurfacePalette.fill(isDark: isDark)), in: shape)
        }
    }
}

/// The line of ``ControlSurfacePalette`` inside `shape`; nothing where the palette has
/// none. Decoration: not hit, not read.
private struct ControlSurfaceOutline<Surface: InsettableShape>: View {
    /// What the line goes around.
    enum Kind {
        /// A surface of ``ControlSurfacePalette/outline(isDark:increasedContrast:treatment:)``.
        case surface(ControlSurfacePalette.Treatment)
        /// A control with its own fill (``ControlSurfacePalette/chipOutline(isDark:increasedContrast:)``).
        case chip
    }

    let shape: Surface
    let kind: Kind

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let increased = contrast == .increased
        let isDark = colorScheme == .dark
        let color =
            switch kind {
            case .surface(let treatment):
                ControlSurfacePalette.outline(isDark: isDark, increasedContrast: increased, treatment: treatment)
            case .chip: ControlSurfacePalette.chipOutline(isDark: isDark, increasedContrast: increased)
            }
        if let color {
            shape
                .strokeBorder(Color(color), lineWidth: ControlSurfacePalette.outlineWidth(increasedContrast: increased))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

extension View {
    /// Liquid Glass behind this control, in `shape`, with the fallbacks of
    /// ``ControlSurfacePalette``: an opaque fill with Reduce Transparency, and around it
    /// an outline with Increase Contrast. The glass draws its own border then. Use it
    /// wherever the app would call `glassEffect` itself.
    ///
    /// - Parameter isInteractive: The glass reacts to touch, for a surface that is one
    ///   control (the Add Task bar).
    public func controlSurface(in shape: some InsettableShape, isInteractive: Bool = false) -> some View {
        modifier(ControlSurfaceModifier(shape: shape, role: .control, isInteractive: isInteractive))
    }

    /// The opaque fill of ``ControlSurfacePalette`` behind something that only shows
    /// (``ControlSurfacePalette/Role/decoration``), in `shape`, with its line: a hairline,
    /// with Increase Contrast the 3:1 boundary. Never glass, also without Reduce
    /// Transparency, so decoration does not look like a control (audit U1). Accent text
    /// and symbols keep 4.5:1 on it in light and dark mode.
    public func decorationSurface(in shape: some InsettableShape) -> some View {
        modifier(ControlSurfaceModifier(shape: shape, role: .decoration, isInteractive: false))
    }

    /// The Increase Contrast outline of ``ControlSurfacePalette`` inside `shape`, for a
    /// control that keeps its own fill (a chip). Nothing without Increase Contrast.
    public func controlOutline(in shape: some InsettableShape) -> some View {
        overlay {
            ControlSurfaceOutline(shape: shape, kind: .chip)
        }
    }
}
#endif
