#if os(macOS)
import AppKit
import Carbon.HIToolbox
import OpenTodoFeatures

/// Registers Quick Entry's global shortcut with the system (issue #309): Carbon's
/// `RegisterEventHotKey`, the API macOS offers for a key that works while another app is in
/// front. It needs no Accessibility permission and no third-party package, and it works in
/// the App Sandbox. The system delivers the key to the app as a Carbon event, on the main
/// thread, and the key no longer reaches the app in front.
///
/// The shortcut is registered exclusively (`kEventHotKeyExclusive`): when another app has
/// registered the same one, the system refuses it, and Settings says so
/// (``GlobalShortcutProblem/inUse``). Shortcuts set in System Settings or in the Shortcuts
/// app are not visible this way; the rules (``GlobalShortcutRules``) refuse macOS's own.
@MainActor
final class CarbonShortcutRegistrar: GlobalShortcutRegistrar {
    /// "DLQE": Dayline Quick Entry, the signature of its one hot key.
    nonisolated static let signature: OSType = 0x444C_5145
    /// `kEventHotKeyExclusive` (CarbonEvents.h): refused while another app has the key.
    private static let exclusive = OptionBits(1 << 0)

    /// Called when the key is pressed, in any app.
    var onPress: (@MainActor () -> Void)?

    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?

    func register(_ shortcut: GlobalShortcut) -> Bool {
        unregister()
        installHandler()
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(shortcut.keyCode), Self.carbonModifiers(shortcut.modifiers),
            EventHotKeyID(signature: Self.signature, id: 1), GetApplicationEventTarget(), Self.exclusive,
            &reference)
        guard status == noErr, let reference else { return false }
        hotKey = reference
        return true
    }

    func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
    }

    /// The key was pressed.
    fileprivate func pressed() {
        onPress?()
    }

    /// Carbon's modifier masks (`Events.h`).
    static func carbonModifiers(_ modifiers: GlobalShortcut.Modifiers) -> UInt32 {
        var mask: UInt32 = 0
        if modifiers.contains(.control) { mask |= UInt32(controlKey) }
        if modifiers.contains(.option) { mask |= UInt32(optionKey) }
        if modifiers.contains(.shift) { mask |= UInt32(shiftKey) }
        if modifiers.contains(.command) { mask |= UInt32(cmdKey) }
        return mask
    }

    /// Once: the handler for hot key events on the application's event target.
    private func installHandler() {
        guard handler == nil else { return }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        // The registrar lives as long as the app (QuickEntryController.shared).
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), carbonHotKeyHandler, 1, &type, context, &handler)
    }
}

/// The Carbon event handler: a C function, so it captures nothing and finds the registrar
/// through `userData`. Hot key events arrive on the main thread.
private func carbonHotKeyHandler(
    _ call: EventHandlerCallRef?, _ event: EventRef?, _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userData else { return OSStatus(eventNotHandledErr) }
    var identifier = EventHotKeyID()
    let status = GetEventParameter(
        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
        MemoryLayout<EventHotKeyID>.size, nil, &identifier)
    guard status == noErr, identifier.signature == CarbonShortcutRegistrar.signature else {
        return OSStatus(eventNotHandledErr)
    }
    let registrar = Unmanaged<CarbonShortcutRegistrar>.fromOpaque(userData).takeUnretainedValue()
    MainActor.assumeIsolated { registrar.pressed() }
    return noErr
}

/// What a key press means while the recorder in Settings waits (issue #309): the
/// translation from an `NSEvent` into a ``GlobalShortcut``, kept apart so the recorder only
/// forwards events.
enum ShortcutRecorderInput {
    /// What the recorder does with a key.
    enum Action: Equatable, Sendable {
        case cancel
        case clear
        case record(GlobalShortcut)
        /// A key without a name (a dead key, a modifier alone): keep waiting.
        case ignore
    }

    static func action(for event: NSEvent) -> Action {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var modifiers: GlobalShortcut.Modifiers = []
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.command) { modifiers.insert(.command) }
        if modifiers.isEmpty, event.keyCode == UInt16(kVK_Escape) { return .cancel }
        if modifiers.isEmpty, event.keyCode == UInt16(kVK_Delete) || event.keyCode == UInt16(kVK_ForwardDelete) {
            return .clear
        }
        // The key's own character, without ⇧ or ⌥ (⇧⌘3 names "3", not "#").
        let characters = event.characters(byApplyingModifiers: [])
        guard let key = GlobalShortcut.keyName(keyCode: event.keyCode, characters: characters) else { return .ignore }
        return .record(GlobalShortcut(keyCode: event.keyCode, modifiers: modifiers, key: key))
    }
}
#endif
