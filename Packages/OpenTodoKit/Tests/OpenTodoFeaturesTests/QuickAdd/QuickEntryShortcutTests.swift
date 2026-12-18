import Foundation
import Testing
@testable import OpenTodoFeatures

/// Quick Entry's global shortcut (issue #309): the rules, the stored setting and the model
/// that registers it.
@MainActor
@Suite("Quick Entry shortcut")
struct QuickEntryShortcutTests {
    private static let controlOptionCommandSpace = GlobalShortcut(
        keyCode: 49, modifiers: [.control, .option, .command], key: "Space")
    private static let controlOptionK = GlobalShortcut(keyCode: 40, modifiers: [.control, .option], key: "K")

    // MARK: - Names and rules

    @Test("Shown as the Mac shows shortcuts: ⌃⌥⇧⌘, then the key")
    func display() {
        #expect(Self.controlOptionCommandSpace.displayString == "⌃⌥⌘Space")
        let all = GlobalShortcut(keyCode: 45, modifiers: [.command, .shift, .option, .control], key: "N")
        #expect(all.displayString == "⌃⌥⇧⌘N")
    }

    @Test("Key names: special keys by their code, others by their character in upper case")
    func keyNames() {
        #expect(GlobalShortcut.keyName(keyCode: 49, characters: " ") == "Space")
        #expect(GlobalShortcut.keyName(keyCode: 96, characters: "\u{F708}") == "F5")
        #expect(GlobalShortcut.keyName(keyCode: 124, characters: "\u{F703}") == "→")
        #expect(GlobalShortcut.keyName(keyCode: 45, characters: "n") == "N")
        // A German keyboard: the key left of Return.
        #expect(GlobalShortcut.keyName(keyCode: 39, characters: "ä") == "Ä")
        #expect(GlobalShortcut.keyName(keyCode: 18, characters: "1") == "1")
        #expect(GlobalShortcut.keyName(keyCode: 200, characters: nil) == nil)
        #expect(GlobalShortcut.keyName(keyCode: 200, characters: "\u{1B}") == nil)
    }

    @Test("Two of ⌃, ⌥ and ⌘ are needed; ⇧ doesn't count")
    func twoModifiers() {
        let refused: [GlobalShortcut.Modifiers] = [[], [.shift], [.command], [.command, .shift], [.option], [.control]]
        for modifiers in refused {
            let shortcut = GlobalShortcut(keyCode: 40, modifiers: modifiers, key: "K")
            #expect(GlobalShortcutRules.problem(with: shortcut) == .needsTwoModifiers, "\(shortcut.displayString)")
        }
        #expect(GlobalShortcutRules.problem(with: Self.controlOptionK) == nil)
        #expect(GlobalShortcutRules.problem(with: Self.controlOptionCommandSpace) == nil)
    }

    @Test("macOS's own shortcuts are refused with what uses them")
    func system() {
        let finder = GlobalShortcut(keyCode: 49, modifiers: [.option, .command], key: "Space")
        #expect(GlobalShortcutRules.problem(with: finder) == .usedBySystem(.finderSearch))
        let input = GlobalShortcut(keyCode: 49, modifiers: [.control, .option], key: "Space")
        #expect(GlobalShortcutRules.problem(with: input) == .usedBySystem(.inputSources))
        let lock = GlobalShortcut(keyCode: 12, modifiers: [.control, .command], key: "Q")
        #expect(GlobalShortcutRules.problem(with: lock) == .usedBySystem(.lockScreen))
        let forceQuit = GlobalShortcut(keyCode: 53, modifiers: [.option, .command], key: "Esc")
        #expect(GlobalShortcutRules.problem(with: forceQuit) == .usedBySystem(.forceQuit))
        let screenshot = GlobalShortcut(keyCode: 21, modifiers: [.control, .shift, .command], key: "4")
        #expect(GlobalShortcutRules.problem(with: screenshot) == .usedBySystem(.screenshots))
        // Every kind of use is named by at least one shortcut.
        #expect(Set(GlobalShortcutRules.system.map(\.use)) == Set(SystemShortcut.allCases))
    }

