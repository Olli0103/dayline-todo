import Foundation

/// Where a row of equal items (the Upcoming week strip's days) goes when parts of its
/// width are reserved: on iPhone Duo the fold (a division) or the inner display's camera
/// (an occlusion) can lie across a bar that spans the whole width (issue #187). Pure, so
/// it is tested on Linux; the app reads the regions from SwiftUI's
/// `GeometryProxy.reservedRegions(kind:options:layoutDirectionBehavior:)` (iOS 27.1).
///
/// The free stretches between the reserved spans share the items in proportion to their
/// width, in order; each stretch divides its share evenly. Without reserved spans this
/// is the plain even split. When the spans leave too little room (an item would be
/// narrower than `minimumWidth`), the reserved spans are ignored: a button in the fold
/// is better than buttons too small to hit.
public enum ReservedSpanSlots {
    /// A reserved horizontal span, in the row's own coordinates (leading edge at 0).
    public struct Span: Hashable, Sendable {
        public var minX: Double
        public var maxX: Double

        public init(minX: Double, maxX: Double) {
            self.minX = minX
            self.maxX = maxX
        }
    }

    /// One item's place: its leading edge and width.
    public struct Slot: Hashable, Sendable {
        public var minX: Double
        public var width: Double

        public init(minX: Double, width: Double) {
            self.minX = minX
            self.width = width
        }
    }

    /// Room for rounding when comparing widths.
    static let tolerance = 0.5

    /// The slots of `count` items across `width`, avoiding `reserved`.
    public static func slots(count: Int, width: Double, reserved: [Span], minimumWidth: Double = 0) -> [Slot] {
        guard count > 0, width > 0 else { return [] }
        let even = evenSlots(count: count, from: 0, width: width)
        let free = freeStretches(width: width, reserved: reserved)
        guard free != [Span(minX: 0, maxX: width)] else { return even }

        // Largest remainder: every stretch gets its proportional share, rounded so the
        // shares add up to `count`.
        let total = free.reduce(0) { $0 + ($1.maxX - $1.minX) }
        guard total > 0 else { return even }
        let exact = free.map { Double(count) * ($0.maxX - $0.minX) / total }
        var shares = exact.map { Int($0.rounded(.down)) }
        // Ties go to the leading stretch.
        let remainders = exact.indices.map { exact[$0] - Double(shares[$0]) }
        let byRemainder = exact.indices.sorted { (remainders[$0], -$0) > (remainders[$1], -$1) }
        for index in byRemainder.prefix(count - shares.reduce(0, +)) {
            shares[index] += 1
        }

        var slots: [Slot] = []
        for (stretch, share) in zip(free, shares) where share > 0 {
            slots += evenSlots(count: share, from: stretch.minX, width: stretch.maxX - stretch.minX)
        }
        if slots.contains(where: { $0.width < minimumWidth - tolerance }) { return even }
        return slots
    }

    private static func evenSlots(count: Int, from minX: Double, width: Double) -> [Slot] {
        let slotWidth = width / Double(count)
        return (0..<count).map { Slot(minX: minX + Double($0) * slotWidth, width: slotWidth) }
    }

    /// The stretches of `0...width` that no span covers, in order.
    static func freeStretches(width: Double, reserved: [Span]) -> [Span] {
        let spans = reserved
            .map { Span(minX: max(0, $0.minX), maxX: min(width, $0.maxX)) }
            .filter { $0.maxX > $0.minX }
            .sorted { $0.minX < $1.minX }
        var free: [Span] = []
        var cursor = 0.0
        for span in spans {
            if span.minX > cursor { free.append(Span(minX: cursor, maxX: span.minX)) }
            cursor = max(cursor, span.maxX)
        }
        if cursor < width { free.append(Span(minX: cursor, maxX: width)) }
        return free
    }
}
