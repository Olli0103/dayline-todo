import Foundation
import Observation
import Synchronization

/// A global keyboard shortcut on the Mac (issue #309): a key with its modifiers, pressed in
/// any app. The app registers it with the system (Carbon's `RegisterEventHotKey`, which
/// needs no Accessibility permission); this type, its rules and its storage are plain Swift.
///
/// The key is kept twice: its virtual key code (`kVK_…`, the physical key, which is what the
/// system registers) and its name as the keyboard layout produced it when it was recorded
/// (``key``: "N", "3", "Space"), which is what the shortcut shows and what the rules compare,
/// because menu shortcuts name characters, not physical keys.
public struct GlobalShortcut: Hashable, Sendable, Codable {
    /// The modifier keys, in the order the Mac names them: ⌃ ⌥ ⇧ ⌘.
    public struct Modifiers: OptionSet, Hashable, Sendable, Codable {
        public let rawValue: Int

        public init(rawValue: Int) {
            self.rawValue = rawValue
        }

        public static let control = Modifiers(rawValue: 1 << 0)
        public static let option = Modifiers(rawValue: 1 << 1)
        public static let shift = Modifiers(rawValue: 1 << 2)
        public static let command = Modifiers(rawValue: 1 << 3)

        /// "⌃⌥⇧⌘", only the ones that are set.
        public var symbols: String {
            var text = ""
            if contains(.control) { text += "⌃" }
            if contains(.option) { text += "⌥" }
            if contains(.shift) { text += "⇧" }
            if contains(.command) { text += "⌘" }
            return text
        }

        /// How many of ⌃, ⌥ and ⌘ are set (⇧ doesn't count: it only changes a character).
        public var commandModifierCount: Int {
            [Modifiers.control, .option, .command].filter(contains).count
        }
    }

    /// The virtual key code (`kVK_ANSI_N` is 45, `kVK_Space` 49).
    public var keyCode: UInt16
    public var modifiers: Modifiers
    /// The key's name: an upper-case character ("N", "3", "ß"), or the name of a key without
    /// one ("Space", "F5", "→"). See ``keyName(keyCode:characters:)``.
    public var key: String

    public init(keyCode: UInt16, modifiers: Modifiers, key: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.key = key
    }

    /// As the Mac shows a shortcut: "⌃⌥⌘Space".
    public var displayString: String { modifiers.symbols + key }

    /// The name of a key: the special keys by their code (Space, Return, Tab, Delete, Esc,
    /// the arrows, F1 to F20, …), every other key by the character the layout gives it without
    /// modifiers, in upper case. `nil` for a key that has neither.
    public static func keyName(keyCode: UInt16, characters: String?) -> String? {
        if let name = specialKeyNames[keyCode] { return name }
        guard let characters = characters?.trimmingCharacters(in: .whitespacesAndNewlines),
            characters.count == 1, let scalar = characters.unicodeScalars.first,
            !CharacterSet.controlCharacters.contains(scalar)
        else { return nil }
        return characters.uppercased()
    }

    /// Virtual key codes of keys that have no character of their own (Carbon's
    /// `Events.h`, `kVK_…`).
    public static let specialKeyNames: [UInt16: String] = [
        36: "Return", 48: "Tab", 49: "Space", 51: "Delete", 53: "Esc", 76: "Enter", 117: "⌦",
        115: "Home", 119: "End", 116: "Page Up", 121: "Page Down",
        123: "←", 124: "→", 125: "↓", 126: "↑",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9",
        109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17",
        79: "F18", 80: "F19", 90: "F20",
    ]
}

/// Why a shortcut can't open Quick Entry.
public enum GlobalShortcutProblem: Hashable, Sendable {
    /// Fewer than two of ⌃, ⌥ and ⌘: with ⌘ alone it is an app's menu command, with ⌥ alone
    /// it types a character, with ⌃ alone it moves the insertion point in text.
    case needsTwoModifiers
    /// macOS uses it.
    case usedBySystem(SystemShortcut)
    /// One of Dayline's own menu commands uses it.
    case usedByDayline
    /// The system refused it: another app has registered it already.
    case inUse
}