    @Test("Dayline's own menu commands are refused, by the character the layout gives")
    func dayline() {
        let ramble = GlobalShortcut(keyCode: 45, modifiers: [.option, .command], key: "N")
        #expect(GlobalShortcutRules.problem(with: ramble) == .usedByDayline)
        let inspector = GlobalShortcut(keyCode: 34, modifiers: [.option, .command], key: "I")
        #expect(GlobalShortcutRules.problem(with: inspector) == .usedByDayline)
        let priority = GlobalShortcut(keyCode: 19, modifiers: [.option, .command], key: "2")
        #expect(GlobalShortcutRules.problem(with: priority) == .usedByDayline)
        let moveUp = GlobalShortcut(keyCode: 126, modifiers: [.option, .command], key: "↑")
        #expect(GlobalShortcutRules.problem(with: moveUp) == .usedByDayline)
        // Edit › Paste and Match Style, from the standard Edit menu (audit F-17).
        let pasteAndMatchStyle = GlobalShortcut(keyCode: 9, modifiers: [.option, .shift, .command], key: "V")
        #expect(GlobalShortcutRules.problem(with: pasteAndMatchStyle) == .usedByDayline)
        // With ⇧ it is another shortcut.
        let shifted = GlobalShortcut(keyCode: 45, modifiers: [.option, .shift, .command], key: "N")
        #expect(GlobalShortcutRules.problem(with: shifted) == nil)
        // Every listed shortcut passes the first rule, so the lists are reachable.
        for entry in GlobalShortcutRules.dayline {
            #expect(entry.modifiers.commandModifierCount >= 2)
        }
        for (entry, _) in GlobalShortcutRules.system {
            #expect(entry.modifiers.commandModifierCount >= 2)
        }
    }

    // MARK: - Storage

    @Test("Stored setting: the default when nothing is stored, then what was saved")
    func storage() throws {
        let defaults = try #require(UserDefaults(suiteName: "quick-entry-shortcut-\(UUID().uuidString)"))
        let store = UserDefaultsQuickEntryShortcutStore(defaults: defaults)
        #expect(store.load() == .standard)
        store.save(.custom(Self.controlOptionK))
        #expect(store.load() == .custom(Self.controlOptionK))
        store.save(.off)
        #expect(store.load() == .off)
    }

    // MARK: - The model

    private func make(
        _ setting: QuickEntryShortcutSetting = .standard, defaultShortcut: GlobalShortcut? = nil,
        taken: Set<GlobalShortcut> = []
    ) -> (QuickEntryShortcutModel, FakeShortcutRegistrar, InMemoryQuickEntryShortcutStore) {
        let registrar = FakeShortcutRegistrar(taken: taken)
        let store = InMemoryQuickEntryShortcutStore(setting)
        let model = QuickEntryShortcutModel(store: store, registrar: registrar, defaultShortcut: defaultShortcut)
        return (model, registrar, store)
    }

    @Test("The default is ⌃⌥⌘Space: a Mac that never chose one has it at launch")
    func defaultShortcut() {
        #expect(QuickEntryShortcutModel.defaultShortcut == Self.controlOptionCommandSpace)
        #expect(QuickEntryShortcutModel.defaultShortcut?.displayString == "⌃⌥⌘Space")
        #expect(GlobalShortcutRules.problem(with: Self.controlOptionCommandSpace) == nil)
        // The model's own default, not one a test passes in.
        let registrar = FakeShortcutRegistrar()
        let store = InMemoryQuickEntryShortcutStore()
        let model = QuickEntryShortcutModel(store: store, registrar: registrar)
        model.start()
        #expect(model.shortcut == Self.controlOptionCommandSpace)
        #expect(registrar.registered == Self.controlOptionCommandSpace)
        #expect(model.problem == nil)
        #expect(!model.canRestoreDefault, "Already the default")
        #expect(store.load() == .standard, "Nothing is written: a later default would apply")
    }

    @Test("A Mac whose user cleared the shortcut stays without one; Restore Default brings it")
    func clearedStaysCleared() {
        let registrar = FakeShortcutRegistrar()
        let store = InMemoryQuickEntryShortcutStore(.off)
        let model = QuickEntryShortcutModel(store: store, registrar: registrar)
        model.start()
        #expect(model.shortcut == nil)
        #expect(registrar.registered == nil)
        #expect(store.load() == .off)
        #expect(model.canRestoreDefault)
        model.restoreDefault()
        #expect(registrar.registered == Self.controlOptionCommandSpace)
        #expect(store.load() == .standard)
    }

