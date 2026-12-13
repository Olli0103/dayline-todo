import XCTest

/// Waiting for the text in a text field or text view (issue #232).
///
/// Typed text is not there the moment `typeText` returns. XCTest hands the string to
/// the simulator and goes on; on a loaded CI runner the keys reached the app 6.3 s
/// later (the first test on a freshly booted simulator clone), and on another run the
/// whole simulator was starved for about 8 s right after typing, so that one query of
/// the field took more than 4 s. A wait built on `XCTNSPredicateExpectation` with
/// 5 s read the field only once or twice in that time: it evaluates about once a
/// second, spends more than a second capturing a debug description after each miss,
/// and cancels a query still in flight at its deadline. The failure then only said
/// "XCTAssertTrue failed".
///
/// ``XCTestCase/waitForValue(_:of:timeout:_:file:line:)`` reads the value itself, four
/// times a second, for up to ``TextValue/timeout``, and compares it exactly. When it
/// gives up, the failure names the value it last read (or why there was none) and the
/// element, and the element's debug description is attached.
enum TextValue {
    /// How long typed or restored text may take to show in a field: well past the 6.3 s
    /// key delay and the 8 s stall seen on CI runners.
    static let timeout: TimeInterval = 15

    /// The pause between two reads.
    static let interval: TimeInterval = 0.25
}

extension XCTestCase {
    /// Waits until `element`'s value is exactly `expected`; otherwise fails the test with
    /// the value last read and the element it came from.
    /// - Returns: Whether the value was `expected`.
    @MainActor
    @discardableResult
    func waitForValue(
        _ expected: String,
        of element: XCUIElement,
        timeout: TimeInterval = TextValue.timeout,
        _ message: @autoclosure () -> String = "",
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        var reading = TextValueReading(element)
        while reading.value != expected {
            guard Date() < deadline else {
                let attachment = XCTAttachment(string: element.debugDescription)
                attachment.name = "Debug description of the element that was waited for"
                add(attachment)
                let context = message()
                XCTFail(
                    (context.isEmpty ? "" : context + ": ")
                        + "expected value \(quoted(expected)) within \(Int(timeout)) s, last read: \(reading)",
                    file: file, line: line)
                return false
            }
            RunLoop.current.run(until: Date().addingTimeInterval(TextValue.interval))
            reading = TextValueReading(element)
        }
        return true
    }
}

/// One read of an element's value: the value and what was read, or why nothing was.
private struct TextValueReading: CustomStringConvertible {
    /// The value as text; `nil` when the element couldn't be read or has no text value.
    let value: String?
    let description: String

    @MainActor
    init(_ element: XCUIElement) {
        let snapshot: any XCUIElementSnapshot
        do {
            snapshot = try element.snapshot()
        } catch {
            value = nil
            description = "no element (\(error.localizedDescription))"
            return
        }
        let text = snapshot.value as? String
        value = text
        let shown = text.map(quoted) ?? "no text (\(String(describing: snapshot.value)))"
        var parts = ["\(shown) of \(typeName(snapshot.elementType))"]
        if !snapshot.identifier.isEmpty { parts.append("identifier \(quoted(snapshot.identifier))") }
        if !snapshot.label.isEmpty { parts.append("label \(quoted(snapshot.label))") }
        if let placeholder = snapshot.placeholderValue, !placeholder.isEmpty {
            parts.append("placeholder \(quoted(placeholder))")
        }
        parts.append("frame \(snapshot.frame)")
        description = parts.joined(separator: ", ")
    }
}

/// `text` in quotes, with line breaks and other invisible characters spelled out.
private func quoted(_ text: String) -> String {
    text.debugDescription
}

/// The element types a value is waited for in, by name; others by number.
private func typeName(_ type: XCUIElement.ElementType) -> String {
    switch type {
    case .textField: "TextField"
    case .secureTextField: "SecureTextField"
    case .textView: "TextView"
    case .searchField: "SearchField"
    case .staticText: "StaticText"
    case .other: "Other"
    default: "element type \(type.rawValue)"
    }
}
