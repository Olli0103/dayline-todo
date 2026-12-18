#if os(macOS)
import AppKit
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import Testing
@testable import OpenTodo

/// File › Print and the Services menu on the Mac (audit F-20). Invented data only.
@Suite("Mac printing and Services")
@MainActor
struct MacPrintAndServicesTests {
    private static func commands() -> MacWindowCommands {
        MacWindowCommands(undo: MacUndoMenu(firstResponder: { nil }, send: { _ in }))
    }

    private static let shell = MacWindowMenu(
        offersNewTask: true, isInspectorShown: true, offersInspector: true, canPrint: true, canRetrySync: false)

    // MARK: - Print

    @Test("Print… runs for a list with tasks, and is dimmed under a sheet and where nothing prints")
    func printCommand() {
        let commands = Self.commands()
        var ran: [MacWindowCommand] = []
        commands.update(Self.shell) { ran.append($0) }
        #expect(commands.menu.allows(.print))
        commands.run(.print)
        #expect(ran == [.print])

        var covered = Self.shell
        covered.isCovered = true
        commands.update(covered) { ran.append($0) }
        #expect(!commands.menu.allows(.print))

        var trash = Self.shell
        trash.canPrint = false
        commands.update(trash) { ran.append($0) }
        commands.run(.print)
        #expect(ran == [.print])
    }

    @Test(
        "Lists with tasks print; Reporting, the project overview and the Trash don't",
        arguments: [
            (SidebarItem?.some(.inbox), true), (.today, true), (.upcoming, true), (.assigned, true),
            (.filters, true), (.completed, true), (.project(ProjectID("p")), true), (.reporting, false),
            (.projects, false), (.trash, false), (nil, false),
        ])
    func printable(item: SidebarItem?, isPrintable: Bool) {
        #expect(MacListPrintout.isPrintable(item, isSearching: false) == isPrintable)
        // Search results always print, over any list.
        #expect(MacListPrintout.isPrintable(item, isSearching: true))
    }

