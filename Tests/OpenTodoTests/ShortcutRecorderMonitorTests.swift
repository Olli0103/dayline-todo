#if os(macOS)
import AppKit
import OpenTodoFeatures
import Testing
@testable import OpenTodo

/// The shortcut recorder in Settings takes the keys of its own window only, and stops when
/// that window is no longer the key window. Key events and key window changes are sent by
/// the tests, so nothing depends on which window the Mac really has in front.
@MainActor
@Suite("Shortcut recorder")
struct ShortcutRecorderMonitorTests {
    private static let stored = GlobalShortcut(keyCode: 40, modifiers: [.control, .option], key: "K")
    private nonisolated static let escape: UInt16 = 53
    private nonisolated static let delete: UInt16 = 51

    private let registrar = FakeRegistrar()
    private let store = InMemoryQuickEntryShortcutStore(.custom(stored))
    private let keys = FakeKeyMonitor()
    private let notifications = NotificationCenter()
    private let settings = makeWindow()
    private let tasks = makeWindow()
    private let model: QuickEntryShortcutModel
    private let recorder: ShortcutRecorderMonitor

    init() {
        model = QuickEntryShortcutModel(store: store, registrar: registrar)
        model.start()
        let keys = keys
        recorder = ShortcutRecorderMonitor(
            notifications: notifications,
            keyMonitor: .init(
                add: {
                    keys.handler = $0
                    return "monitor"
                },
                remove: { _ in keys.handler = nil }))
        recorder.begin(model, in: settings)
    }

    @Test("Another window's Delete and Escape reach it and change nothing", arguments: [Self.delete, Self.escape])
    func otherWindowKeepsItsKeys(keyCode: UInt16) throws {
        #expect(model.isRecording)
        #expect(try !isTaken(keyCode, in: tasks))
        #expect(model.isRecording)
        #expect(model.shortcut == Self.stored)
    }

    @Test("Leaving the Settings window cancels and registers the shortcut again")
    func resigningKeyCancels() throws {
        #expect(registrar.registered == nil)
        notifications.post(name: NSWindow.didResignKeyNotification, object: settings)
        expectCancelled()
        #expect(try !isTaken(Self.delete, in: settings))
        #expect(try !isTaken(Self.delete, in: tasks))
        #expect(store.load() == .custom(Self.stored))
    }

    @Test("Another window becoming key cancels, also when Settings never was key")
    func otherWindowBecomingKeyCancels() {
        notifications.post(name: NSWindow.didBecomeKeyNotification, object: settings)
        notifications.post(name: NSWindow.didResignKeyNotification, object: tasks)
        #expect(model.isRecording)
        notifications.post(name: NSWindow.didBecomeKeyNotification, object: tasks)
        expectCancelled()
    }

    @Test("Escape in the recorder keeps the shortcut")
    func escapeCancels() throws {
        #expect(try isTaken(Self.escape, in: settings))
        expectCancelled()
    }

    @Test("Delete in the recorder clears the shortcut")
    func deleteClears() throws {
        #expect(try isTaken(Self.delete, in: settings))
        #expect(!model.isRecording)
        #expect(keys.handler == nil)
        #expect(model.shortcut == nil)
        #expect(registrar.registered == nil)
        #expect(store.load() == .off)
    }

    @Test("Without a window nothing is recorded and the shortcut keeps working")
    func noWindow() {
        recorder.cancel()
        recorder.begin(model, in: nil)
        expectCancelled()
    }

    /// Not recording, no key monitor left, and the stored shortcut works again.
    private func expectCancelled(sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(!model.isRecording, sourceLocation: sourceLocation)
        #expect(keys.handler == nil, "The key monitor is removed", sourceLocation: sourceLocation)
        #expect(model.shortcut == Self.stored, sourceLocation: sourceLocation)
        #expect(registrar.registered == Self.stored, sourceLocation: sourceLocation)
    }

    /// Whether the recorder keeps the key from `window`.
    private func isTaken(_ keyCode: UInt16, in window: NSWindow) throws -> Bool {
        let characters = keyCode == Self.delete ? "\u{7F}" : "\u{1B}"
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
                keyCode: keyCode))
        guard let handler = keys.handler else { return false }
        return handler(event) == nil
    }

    private static func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        return window
    }
}

@MainActor
private final class FakeKeyMonitor {
    var handler: ((NSEvent) -> NSEvent?)?
}

@MainActor
private final class FakeRegistrar: GlobalShortcutRegistrar {
    private(set) var registered: GlobalShortcut?

    func register(_ shortcut: GlobalShortcut) -> Bool {
        registered = shortcut
        return true
    }

    func unregister() {
        registered = nil
    }
}
#endif