extension GlobalShortcutProblem {
    /// What Settings says, a key in the `Settings` String Catalog (the app shows it with a
    /// literal of the same text, App/macOS/Settings/QuickEntryShortcutSection.swift).
    public var messageKey: String {
        switch self {
        case .needsTwoModifiers:
            "Use at least two of ⌃, ⌥ and ⌘, so the shortcut doesn't type a character or start a menu command."
        case .usedByDayline: "A Dayline menu command uses this shortcut."
        case .inUse: "Another app already uses this shortcut. Choose another one."
        case let .usedBySystem(use):
            switch use {
            case .finderSearch: "macOS uses this shortcut to open a Finder search window."
            case .inputSources: "macOS uses this shortcut to switch input sources."
            case .emojiAndSymbols: "macOS uses this shortcut for Emoji & Symbols."
            case .lockScreen: "macOS uses this shortcut to lock the screen."
            case .forceQuit: "macOS uses this shortcut to force quit apps."
            case .dock: "macOS uses this shortcut to show and hide the Dock."
            case .fullScreen: "Apps use this shortcut for full screen."
            case .hideOthers: "Apps use this shortcut to hide other apps."
            case .screenshots: "macOS uses this shortcut for screenshots."
            case .accessibility: "macOS uses this shortcut for an accessibility feature."
            }
        }
    }

    /// Every problem, for the String Catalog test.
    public static var all: [GlobalShortcutProblem] {
        [.needsTwoModifiers, .usedByDayline, .inUse] + SystemShortcut.allCases.map { .usedBySystem($0) }
    }
}

/// What macOS uses a shortcut for (``GlobalShortcutRules/system``).
public enum SystemShortcut: String, Hashable, Sendable, CaseIterable {
    case finderSearch
    case inputSources
    case emojiAndSymbols
    case lockScreen
    case forceQuit
    case dock
    case fullScreen
    case hideOthers
    case screenshots
    case accessibility
}

/// The rules a recorded shortcut has to pass (issue #309).
public enum GlobalShortcutRules {
    /// One shortcut in the lists below.
    public struct Entry: Hashable, Sendable {
        public var modifiers: GlobalShortcut.Modifiers
        public var key: String

        public init(_ modifiers: GlobalShortcut.Modifiers, _ key: String) {
            self.modifiers = modifiers
            self.key = key
        }
    }

    /// The problem with `shortcut`, or `nil` when it can be used.
    public static func problem(with shortcut: GlobalShortcut) -> GlobalShortcutProblem? {
        if shortcut.modifiers.commandModifierCount < 2 { return .needsTwoModifiers }
        let entry = Entry(shortcut.modifiers, shortcut.key)
        if let use = system.first(where: { $0.shortcut == entry }) { return .usedBySystem(use.use) }
        if dayline.contains(entry) { return .usedByDayline }
        return nil
    }

    /// macOS's own shortcuts with two or more of ⌃, ⌥ and ⌘ (System Settings › Keyboard ›
    /// Keyboard Shortcuts, and the standard menus of every app); the ones with fewer are
    /// already refused by ``GlobalShortcutProblem/needsTwoModifiers``.
    public static let system: [(shortcut: Entry, use: SystemShortcut)] = [
        (Entry([.option, .command], "Space"), .finderSearch),
        (Entry([.control, .option], "Space"), .inputSources),
        (Entry([.control, .command], "Space"), .emojiAndSymbols),
        (Entry([.control, .command], "Q"), .lockScreen),
        (Entry([.option, .command], "Esc"), .forceQuit),
        (Entry([.option, .command], "D"), .dock),
        (Entry([.control, .command], "F"), .fullScreen),
        (Entry([.option, .command], "H"), .hideOthers),
        (Entry([.control, .shift, .command], "3"), .screenshots),
        (Entry([.control, .shift, .command], "4"), .screenshots),
        (Entry([.option, .command], "F5"), .accessibility),
        (Entry([.option, .command], "8"), .accessibility),
        (Entry([.option, .command], "="), .accessibility),
        (Entry([.option, .command], "-"), .accessibility),
        (Entry([.control, .option, .command], "8"), .accessibility),
        (Entry([.control, .option, .command], ","), .accessibility),
        (Entry([.control, .option, .command], "."), .accessibility),
    ]

