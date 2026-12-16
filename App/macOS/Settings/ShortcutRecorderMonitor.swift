#if os(macOS)
import AppKit
import OpenTodoFeatures
import SwiftUI

/// Sends the keys typed in one window to the shortcut recorder while it waits
/// (``QuickEntryShortcutSection``). A local key monitor sees the keys of every window of the
/// app, so this one takes only its own window's, and recording is cancelled, with the
/// previous shortcut registered again, as soon as that window stops being the key window.
@MainActor
final class ShortcutRecorderMonitor {
    /// Installs and removes the local key monitor (tests pass their own).
    struct KeyMonitor {
        var add: @MainActor (_ handler: @escaping (NSEvent) -> NSEvent?) -> Any? = {
            NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: $0)
        }
        var remove: @MainActor (Any) -> Void = { NSEvent.removeMonitor($0) }
    }

    private let notifications: NotificationCenter
    private let keyMonitor: KeyMonitor
    private var model: QuickEntryShortcutModel?
    private weak var window: NSWindow?
    private var monitor: Any?
    private var observers: [any NSObjectProtocol] = []

    init(notifications: NotificationCenter = .default, keyMonitor: KeyMonitor = KeyMonitor()) {
        self.notifications = notifications
        self.keyMonitor = keyMonitor
    }

    /// Starts recording into `model` with the keys of `window`. Without a window there is
    /// nowhere to take keys from, and nothing starts.
    func begin(_ model: QuickEntryShortcutModel, in window: NSWindow?) {
        stop()
        guard let window else { return }
        self.model = model
        self.window = window
        model.beginRecording()
        monitor = keyMonitor.add { [weak self] event in
            let action = ShortcutRecorderInput.action(for: event)
            let windowNumber = event.windowNumber
            // Key events arrive on the main thread.
            let isTaken = MainActor.assumeIsolated { self?.take(action, windowNumber: windowNumber) ?? false }
            return isTaken ? nil : event
        }
        // Without a queue the blocks run while AppKit changes the key window, so before the
        // next key arrives. AppKit posts both on the main thread.
        observers.append(
            notifications.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: nil) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.cancel() }
            })
        // The window may never have been key (the button pressed through accessibility).
        let ownWindow = ObjectIdentifier(window)
        observers.append(
            notifications.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: nil) {
                [weak self] notification in
                let isOwn = (notification.object as? NSWindow).map { ObjectIdentifier($0) == ownWindow } ?? false
                guard !isOwn else { return }
                MainActor.assumeIsolated { self?.cancel() }
            })
    }

    /// Stops recording and keeps the previous shortcut.
    func cancel() {
        let model = model
        stop()
        model?.cancelRecording()
    }

    /// Stops listening; the model is left as it is.
    func stop() {
        if let monitor { keyMonitor.remove(monitor) }
        monitor = nil
        for observer in observers { notifications.removeObserver(observer) }
        observers = []
        model = nil
        window = nil
    }

    /// Whether the recorder took the key, so it goes no further: every key typed in its own
    /// window while it waits, and no other.
    private func take(_ action: ShortcutRecorderInput.Action, windowNumber: Int) -> Bool {
        guard let model, model.isRecording, let window, windowNumber > 0, window.windowNumber == windowNumber
        else { return false }
        switch action {
        case .cancel: model.cancelRecording()
        case .clear: model.clear()
        case let .record(shortcut): model.record(shortcut)
        case .ignore: break
        }
        if !model.isRecording { stop() }
        return true
    }
}

/// Finds the window a SwiftUI view is in: ``HostWindowReader`` puts a view there, and
/// ``window`` is that view's window at the moment it is asked.
@MainActor
final class HostWindow {
    fileprivate weak var view: NSView?
    var window: NSWindow? { view?.window }
}

/// An empty view that tells `host` where it is. Used as a background.
struct HostWindowReader: NSViewRepresentable {
    let host: HostWindow

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        host.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        host.view = view
    }
}
#endif