    @Test("The page has the title, the headings and a line per task, subtasks indented")
    func pageText() throws {
        let printout = TaskPrintout(
            title: "Today", subtitle: "Wednesday, 11 March 2026",
            sections: [
                .init(
                    heading: "Overdue",
                    rows: [.init(title: "Pay rent", details: ["Overdue since yesterday", "Home"], depth: 0)]),
                .init(
                    heading: "Today",
                    rows: [
                        .init(title: "Plan trip", details: [], depth: 0),
                        .init(title: "Book train", details: [], depth: 1),
                        .init(title: "Call Anna", details: [], depth: 0, isCompleted: true),
                    ]),
            ])
        let text = MacListPrinter.text(for: printout)
        #expect(
            text.string
                == """
                Today
                Wednesday, 11 March 2026
                Overdue
                ☐\tPay rent   Overdue since yesterday · Home
                Today
                ☐\tPlan trip
                ☐\tBook train
                ☑\tCall Anna

                """)
        let parent = try #require(paragraphStyle(of: "Plan trip", in: text))
        let subtask = try #require(paragraphStyle(of: "Book train", in: text))
        #expect(subtask.firstLineHeadIndent > parent.firstLineHeadIndent)
        // A wrapped title lines up with the title, not with the box.
        #expect(subtask.headIndent > subtask.firstLineHeadIndent)
    }

    @Test("A list without tasks says so on the page")
    func emptyPage() {
        let text = MacListPrinter.text(for: TaskPrintout(title: "Inbox", subtitle: nil, sections: []))
        #expect(text.string == "Inbox\nNo tasks\n")
    }

    private func paragraphStyle(of title: String, in text: NSAttributedString) -> NSParagraphStyle? {
        let range = (text.string as NSString).range(of: title)
        guard range.location != NSNotFound else { return nil }
        return text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
    }

    // MARK: - Services

    @Test("Services sends the active window's selection, worked out when it is asked for")
    func servicesSendSelection() throws {
        let services = MacServices()
        let first = Self.commands()
        let second = Self.commands()
        let selection = ServicesSelection("Buy milk")
        first.provideServicesText { selection.text }
        second.provideServicesText { "Other window" }

        // No active window: nothing to send, so the text services are dimmed.
        #expect(services.requestor(sendType: .string, returnType: nil) == nil)

        services.window(first, appearsActive: true)
        #expect(services.requestor(sendType: .string, returnType: nil) as? MacServices === services)
        // Text only, and nothing comes back into the list.
        #expect(services.requestor(sendType: .fileURL, returnType: nil) == nil)
        #expect(services.requestor(sendType: .string, returnType: .string) == nil)

        selection.text = "Buy milk\n  2 litres"
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        #expect(services.writeSelection(to: pasteboard, types: [.string]))
        #expect(pasteboard.string(forType: .string) == "Buy milk\n  2 litres")

        // Another window became active; the first one going inactive afterwards changes nothing.
        services.window(second, appearsActive: true)
        services.window(first, appearsActive: false)
        #expect(services.writeSelection(to: pasteboard, types: [.string]))
        #expect(pasteboard.string(forType: .string) == "Other window")

        // Without a selection there is nothing to send.
        selection.text = nil
        services.window(first, appearsActive: true)
        #expect(services.requestor(sendType: .string, returnType: nil) == nil)
        #expect(!services.writeSelection(to: pasteboard, types: [.string]))
    }

    @Test("A closed window offers nothing to Services")
    func closedWindow() {
        let services = MacServices()
        let commands = Self.commands()
        commands.provideServicesText { "Buy milk" }
        services.window(commands, appearsActive: true)
        commands.detach()
        #expect(commands.servicesText() == nil)
        #expect(services.requestor(sendType: .string, returnType: nil) == nil)
    }

    // MARK: - New Task in Dayline

    @Test(
        "Text from Services becomes Quick Entry's title, after what was already typed",
        arguments: [
            ("", "Call Anna", "Call Anna"),
            ("   ", "Call Anna", "Call Anna"),
            ("Buy", "oat milk", "Buy oat milk"),
            ("Buy ", "oat milk", "Buy oat milk"),
        ])
    func quickEntryTitle(typed: String, sent: String, title: String) {
        #expect(QuickEntryController.title(typed, adding: sent) == title)
    }

    @Test("New Task in Dayline opens Quick Entry with the first line as the title, the rest as notes")
    func newTaskFromText() {
        let opened = OpenedQuickEntries()
        let provider = MacServiceProvider(openQuickEntry: opened.open)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("  Call Anna\r\nabout the offer\r\n\r\n- price\n", forType: .string)
        var message: NSString = ""

        provider.newTask(pasteboard, userData: nil, error: &message)
        #expect(message == "")
        #expect(opened.titles == ["Call Anna"])
        #expect(opened.notes == [QuickAddNotes("about the offer\n\n- price")])
    }

    @Test("One line is the title only: Quick Entry opens without notes")
    func newTaskFromOneLine() {
        let opened = OpenedQuickEntries()
        let provider = MacServiceProvider(openQuickEntry: opened.open)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString(" Call Anna about the offer \r\n", forType: .string)
        var message: NSString = ""

        provider.newTask(pasteboard, userData: nil, error: &message)
        #expect(message == "")
        #expect(opened.titles == ["Call Anna about the offer"])
        #expect(opened.notes == [nil])
    }

    @Test("Text longer than a note can be opens Quick Entry with the notes cut, marked as cut")
    func newTaskFromLongText() throws {
        let opened = OpenedQuickEntries()
        let provider = MacServiceProvider(openQuickEntry: opened.open)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("Read the report\n" + String(repeating: "a", count: 70_000), forType: .string)
        var message: NSString = ""

        provider.newTask(pasteboard, userData: nil, error: &message)
        let notes = try #require(opened.notes.first ?? nil)
        #expect(notes.wasShortened)
        #expect(notes.text.hasPrefix("aaa"))
        #expect(opened.titles == ["Read the report"])
    }

    @Test("Blank text, or none, opens nothing and says why", arguments: [String?.none, "", "  \r\n\t "])
    func newTaskFromBlankText(text: String?) {
        let opened = OpenedQuickEntries()
        let provider = MacServiceProvider(openQuickEntry: opened.open)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        if let text { pasteboard.setString(text, forType: .string) }
        var message: NSString = ""

        provider.newTask(pasteboard, userData: nil, error: &message)
        #expect(message.length > 0)
        #expect(opened.titles.isEmpty)
    }
}

/// The first window's selected tasks as text, changed while the test runs.
@MainActor
private final class ServicesSelection {
    var text: String?

    init(_ text: String?) { self.text = text }
}

/// What ``MacServiceProvider`` asked Quick Entry to open.
@MainActor
private final class OpenedQuickEntries {
    private(set) var titles: [String] = []
    private(set) var notes: [QuickAddNotes?] = []

    func open(title: String, notes: QuickAddNotes?) {
        titles.append(title)
        self.notes.append(notes)
    }
}
#endif