    /// Dayline's menu commands with two or more of ⌃, ⌥ and ⌘ (App/macOS/MacCommands.swift
    /// and the standard menus it keeps): a global shortcut would take them away while
    /// Dayline is in front.
    public static let dayline: Set<Entry> = [
        Entry([.option, .command], "N"),  // File › New Task with Ramble…
        Entry([.option, .command], "I"),  // View › Show Inspector
        Entry([.option, .command], "1"),  // Priority 1
        Entry([.option, .command], "2"),  // Priority 2
        Entry([.option, .command], "3"),  // Priority 3
        Entry([.option, .command], "4"),  // No Priority
        Entry([.option, .command], "↑"),  // Task › Move Up
        Entry([.option, .command], "↓"),  // Task › Move Down
        Entry([.control, .command], "S"),  // View › Show Sidebar
        Entry([.option, .command], "T"),  // View › Show Toolbar
        Entry([.option, .command], "M"),  // Window › Minimize All
        Entry([.option, .command], "W"),  // Window › Close All
        Entry([.option, .shift, .command], "V"),  // Edit › Paste and Match Style
    ]
}

/// What is stored for Quick Entry's shortcut: the default, none, or the user's own.
public enum QuickEntryShortcutSetting: Hashable, Sendable, Codable {
    /// Nothing chosen: ``QuickEntryShortcutModel/defaultShortcut``.
    case standard
    /// Cleared: no global shortcut.
    case off
    case custom(GlobalShortcut)
}

/// Where the setting is kept.
public protocol QuickEntryShortcutStore: Sendable {
    func load() -> QuickEntryShortcutSetting
    func save(_ setting: QuickEntryShortcutSetting)
}

/// Keeps the setting in `UserDefaults` (per Mac, not synced).
public struct UserDefaultsQuickEntryShortcutStore: QuickEntryShortcutStore, @unchecked Sendable {
    // UserDefaults is thread-safe; it is not marked Sendable on every platform.
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "OpenTodoQuickEntryShortcut") {
        self.defaults = defaults
        self.key = key
    }

    public func load() -> QuickEntryShortcutSetting {
        guard let data = defaults.data(forKey: key),
            let setting = try? JSONDecoder().decode(QuickEntryShortcutSetting.self, from: data)
        else { return .standard }
        return setting
    }

    public func save(_ setting: QuickEntryShortcutSetting) {
        guard let data = try? JSONEncoder().encode(setting) else { return }
        defaults.set(data, forKey: key)
    }
}

/// The setting in memory (tests, previews).
public final class InMemoryQuickEntryShortcutStore: QuickEntryShortcutStore {
    private let stored: Mutex<QuickEntryShortcutSetting>

    public init(_ setting: QuickEntryShortcutSetting = .standard) {
        stored = Mutex(setting)
    }

    public func load() -> QuickEntryShortcutSetting { stored.withLock { $0 } }
    public func save(_ setting: QuickEntryShortcutSetting) { stored.withLock { $0 = setting } }
}

/// Registers the one global shortcut with the system (Carbon on the Mac; a fake in tests).
@MainActor
public protocol GlobalShortcutRegistrar: AnyObject {
    /// Registers `shortcut` in place of the previous one; `false` when the system refused
    /// it (another app has it).
    func register(_ shortcut: GlobalShortcut) -> Bool
    /// Removes the registered shortcut, if any.
    func unregister()
}

