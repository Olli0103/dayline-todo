// The Share extension's own model, compiled into these tests through the link ShareModel.swift
// (no test target can import an app extension). On iOS and macOS: Linux has no share sheet.
#if os(iOS) || os(macOS)
import Foundation
import OpenTodoExtensionBridge
import Testing

/// Stands in for Extensions/Shared/AppGroup.swift, which needs the extension's Info.plist.
enum AppGroup {
    static var container: SharedContainer? { nil }
    static func notifyApp() {}
}

/// A share sheet that hands over one text and counts how it was closed.
private final class FakeShareSheet: NSExtensionContext {
    private(set) var completions = 0
    private(set) var cancellations = 0

    override var inputItems: [Any] {
        let item = NSExtensionItem()
        item.attributedContentText = NSAttributedString(string: "Read later")
        return [item]
    }

    override func completeRequest(returningItems items: [Any]?, completionHandler: ((Bool) -> Void)? = nil) {
        completions += 1
    }

    override func cancelRequest(withError error: any Error) {
        cancellations += 1
    }
}

@Suite("Share sheet: Save")
@MainActor
struct ShareModelTests {
    @Test("Repeated taps on Save queue one task and close the sheet once")
    func repeatedSave() async throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(todayState(items: []))
        let sheet = FakeShareSheet()
        let model = ShareModel(context: sheet, container: container)
        await model.load()
        #expect(model.canSave)

        model.save()
        let queued = container.queuedCommands()
        #expect(queued.count == 1)
        #expect(model.isSaved)
        #expect(!model.canSave)

        // The sheet is still closing: more taps, also after an edit or once the app took the task in.
        model.title = "Edited"
        model.save()
        #expect(container.queuedCommands() == queued)
        for command in queued { container.removeCommand(command.id) }
        model.save()
        model.cancel()
        #expect(container.queuedCommands().isEmpty)
        #expect(sheet.completions == 1)
        #expect(sheet.cancellations == 0)
    }

    @Test("A failed save keeps the sheet open, and Save works again and queues one task")
    func retryAfterFailure() async throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(todayState(items: []))
        // A file where the queue's folder belongs: nothing can be written into it.
        try Data().write(to: container.url.appendingPathComponent("queue"))
        let sheet = FakeShareSheet()
        let model = ShareModel(context: sheet, container: container)
        await model.load()

        model.save()
        model.save()
        #expect(model.saveFailed)
        #expect(!model.isSaved)
        #expect(model.canSave)
        #expect(sheet.completions == 0)

        try FileManager.default.removeItem(at: container.url.appendingPathComponent("queue"))
        model.title = "Read tomorrow"
        model.save()
        model.save()
        #expect(!model.saveFailed)
        #expect(sheet.completions == 1)
        let queued = container.queuedCommands()
        #expect(queued.count == 1)
        guard case let .create(_, title, _) = queued.first?.action else {
            Issue.record("Expected a new task")
            return
        }
        #expect(title == "Read tomorrow")
    }

    @Test("Cancel before saving closes the sheet and queues nothing")
    func cancel() async throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(todayState(items: []))
        let sheet = FakeShareSheet()
        let model = ShareModel(context: sheet, container: container)
        await model.load()

        model.cancel()
        #expect(sheet.cancellations == 1)
        #expect(sheet.completions == 0)
        #expect(container.queuedCommands().isEmpty)
    }
}
#endif
