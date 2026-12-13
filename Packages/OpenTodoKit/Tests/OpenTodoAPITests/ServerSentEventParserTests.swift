import Foundation
import Testing
@testable import OpenTodoAPI

/// The event stream parser against the HTML standard's interpretation rules
/// (https://html.spec.whatwg.org/multipage/server-sent-events.html, "Event stream
/// interpretation").
@Suite("Server-sent event parser")
struct ServerSentEventParserTests {
    /// Feeds `pieces` one after the other and returns everything they produced.
    func parse(_ pieces: [String]) throws -> [ServerSentEventMessage] {
        var parser = ServerSentEventParser()
        return try pieces.flatMap { try parser.feed(Array($0.utf8)) }
    }

    @Test("The documented wake-up: event: ops with a cursor, and : ping")
    func documentedStream() throws {
        let messages = try parse(["event: ops\ndata: {\"cursor\":158}\n\n: ping\n\n"])
        #expect(
            messages == [
                .event(ServerSentEvent(type: "ops", data: #"{"cursor":158}"#)),
                .comment("ping"),
            ])
    }

    @Test("CR LF, LF and CR all end lines, also when CR and LF arrive apart")
    func lineEndings() throws {
        let expected: [ServerSentEventMessage] = [
            .event(ServerSentEvent(type: "ops", data: "a")), .event(ServerSentEvent(type: "ops", data: "b")),
        ]
        #expect(try parse(["event: ops\r\ndata: a\r\n\r\nevent: ops\r\ndata: b\r\n\r\n"]) == expected)
        #expect(try parse(["event: ops\rdata: a\r\revent: ops\rdata: b\r\r"]) == expected)
        #expect(try parse(["event: ops\r", "\ndata: a\r", "\n\r", "\nevent: ops\ndata: b\n\n"]) == expected)
    }

    @Test("Pieces may split a line anywhere, even inside a UTF-8 character")
    func splitPieces() throws {
        let bytes = Array("data: Grüße\n\n".utf8)
        var parser = ServerSentEventParser()
        var messages: [ServerSentEventMessage] = []
        for byte in bytes { messages += try parser.feed([byte]) }
        #expect(messages == [.event(ServerSentEvent(data: "Grüße"))])
    }

    @Test("Several data lines are joined with line feeds; the type defaults to message")
    func multilineData() throws {
        #expect(try parse(["data: one\ndata:two\ndata\n\n"]) == [.event(ServerSentEvent(data: "one\ntwo\n"))])
    }

    @Test("Only one space after the colon is removed; a line without a colon is a field with no value")
    func fieldValues() throws {
        #expect(try parse(["data:  two spaces\n\n"]) == [.event(ServerSentEvent(data: " two spaces"))])
        #expect(try parse(["event\ndata: x\n\n"]) == [.event(ServerSentEvent(data: "x"))])
    }

    @Test("An event without data is not dispatched, and its type does not leak into the next")
    func emptyEvent() throws {
        #expect(try parse(["event: ops\n\ndata: x\n\n"]) == [.event(ServerSentEvent(data: "x"))])
        #expect(try parse(["data:\n\n"]) == [.event(ServerSentEvent(data: ""))])
    }

    @Test("id sets the last event ID unless it holds NUL; retry and unknown fields are ignored")
    func idRetryAndUnknown() throws {
        let messages = try parse(["id: 7\nretry: 10\nfoo: bar\ndata: x\n\nid: a\u{0}b\ndata: y\n\n"])
        #expect(
            messages == [
                .event(ServerSentEvent(data: "x", lastEventID: "7")),
                .event(ServerSentEvent(data: "y", lastEventID: "7")),
            ])
    }

    @Test("One byte order mark at the start is skipped")
    func byteOrderMark() throws {
        #expect(try parse(["\u{FEFF}data: x\n\n"]) == [.event(ServerSentEvent(data: "x"))])
    }

    @Test("Comments come out without the colon and one space")
    func comments() throws {
        #expect(try parse([":ping\n: hello there\n:\n"]) == [.comment("ping"), .comment("hello there"), .comment("")])
    }

    @Test("An event not finished by an empty line is never dispatched")
    func unfinishedEvent() throws {
        #expect(try parse(["event: ops\ndata: {\"cursor\":1}\n"]).isEmpty)
    }

    @Test("A line longer than the limit throws instead of growing the buffer")
    func lineTooLong() {
        var parser = ServerSentEventParser()
        let long = [UInt8](repeating: UInt8(ascii: "a"), count: ServerSentEventParser.maximumLength + 1)
        #expect(throws: ServerSentEventParser.LineTooLong.self) { try parser.feed(long) }
    }

    @Test("An event's data longer than the limit throws")
    func dataTooLong() {
        var parser = ServerSentEventParser()
        let line = "data: " + String(repeating: "a", count: 1_000) + "\n"
        let lines = String(repeating: line, count: ServerSentEventParser.maximumLength / 1_000 + 1)
        #expect(throws: ServerSentEventParser.LineTooLong.self) { try parser.feed(Array(lines.utf8)) }
    }
}