    @Test("A shortcut the user recorded stays theirs")
    func customStays() {
        let registrar = FakeShortcutRegistrar()
        let model = QuickEntryShortcutModel(
            store: InMemoryQuickEntryShortcutStore(.custom(Self.controlOptionK)), registrar: registrar)
        model.start()
        #expect(registrar.registered == Self.controlOptionK)
        #expect(model.canRestoreDefault)
    }

    @Test("When another app has the default, Settings says so at launch")
    func defaultTaken() {
        let registrar = FakeShortcutRegistrar(taken: [Self.controlOptionCommandSpace])
        let model = QuickEntryShortcutModel(store: InMemoryQuickEntryShortcutStore(), registrar: registrar)
        model.start()
        #expect(model.problem == .inUse)
        #expect(model.shortcut == Self.controlOptionCommandSpace)
    }

    @Test("Recording registers the new shortcut and stores it")
    func record() {
        let (model, registrar, store) = make()
        model.start()
        model.beginRecording()
        #expect(model.isRecording)
        #expect(model.record(Self.controlOptionK))
        #expect(!model.isRecording)
        #expect(model.shortcut == Self.controlOptionK)
        #expect(registrar.registered == Self.controlOptionK)
        #expect(store.load() == .custom(Self.controlOptionK))
    }

    @Test("While recording the current shortcut is off; cancelling brings it back")
    func recordingPausesTheShortcut() {
        let (model, registrar, _) = make(.custom(Self.controlOptionK))
        model.start()
        #expect(registrar.registered == Self.controlOptionK)
        model.beginRecording()
        #expect(registrar.registered == nil)
        model.cancelRecording()
        #expect(registrar.registered == Self.controlOptionK)
        #expect(!model.isRecording)
    }

    @Test("A refused shortcut keeps the recorder open with the reason")
    func refused() {
        let (model, registrar, store) = make(.custom(Self.controlOptionK))
        model.start()
        model.beginRecording()
        let commandK = GlobalShortcut(keyCode: 40, modifiers: [.command], key: "K")
        #expect(!model.record(commandK))
        #expect(model.problem == .needsTwoModifiers)
        #expect(model.isRecording)
        #expect(store.load() == .custom(Self.controlOptionK))

        // Another app has it: the system refuses to register it.
        let (other, _, _) = make(taken: [Self.controlOptionCommandSpace])
        other.beginRecording()
        #expect(!other.record(Self.controlOptionCommandSpace))
        #expect(other.problem == .inUse)
        #expect(other.isRecording)

        // A good one clears the reason.
        #expect(model.record(Self.controlOptionCommandSpace))
        #expect(model.problem == nil)
        #expect(registrar.registered == Self.controlOptionCommandSpace)
    }

    @Test("A stored shortcut another app took since says so at launch")
    func takenAtLaunch() {
        let (model, _, _) = make(.custom(Self.controlOptionK), taken: [Self.controlOptionK])
        model.start()
        #expect(model.problem == .inUse)
        #expect(model.shortcut == Self.controlOptionK)
    }

    @Test("Clear removes the shortcut; Restore Default brings the default back")
    func clearAndRestore() {
        let (model, registrar, store) = make(defaultShortcut: Self.controlOptionCommandSpace)
        model.start()
        #expect(registrar.registered == Self.controlOptionCommandSpace)
        #expect(!model.canRestoreDefault)

        model.clear()
        #expect(model.shortcut == nil)
        #expect(registrar.registered == nil)
        #expect(store.load() == .off)
        #expect(model.canRestoreDefault)

        model.restoreDefault()
        #expect(model.shortcut == Self.controlOptionCommandSpace)
        #expect(registrar.registered == Self.controlOptionCommandSpace)
        #expect(store.load() == .standard)
    }
}

/// The system's hot key registration, in memory.
@MainActor
final class FakeShortcutRegistrar: GlobalShortcutRegistrar {
    private(set) var registered: GlobalShortcut?
    /// Shortcuts another app has.
    let taken: Set<GlobalShortcut>

    init(taken: Set<GlobalShortcut> = []) {
        self.taken = taken
    }

    func register(_ shortcut: GlobalShortcut) -> Bool {
        registered = nil
        guard !taken.contains(shortcut) else { return false }
        registered = shortcut
        return true
    }

    func unregister() {
        registered = nil
    }
}
