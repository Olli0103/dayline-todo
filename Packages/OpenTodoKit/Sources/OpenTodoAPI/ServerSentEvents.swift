import Foundation

/// One event of a `text/event-stream` body, as the HTML standard's "event stream
/// interpretation" dispatches it (https://html.spec.whatwg.org/multipage/server-sent-events.html).
public struct ServerSentEvent: Sendable, Hashable {
    /// The `event:` field; `message` when the event had none.
    public var type: String
    /// The `data:` lines joined with line feeds, without the last one.
    public var data: String
    /// The last `id:` seen on the stream so far (empty when none).
    public var lastEventID: String

    public init(type: String = "message", data: String, lastEventID: String = "") {
        self.type = type
        self.data = data
        self.lastEventID = lastEventID
    }
}

/// What a ``ServerSentEventParser`` reports.
public enum ServerSentEventMessage: Sendable, Hashable {
    /// A dispatched event.
    case event(ServerSentEvent)
    /// A comment line (`: ping`), without the colon and one leading space. The standard
    /// ignores comments; a client can take them as a sign that the connection is alive.
    case comment(String)
}

/// Turns the bytes of a `text/event-stream` body into events, piece by piece, as the HTML
/// standard describes it:
///
/// - The body is UTF-8; one byte order mark at the very start is skipped.
/// - Lines end with CR LF, LF or CR, also when a CR and its LF arrive in two pieces.
/// - An empty line dispatches the event. An event whose data is empty is not dispatched.
/// - `:` starts a comment. Otherwise the field name runs to the first colon, and one space
///   after the colon is removed from the value; a line without a colon is a field with an
///   empty value.
/// - `event` sets the type, `data` adds a line, `id` sets the last event ID (unless it
///   contains NUL). `retry` and unknown fields are ignored: this client keeps its own
///   reconnection delays (docs/architecture.md, "Live updates").
/// - An event that is not finished by an empty line when the stream ends is dropped.
///
/// A line or an event's data longer than ``maximumLength`` bytes throws
/// ``LineTooLong``, so a broken or hostile answer cannot make the client keep growing
/// a buffer.
public struct ServerSentEventParser: Sendable {
    /// A line or an event's data was longer than ``ServerSentEventParser/maximumLength``.
    public struct LineTooLong: Error, Sendable, Hashable {}

    /// The longest line and the most data of one event, in bytes.
    public static let maximumLength = 64 * 1024

    private var line: [UInt8] = []
    private var lineEndedWithCR = false
    private var isAtStart = true
    private var eventType = ""
    private var data = ""
    private var hasData = false
    private var lastEventID = ""

    public init() {}

    /// Reads `bytes` and returns the messages they complete, in order.
    public mutating func feed(_ bytes: some Sequence<UInt8>) throws -> [ServerSentEventMessage] {
        var messages: [ServerSentEventMessage] = []
        for byte in bytes {
            if lineEndedWithCR {
                lineEndedWithCR = false
                if byte == 0x0A { continue }
            }
            switch byte {
            case 0x0D:
                lineEndedWithCR = true
                try endLine(into: &messages)
            case 0x0A:
                try endLine(into: &messages)
            default:
                guard line.count < Self.maximumLength else { throw LineTooLong() }
                line.append(byte)
            }
        }
        return messages
    }

    private mutating func endLine(into messages: inout [ServerSentEventMessage]) throws {
        var bytes = line[...]
        line.removeAll(keepingCapacity: true)
        if isAtStart {
            isAtStart = false
            if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes = bytes.dropFirst(3) }
        }
        if bytes.isEmpty {
            dispatch(into: &messages)
            return
        }
        let text = String(decoding: bytes, as: UTF8.self)
        if text.hasPrefix(":") {
            messages.append(.comment(Self.value(text.dropFirst())))
            return
        }
        let field: Substring
        let value: String
        if let colon = text.firstIndex(of: ":") {
            field = text[..<colon]
            value = Self.value(text[text.index(after: colon)...])
        } else {
            field = text[...]
            value = ""
        }
        switch field {
        case "event":
            eventType = value
        case "data":
            guard data.utf8.count + value.utf8.count < Self.maximumLength else { throw LineTooLong() }
            if hasData { data.append("\n") }
            data.append(value)
            hasData = true
        case "id":
            if !value.contains("\u{0}") { lastEventID = value }
        default:
            break
        }
    }

    private mutating func dispatch(into messages: inout [ServerSentEventMessage]) {
        defer {
            eventType = ""
            data = ""
            hasData = false
        }
        // "If the data buffer is an empty string, set the data buffer and the event type
        // buffer to the empty string and return."
        guard hasData else { return }
        let type = eventType.isEmpty ? "message" : eventType
        messages.append(.event(ServerSentEvent(type: type, data: data, lastEventID: lastEventID)))
    }

    /// A field's value: one leading space removed.
    private static func value(_ text: Substring) -> String {
        String(text.hasPrefix(" ") ? text.dropFirst() : text)
    }
}