/// Quick Entry's global shortcut in Mac Settings (issue #309): record, clear, restore the
/// default. One for the app's lifetime; ``start()`` registers the stored one at launch.
///
/// While recording, the current shortcut is not registered, so pressing it again records it
/// instead of opening Quick Entry. A refused shortcut keeps the recorder open with the reason
/// (``problem``); Esc (``cancelRecording()``) brings the previous one back.
@Observable
@MainActor
public final class QuickEntryShortcutModel {
    /// The shortcut a Mac starts with (owner decision 2026-12-10): ⌃⌥⌘Space. It passes
    /// ``GlobalShortcutRules`` (⌃⌥Space switches input sources, ⌥⌘Space opens a Finder search,
    /// ⌃⌘Space Emoji & Symbols; the three modifiers together are none of them). A Mac that never
    /// chose a shortcut (``QuickEntryShortcutSetting/standard``) gets it; one the user cleared
    /// (``QuickEntryShortcutSetting/off``) stays without, until Restore Default.
    public nonisolated static let defaultShortcut: GlobalShortcut? = GlobalShortcut(
        keyCode: 49, modifiers: [.control, .option, .command], key: "Space")

    public private(set) var setting: QuickEntryShortcutSetting
    /// Why the last shortcut could not be used, or why the stored one is not working.
    public private(set) var problem: GlobalShortcutProblem?
    public private(set) var isRecording = false

    @ObservationIgnored private let store: any QuickEntryShortcutStore
    @ObservationIgnored private let registrar: any GlobalShortcutRegistrar
    @ObservationIgnored private let defaultShortcut: GlobalShortcut?

    public init(
        store: any QuickEntryShortcutStore, registrar: any GlobalShortcutRegistrar,
        defaultShortcut: GlobalShortcut? = QuickEntryShortcutModel.defaultShortcut
    ) {
        self.store = store
        self.registrar = registrar
        self.defaultShortcut = defaultShortcut
        setting = store.load()
    }

    /// The shortcut that opens Quick Entry, or `nil` for none.
    public var shortcut: GlobalShortcut? {
        switch setting {
        case .standard: defaultShortcut
        case .off: nil
        case let .custom(shortcut): shortcut
        }
    }

    /// Whether Restore Default would change anything.
    public var canRestoreDefault: Bool {
        defaultShortcut != nil && setting != .standard
    }

    /// Registers the stored shortcut (at launch).
    public func start() {
        registerCurrent()
    }

    /// Waits for the next key; the current shortcut is off meanwhile.
    public func beginRecording() {
        registrar.unregister()
        problem = nil
        isRecording = true
    }

    /// Stops waiting; the previous shortcut is registered again.
    public func cancelRecording() {
        guard isRecording else { return }
        isRecording = false
        registerCurrent()
    }

    /// Takes a recorded shortcut when the rules and the system allow it.
    /// - Returns: whether it is now Quick Entry's shortcut. Otherwise ``problem`` says why
    ///   and the recorder keeps waiting.
    @discardableResult
    public func record(_ candidate: GlobalShortcut) -> Bool {
        if let refusal = GlobalShortcutRules.problem(with: candidate) {
            problem = refusal
            return false
        }
        guard registrar.register(candidate) else {
            problem = .inUse
            return false
        }
        problem = nil
        isRecording = false
        save(.custom(candidate))
        return true
    }

    /// No global shortcut.
    public func clear() {
        isRecording = false
        problem = nil
        registrar.unregister()
        save(.off)
    }

    /// Back to ``defaultShortcut``.
    public func restoreDefault() {
        isRecording = false
        save(.standard)
        registerCurrent()
    }

    private func registerCurrent() {
        registrar.unregister()
        guard let shortcut else {
            problem = nil
            return
        }
        problem = registrar.register(shortcut) ? nil : .inUse
    }

    private func save(_ next: QuickEntryShortcutSetting) {
        setting = next
        store.save(next)
    }
}
