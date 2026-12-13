#if canImport(SwiftUI)
import SwiftUI

/// A project's colour as a small dot before its name (owner decision Q8: a colour dot
/// until the local copy keeps completed tasks and a progress ring can be measured).
///
/// - The colour is the user's data, parsed by ``UserColor/parse(_:)`` (`#rrggbb` or
///   `#rgb`); any other value, or none, shows a neutral dot.
/// - A colour with less than 3:1 contrast against the background (very light in light
///   mode, very dark in dark mode) gets a hairline outline, so the dot keeps its shape.
/// - Hidden from VoiceOver: the dot never stands alone. The row next to it says the
///   project's name and count.
/// - It scales with Dynamic Type and sits in a 16 pt slot, the width of a list icon:
///   centred, or at the slot's leading edge where it starts a line of text (a task row's
///   metadata, design review L-10).
/// - Redacted (a placeholder row), it is a muted grey dot like the rest of the row:
///   a custom shape style ignores redaction, so the project's colour would show.
///
/// ```swift
/// Label { Text(verbatim: project.name) } icon: { ProjectColorDot(project.color) }
/// ```
public struct ProjectColorDot: View {
    private let color: String?
    private let alignment: Alignment

    @ScaledMetric(relativeTo: .body) private var slot: CGFloat = 16
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.redactionReasons) private var redactionReasons

    /// - Parameters:
    ///   - color: The project's `color` exactly as the server sends it, or `nil`.
    ///   - alignment: Where the dot sits in its slot: centred, or `.leading` to line up
    ///     with text above it.
    public init(_ color: String?, alignment: Alignment = .center) {
        self.color = color
        self.alignment = alignment
    }

    public var body: some View {
        let parsed = UserColor.parse(color)
        let diameter = slot * 0.625
        let redacted = !redactionReasons.isEmpty
        Circle()
            .fill(redacted ? AnyShapeStyle(.quaternary) : AnyShapeStyle(UserColorStyle(color)))
            .overlay {
                if !redacted, let parsed, UserColor.needsOutline(parsed, dark: colorScheme == .dark) {
                    Circle().strokeBorder(.separator, lineWidth: 1)
                }
            }
            .frame(width: diameter, height: diameter)
            .frame(width: slot, height: slot, alignment: alignment)
            .accessibilityHidden(true)
    }
}

/// A user's colour (a project's or label's `color`) as a shape style: the parsed sRGB
/// colour, or the neutral secondary colour when the value can't be read
/// (``UserColor/parse(_:)``). For small marks next to a name only, for example a label's
/// tag symbol.
///
/// ```swift
/// Image(systemName: "tag.fill").foregroundStyle(UserColorStyle(label.color))
/// ```
public struct UserColorStyle: ShapeStyle {
    public var value: String?

    public init(_ value: String?) {
        self.value = value
    }

    public func resolve(in environment: EnvironmentValues) -> Color {
        guard let color = UserColor.parse(value) else { return .secondary }
        return Color(.sRGB, red: color.red, green: color.green, blue: color.blue)
    }
}
#endif
