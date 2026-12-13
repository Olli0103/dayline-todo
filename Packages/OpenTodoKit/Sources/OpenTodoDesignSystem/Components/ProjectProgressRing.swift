#if canImport(SwiftUI)
import SwiftUI

/// A project glyph with a visible track at 0% and a complete arc at 100%.
/// The navigation row supplies the accessibility value alongside the project name.
public struct ProjectProgressRing: View {
    private let color: String?
    private let progress: Double?

    @ScaledMetric(relativeTo: .body) private var diameter: CGFloat = 16
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    public init(color: String?, progress: Double?) {
        self.color = color
        self.progress = progress
    }

    public static func accessibilityValue(_ progress: Double?, locale: Locale = .current) -> Text {
        guard let progress else { return Text(verbatim: "") }
        let percentage = progress.formatted(.percent.precision(.fractionLength(0)).locale(locale))
        return Text(verbatim: Localizer(locale: locale)(.projectProgress, percentage))
    }

    public var body: some View {
        let parsed = UserColor.parse(color)
        let style = UserColorStyle(color)
        let requiresOutline = parsed.map { UserColor.needsOutline($0, dark: scheme == .dark) } ?? false
        let trackWidth = contrast == .increased ? 1.5 : 1.25
        ZStack {
            Circle()
                .strokeBorder(DesignColor.symbolNeutral, style: StrokeStyle(lineWidth: trackWidth, dash: [1, 2]))
            if let progress {
                if progress > 0 {
                    let arc = Circle().inset(by: 1.5).trim(from: 0, to: progress)
                    if requiresOutline {
                        arc.stroke(DesignColor.symbolNeutral, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    arc.stroke(style, style: StrokeStyle(lineWidth: requiresOutline ? 1.5 : 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                } else {
                    Circle()
                        .fill(style)
                        .frame(width: diameter * 0.25, height: diameter * 0.25)
                }
            }
        }
        .frame(width: diameter, height: diameter)
        .accessibilityHidden(true)
    }
}

#endif
