#if canImport(SwiftUI)
import SwiftUI

/// One combination of the appearance and accessibility settings that every component
/// is checked in (docs/design.md "Design acceptance"): light or dark, the default or
/// the largest accessibility text size, standard or increased contrast, with or
/// without Reduce Transparency, and with or without Differentiate Without Color.
///
/// Used by `#Preview`s (``PreviewMatrix``) and by the snapshot tests, so both look at
/// exactly the same variants.
public struct PreviewVariant: Hashable, Sendable, Identifiable, CustomStringConvertible {
    public var colorScheme: ColorScheme
    public var dynamicTypeSize: DynamicTypeSize
    public var increasedContrast: Bool
    public var reduceTransparency: Bool
    /// Differentiate Without Color. Only components whose colour carries meaning
    /// (the task row's priority tint) change with it, so it is not part of ``all``
    /// but has its own list, ``withoutColor``.
    public var differentiateWithoutColor: Bool

    public init(
        colorScheme: ColorScheme = .light,
        dynamicTypeSize: DynamicTypeSize = PreviewVariant.defaultTextSize,
        increasedContrast: Bool = false,
        reduceTransparency: Bool = false,
        differentiateWithoutColor: Bool = false
    ) {
        self.colorScheme = colorScheme
        self.dynamicTypeSize = dynamicTypeSize
        self.increasedContrast = increasedContrast
        self.reduceTransparency = reduceTransparency
        self.differentiateWithoutColor = differentiateWithoutColor
    }

    /// The system's default text size ("Large").
    public static let defaultTextSize = DynamicTypeSize.large
    /// The largest accessibility text size (AX5).
    public static let largestTextSize = DynamicTypeSize.accessibility5

    /// Light, default text size, standard contrast, transparency on.
    public static let standard = PreviewVariant()

    /// All 16 combinations: appearance × text size × contrast × transparency.
    public static let all: [PreviewVariant] = [ColorScheme.light, .dark].flatMap { scheme in
        [defaultTextSize, largestTextSize].flatMap { size in
            [false, true].flatMap { contrast in
                [false, true].map { transparency in
                    PreviewVariant(
                        colorScheme: scheme, dynamicTypeSize: size,
                        increasedContrast: contrast, reduceTransparency: transparency)
                }
            }
        }
    }

    /// The stress cases only: light and dark at the largest text size with increased
    /// contrast and Reduce Transparency.
    public static let extremes: [PreviewVariant] = [ColorScheme.light, .dark].map { scheme in
        PreviewVariant(
            colorScheme: scheme, dynamicTypeSize: largestTextSize,
            increasedContrast: true, reduceTransparency: true)
    }

    /// Differentiate Without Color in light and dark, at the default text size and at
    /// the stress case (largest text, increased contrast, Reduce Transparency).
    public static let withoutColor: [PreviewVariant] =
        ([standard, PreviewVariant(colorScheme: .dark)] + extremes).map { variant in
            var variant = variant
            variant.differentiateWithoutColor = true
            return variant
        }

    public var id: String { description }

    /// A stable, file-name-safe name, for example `dark-ax5-contrast-opaque`, with
    /// `-nocolor` for Differentiate Without Color. Snapshot reference images are named
    /// after it.
    public var description: String {
        [
            colorScheme == .dark ? "dark" : "light",
            dynamicTypeSize == Self.largestTextSize ? "ax5"
                : dynamicTypeSize == Self.defaultTextSize ? "default" : "\(dynamicTypeSize)",
            increasedContrast ? "contrast" : "standard",
            reduceTransparency ? "opaque" : "transparent",
            differentiateWithoutColor ? "nocolor" : nil,
        ].compactMap { $0 }.joined(separator: "-")
    }
}

extension View {
    /// Applies a ``PreviewVariant`` through the environment, on the system
    /// background of that appearance.
    ///
    /// SwiftUI exposes `colorSchemeContrast`, `accessibilityReduceTransparency` and
    /// `accessibilityDifferentiateWithoutColor` read-only; the underscored
    /// environment keys used here are SwiftUI's own writable counterparts, meant for
    /// previews and tests. In snapshot tests on iOS the appearance, text size and
    /// contrast are also applied as `UITraitCollection` traits (UIKit has no trait
    /// for Differentiate Without Color).
    public func previewVariant(_ variant: PreviewVariant) -> some View {
        // The background comes first so the environment below applies to it too.
        self
            .background(.background)
            .environment(\.colorScheme, variant.colorScheme)
            .dynamicTypeSize(variant.dynamicTypeSize)
            .environment(\._colorSchemeContrast, variant.increasedContrast ? .increased : .standard)
            .environment(\._accessibilityReduceTransparency, variant.reduceTransparency)
            .environment(\._accessibilityDifferentiateWithoutColor, variant.differentiateWithoutColor)
    }
}

/// Shows its content once per ``PreviewVariant``, each labelled with the variant's
/// name. For `#Preview`s:
///
/// ```swift
/// #Preview("TaskRow matrix") {
///     PreviewMatrix { TaskRow(task: task, onToggleCompletion: {}) }
/// }
/// ```
public struct PreviewMatrix<Content: View>: View {
    private let variants: [PreviewVariant]
    private let width: CGFloat?
    private let content: () -> Content

    /// - Parameters:
    ///   - variants: Which variants to show; all 16 by default.
    ///   - width: A fixed content width (for example an iPhone's 390 pt), or `nil`.
    ///   - content: The view under test.
    public init(
        _ variants: [PreviewVariant] = PreviewVariant.all,
        width: CGFloat? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.variants = variants
        self.width = width
        self.content = content
    }

    public var body: some View {
        ScrollView([.vertical, .horizontal]) {
            LazyVStack(alignment: .leading, spacing: 24) {
                ForEach(variants) { variant in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: variant.description)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        content()
                            .padding()
                            .frame(width: width)
                            .previewVariant(variant)
                            .clipShape(.rect(cornerRadius: 8))
                    }
                }
            }
            .padding()
        }
    }
}
#endif
