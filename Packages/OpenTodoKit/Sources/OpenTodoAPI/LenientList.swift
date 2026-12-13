import Foundation

/// A REST list read leniently: the items that decoded, and the ones that did not.
///
/// Decision (lead, WP-23): one malformed item in a list (for example an unparsable
/// `due`) must not fail the whole list. It is skipped and reported here, so the caller
/// can record a diagnostic, and the rest of the list is used. A body that is not the
/// expected list object at all is still `AppError.contract`.
public struct LenientList<Element: Sendable>: Sendable {
    public var items: [Element]
    /// The items that did not decode, in list order.
    public var skipped: [SkippedListItem]

    public init(items: [Element], skipped: [SkippedListItem] = []) {
        self.items = items
        self.skipped = skipped
    }
}

/// One list item that did not decode. Carries no values from the item, only where it
/// was and which field failed, so it is safe for logs and diagnostics.
public struct SkippedListItem: Sendable, Hashable, CustomStringConvertible {
    /// The item's position in the list, from 0.
    public var index: Int
    /// The item's `id`, when it has a string one (IDs are opaque, not personal data).
    public var id: String?
    /// The field that failed, as a dotted path inside the item (`due.date`), or `""`
    /// when the item itself has the wrong type.
    public var field: String

    public init(index: Int, id: String?, field: String) {
        self.index = index
        self.id = id
        self.field = field
    }

    public var description: String {
        "SkippedListItem(index: \(index), id: \(id ?? "unknown"), field: \(field.isEmpty ? "<item>" : field))"
    }
}

/// A JSON array decoded item by item; items that fail are collected instead of failing
/// the array.
struct LenientArray<Element: Decodable>: Decodable {
    var elements: [Element] = []
    var skipped: [SkippedListItem] = []

    init(from decoder: any Decoder) throws {
        var container = try decoder.unkeyedContainer()
        while !container.isAtEnd {
            let index = container.currentIndex
            // `Attempt` never throws, so the container always advances.
            let attempt = try container.decode(Attempt.self)
            switch attempt.result {
            case let .decoded(element):
                elements.append(element)
            case let .failed(id, field):
                skipped.append(SkippedListItem(index: index, id: id, field: field))
            }
        }
    }

    private struct Attempt: Decodable {
        enum Result {
            case decoded(Element)
            case failed(id: String?, field: String)
        }

        var result: Result

        init(from decoder: any Decoder) {
            do {
                result = .decoded(try Element(from: decoder))
            } catch {
                let depth = decoder.codingPath.count
                let path = Self.codingPath(of: error).dropFirst(depth).map { key in
                    key.intValue.map(String.init) ?? key.stringValue
                }
                result = .failed(id: try? IDProbe(from: decoder).id, field: path.joined(separator: "."))
            }
        }

        private static func codingPath(of error: any Error) -> [any CodingKey] {
            guard let error = error as? DecodingError else { return [] }
            switch error {
            case let .typeMismatch(_, context), let .valueNotFound(_, context), let .dataCorrupted(context):
                return context.codingPath
            case let .keyNotFound(key, context):
                return context.codingPath + [key]
            @unknown default:
                return []
            }
        }
    }

    private struct IDProbe: Decodable {
        var id: String
    }
}
