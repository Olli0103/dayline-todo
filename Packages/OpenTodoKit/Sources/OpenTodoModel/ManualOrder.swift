import Foundation

/// The manual order of projects, sections and labels (issue #320), as upstream
/// docs/sync.md v1.15.0, "Manual order" defines it: a list sorts by `position`, ties by
/// ID; a move writes the moved item's new `position`, normally the midpoint between its
/// new neighbours (or 1,000 before the first, after the last). When no distinct number
/// fits between them, the smallest window of neighbours around the gap is renumbered
/// together with the moved item, growing outward first on the side with fewer items;
/// items the user may not write are never rewritten and bound the window. The moved
/// item's change comes first.
public enum ManualOrder {
    /// The spacing before the first item, after the last one and inside a renumbered window.
    public static let gap: Double = 1_000

    /// One item of an ordered list.
    public struct Item: Hashable, Sendable {
        public var id: String
        public var position: Double
        /// `false` for an item this user may not rewrite (a shared project they cannot edit).
        public var isWritable: Bool

        public init(id: String, position: Double, isWritable: Bool = true) {
            self.id = id
            self.position = position
            self.isWritable = isWritable
        }
    }

    /// One planned `position` write.
    public struct Change: Hashable, Sendable {
        public var id: String
        public var position: Double

        public init(id: String, position: Double) {
            self.id = id
            self.position = position
        }
    }

    /// A keyboard or menu step, or a drop at an index.
    public enum Step: Hashable, Sendable {
        case up
        case down
        case top
        case bottom
        /// The index among the other items (the list without the moved one), as a drag
        /// and drop reports it.
        case index(Int)
        /// Right before the item with this ID (a drop onto a filtered list).
        case before(String)
        /// Right after the item with this ID.
        case after(String)
    }

    /// The order rule: position ascending, then ID.
    public static func sorted(_ items: [Item]) -> [Item] {
        items.sorted { $0.position != $1.position ? $0.position < $1.position : $0.id < $1.id }
    }

    /// A position after every item but `except`: the last position plus ``gap``, or
    /// `fallback` for an empty list (sections: "positionAtEnd").
    public static func positionAtEnd(_ items: [Item], except: String? = nil, fallback: Double) -> Double {
        let positions = items.filter { $0.id != except }.map(\.position)
        guard let last = positions.max() else { return fallback }
        return last + gap
    }

    /// The writes that move `id` one step, to an edge or to an index of `items`; `nil`
    /// when it is not in the list, already there, or cannot be placed (every neighbour
    /// that would have to be renumbered is read-only).
    public static func plan(_ items: [Item], moving id: String, _ step: Step) -> [Change]? {
        let sorted = sorted(items)
        guard let from = sorted.firstIndex(where: { $0.id == id }) else { return nil }
        let others = sorted.filter { $0.id != id }
        // The index among the others the item goes to.
        let target: Int
        switch step {
        case .up: target = from - 1
        case .down: target = from + 1
        case .top: target = 0
        case .bottom: target = others.count
        case let .index(index): target = min(max(index, 0), others.count)
        case let .before(anchor):
            guard let index = others.firstIndex(where: { $0.id == anchor }) else { return nil }
            target = index
        case let .after(anchor):
            guard let index = others.firstIndex(where: { $0.id == anchor }) else { return nil }
            target = index + 1
        }
        guard target >= 0, target <= others.count, target != from else { return nil }
        guard let plan = place(id, at: target, among: others), !plan.isEmpty else { return nil }
        return plan
    }

    /// The writes that put `id` at index `k` of `list` (sorted, without the moved item).
    private static func place(_ id: String, at k: Int, among list: [Item]) -> [Change]? {
        guard !list.isEmpty else { return [Change(id: id, position: 0)] }
        // The window list[l...r] (possibly empty) is renumbered with the moved item.
        var l = k
        var r = k - 1
        while true {
            let lower = l > 0 ? list[l - 1].position : nil
            let upper = r < list.count - 1 ? list[r + 1].position : nil
            let count = r - l + 2
            if let points = spread(lower: lower, upper: upper, count: count, anchor: list[0].position) {
                let window: [Item?] = Array(list[l..<k]) + [nil] + Array(list[k..<(r + 1)])
                var mine: [Change] = []
                var others: [Change] = []
                for (index, item) in window.enumerated() {
                    if let item {
                        if item.position != points[index] { others.append(Change(id: item.id, position: points[index])) }
                    } else {
                        mine.append(Change(id: id, position: points[index]))
                    }
                }
                return mine + others
            }
            let canLeft = l > 0 && list[l - 1].isWritable
            let canRight = r < list.count - 1 && list[r + 1].isWritable
            guard canLeft || canRight else { return nil }
            if canLeft && (!canRight || k - l <= r - k + 1) { l -= 1 } else { r += 1 }
        }
    }

    /// `count` increasing positions strictly between `lower` and `upper`; an open bound
    /// spaces them ``gap`` apart from the other one. `nil` when they do not fit as
    /// distinct numbers; a window of more than one item must also leave room for about
    /// ten more bisections (a step of at least 2⁻⁴² of the larger bound).
    static func spread(lower: Double?, upper: Double?, count: Int, anchor: Double) -> [Double]? {
        switch (lower, upper) {
        case (nil, nil): return (0..<count).map { anchor + Double($0) * gap }
        case let (nil, upper?): return (0..<count).map { upper - Double(count - $0) * gap }
        case let (lower?, nil): return (0..<count).map { lower + Double($0 + 1) * gap }
        case let (lower?, upper?):
            guard upper > lower else { return nil }
            let step = (upper - lower) / Double(count + 1)
            if count > 1, step < max(abs(lower), abs(upper), 1) * pow(2, -42) { return nil }
            var result: [Double] = []
            var previous = lower
            for index in 1...count {
                let point = lower + step * Double(index)
                guard point > previous, point < upper else { return nil }
                result.append(point)
                previous = point
            }
            return result
        }
    }
}
