import Foundation

#if canImport(SwiftUI)
import SwiftUI
#endif

/// The column of a list row's leading symbol (design review X-4): every symbol of one
/// list sits in a column of the same fixed width, centred in it, so the titles beside
/// them start at the same place whatever the symbol (a project's colour dot, a label's
/// tag, Completed's check). 28 pt at the default text size, scaled with Dynamic Type;
/// a fixed width, never a minimum, or a wide symbol would push its title along.
///
/// ```swift
/// Label { Text(verbatim: label.name) } icon: { Image(systemName: "tag.fill").iconColumn() }
/// ```
public enum IconColumn {
    /// The column's width at the default text size.
    public static let width: CGFloat = 28
    public static let smallWidth: CGFloat = 18
}

#if canImport(SwiftUI)
extension View {
    /// Puts the view in the list's icon column (``IconColumn``): a fixed width of 28 pt,
    /// scaled with the body text, the view centred in it.
    public func iconColumn() -> some View {
        modifier(IconColumnFrame())
    }

    /// The compact symbol column in a property chip or sync label.
    func chipIconColumn() -> some View {
        modifier(IconColumnFrame(base: IconColumn.smallWidth))
    }
}

/// Implements ``SwiftUI/View/iconColumn()``.
private struct IconColumnFrame: ViewModifier {
    @ScaledMetric(relativeTo: .body) private var width: CGFloat = IconColumn.width

    init(base: CGFloat = IconColumn.width) {
        _width = ScaledMetric(wrappedValue: base, relativeTo: .body)
    }

    func body(content: Content) -> some View {
        content.frame(width: width)
    }
}
#endif
