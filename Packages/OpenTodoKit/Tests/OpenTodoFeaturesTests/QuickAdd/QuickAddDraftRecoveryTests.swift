import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

/// Issue #39: a draft that can't be written, read or removed is reported, nothing the user
/// typed is lost, and a finished draft does not come back.
@Suite("Quick Add draft: recovery when the device's storage fails")
@MainActor
struct QuickAddDraftRecoveryTests {
    /// File operations that fail while the test says so. Everything else is the real disk.
    @MainActor
    private final class Faults {
        var failsReading = false
        var failsWriting = false
        var failsRemoving = false
        var failsOverwriting = false
        var failsMoving = false
        private(set) var writes = 0

        var files: QuickAddDraftFiles {
            let disk = QuickAddDraftFiles()
            var files = disk
            files.read = { url in
                if self.failsReading, FileManager.default.fileExists(atPath: url.path) {
                    throw CocoaError(.fileReadNoPermission)
                }
                return try disk.read(url)
            }
            files.write = { data, url in
                if self.failsWriting { throw CocoaError(.fileWriteOutOfSpace) }
                self.writes += 1
                try disk.write(data, url)
            }
            files.remove = { url in
                if self.failsRemoving { throw CocoaError(.fileWriteNoPermission) }
                try disk.remove(url)
            }
            files.overwrite = { data, url in
                if self.failsOverwriting { throw CocoaError(.fileWriteNoPermission) }
                try disk.overwrite(data, url)
            }
            files.move = { from, to in
                if self.failsMoving { throw CocoaError(.fileWriteNoPermission) }
                try disk.move(from, to)
            }
            return files
        }
    }

    private let faults = Faults()
    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("quick-add-recovery-\(UUID().uuidString)", isDirectory: true)
    private var url: URL { folder.appendingPathComponent("QuickAdd/draft.json") }
    private let repository = makeRepository()

    private func cleanUp() { try? FileManager.default.removeItem(at: folder) }

    private func draft(_ title: String) -> QuickAddDraft { QuickAddDraft(context: .inbox, title: title) }

    private func store() -> FileQuickAddDraftStore { FileQuickAddDraftStore(url: url, files: faults.files) }

    /// What the next launch finds, on a disk that works again.
    private func relaunched() -> FileQuickAddDraftStore { FileQuickAddDraftStore(url: url) }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private func writeFile(_ text: String) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func makeModel(_ store: any QuickAddDraftStore) -> (QuickAddModel, Task<Void, Never>) {
        let (lists, run) = makeLists(repository)
        let model = QuickAddModel(
            repository: repository, projects: lists.projects, store: store,
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        return (model, run)
    }

    // MARK: - Missing or unreadable

    @Test("No file is no draft and no problem; the missing folder is made on the first write")
    func missing() {
        defer { cleanUp() }
        let store = store()
        #expect(store.load() == nil && store.problem == nil)
        store.save(nil)
        #expect(store.problem == nil)
        store.save(draft("Buy milk"))
        #expect(store.problem == nil)
        #expect(relaunched().load()?.title == "Buy milk")
    }

    @Test(
        "A damaged file or one from a newer version is an unreadable draft, not a missing one",
        arguments: ["", "not json", #"{"version":1,"draft":{"title":"Half a"#, #"{"version":2,"draft":{}}"#])
    func unreadable(content: String) throws {
        defer { cleanUp() }
        try writeFile(content)
        let store = store()
        #expect(store.load() == nil)
        #expect(store.problem == .unreadable)

        // Opening and closing Quick Add without typing writes `nil`: the file stays.
        store.save(nil)
        #expect(store.problem == .unreadable)
        #expect(try Data(contentsOf: url) == Data(content.utf8))
    }

    @Test("Typing next to an unreadable draft keeps both, also after a relaunch, until it is discarded")
    func unreadableStaysBesideNewDraft() async throws {
        defer { cleanUp() }
        try writeFile("not json")
        let (model, run) = makeModel(store())
        defer { run.cancel() }
        #expect(model.draftProblem == .unreadable)
        model.present(in: .today)
        model.title = "Buy milk"
        #expect(model.draftProblem == .unreadable)

        let next = relaunched()
        #expect(next.load()?.title == "Buy milk")
        #expect(next.problem == .unreadable)
        #expect(try Data(contentsOf: next.earlierURL) == Data("not json".utf8))

        // Retrying changes nothing while it stays damaged.
        model.retryDraft()
        #expect(model.draftProblem == .unreadable && model.title == "Buy milk")

        // Saving the task does not decide about the earlier draft; the user does.
        #expect(await model.save())
        #expect(model.title.isEmpty && model.draftProblem == .unreadable)
        model.title = "Buy bread"
        model.discardEarlierDraft()
        #expect(model.draftProblem == nil && model.title == "Buy bread")
        #expect(!exists(next.earlierURL))
        #expect(relaunched().load()?.title == "Buy bread")
    }

    @Test("Discarding an unreadable draft before anything was typed deletes its file")
    func discardUnreadable() throws {
        defer { cleanUp() }
        try writeFile("not json")
        let (model, run) = makeModel(CoalescingQuickAddDraftStore(store(), delay: .seconds(60)))
        defer { run.cancel() }
        #expect(model.draftProblem == .unreadable)
        model.discardEarlierDraft()
        #expect(model.draftProblem == nil)
        #expect(!exists(url))
    }

    @Test("A draft that could not be read for a moment opens on Retry, or when Quick Add opens")
    func temporarilyUnreadable() {
        defer { cleanUp() }
        relaunched().save(draft("Call the plumber"))
        faults.failsReading = true
        let (model, run) = makeModel(store())
        defer { run.cancel() }
        let (other, otherRun) = makeModel(store())
        defer { otherRun.cancel() }
        #expect(model.title.isEmpty && model.draftProblem == .unreadable)
        model.retryDraft()
        #expect(model.title.isEmpty && model.draftProblem == .unreadable)

        faults.failsReading = false
        model.retryDraft()
        #expect(model.title == "Call the plumber" && model.draftProblem == nil)
        other.present(in: .inbox)
        #expect(other.title == "Call the plumber" && other.draftProblem == nil)
    }

    @Test("An earlier draft that is readable again never replaces typed text; it opens after that task")
    func earlierDraftWaits() async {
        defer { cleanUp() }
        relaunched().save(draft("Call the plumber"))
        faults.failsReading = true
        // The app's stack: the text typed just before Retry is only in memory.
        let (model, run) = makeModel(CoalescingQuickAddDraftStore(store(), delay: .seconds(60)))
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "Buy milk"
        faults.failsReading = false
        model.retryDraft()
        #expect(model.title == "Buy milk" && model.draftProblem == .earlierWaiting)
        #expect(relaunched().load()?.title == "Buy milk")

        #expect(await model.save())
        #expect(model.lastSaved?.task.title == "Buy milk")
        #expect(model.title == "Call the plumber" && model.draftProblem == nil)
        #expect(!model.isPresented)
        #expect(await model.save())
        #expect(model.lastSaved?.task.title == "Call the plumber")
        #expect(model.title.isEmpty)
        #expect(relaunched().load() == nil && relaunched().problem == nil)
    }

    @Test("Nothing is written over an unreadable draft that can't be moved aside")
    func unreadableCannotMove() throws {
        defer { cleanUp() }
        try writeFile("not json")
        faults.failsMoving = true
        let (model, run) = makeModel(store())
        defer { run.cancel() }
        model.title = "Buy milk"
        #expect(model.draftProblem == .unreadable && model.title == "Buy milk")
        #expect(try Data(contentsOf: url) == Data("not json".utf8))
        // Discarding it makes room for the text that waited in memory.
        model.discardEarlierDraft()
        #expect(model.draftProblem == nil)
        #expect(relaunched().load()?.title == "Buy milk")
    }

    // MARK: - Writing

    @Test("A failed write keeps the last stored draft and the current text; Retry stores it")
    func failedWrite() {
        defer { cleanUp() }
        let fileStore = store()
        let (model, run) = makeModel(fileStore)
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "Buy"
        faults.failsWriting = true
        model.title = "Buy milk"
        #expect(model.draftProblem == .notStored)
        #expect(model.title == "Buy milk" && model.canSave, "Typing and Add go on")
        #expect(relaunched().load()?.title == "Buy", "The last valid draft stays")
        #expect(fileStore.load()?.title == "Buy milk", "Another window gets the current text")

        model.retryDraft()
        #expect(model.draftProblem == .notStored)
        faults.failsWriting = false
        model.retryDraft()
        #expect(model.draftProblem == nil)
        #expect(relaunched().load()?.title == "Buy milk")
    }

    @Test("The next change, and leaving the app, store what an earlier write could not")
    func writesAgain() {
        defer { cleanUp() }
        faults.failsWriting = true
        let store = CoalescingQuickAddDraftStore(store(), delay: .seconds(60))
        store.save(draft("Buy"))
        store.flush()
        #expect(store.problem == .notStored && !store.hasUnwrittenDraft)
        #expect(store.load()?.title == "Buy")

        faults.failsWriting = false
        store.flush()
        #expect(store.problem == nil)
        #expect(relaunched().load()?.title == "Buy")

        faults.failsWriting = true
        store.save(draft("Buy mi"))
        store.flush()
        faults.failsWriting = false
        store.save(draft("Buy milk"))
        store.flush()
        #expect(store.problem == nil && relaunched().load()?.title == "Buy milk")
    }

    @Test("A delayed write that fails is reported once it ran")
    func delayedFailure() async {
        defer { cleanUp() }
        faults.failsWriting = true
        let (model, run) = makeModel(CoalescingQuickAddDraftStore(store(), delay: .milliseconds(20)))
        defer { run.cancel() }
        model.title = "Buy milk"
        #expect(model.draftProblem == nil)
        #expect(await eventually { model.draftProblem == .notStored })
        #expect(model.title == "Buy milk")
    }

    // MARK: - Finished drafts stay finished

    @Test("After a failed write, saving or discarding the task leaves nothing to restore", arguments: [true, false])
    func finishedAfterFailedWrite(saves: Bool) async {
        defer { cleanUp() }
        let coalescing = CoalescingQuickAddDraftStore(store(), delay: .milliseconds(20))
        let (model, run) = makeModel(coalescing)
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "Buy"
        coalescing.flush()
        faults.failsWriting = true
        model.title = "Buy milk"
        coalescing.flush()
        #expect(model.draftProblem == .notStored)
        // One more edit waits for its delayed write.
        model.title = "Buy milk and bread"
        if saves { #expect(await model.save()) } else { model.discard() }
        faults.failsWriting = false
        let writes = faults.writes
        #expect(model.draftProblem == nil && model.title.isEmpty)
        #expect(await staysTrue(for: .milliseconds(80)) { faults.writes == writes })
        coalescing.flush()
        coalescing.retry()
        #expect(coalescing.load() == nil)
        #expect(relaunched().load() == nil && relaunched().problem == nil)
    }

    @Test("A file that can't be removed is emptied, so the finished draft does not come back")
    func removalFallsBackToEmptying() async {
        defer { cleanUp() }
        let (model, run) = makeModel(store())
        defer { run.cancel() }
        model.title = "Buy milk"
        faults.failsRemoving = true
        #expect(await model.save())
        #expect(model.draftProblem == nil)
        #expect(exists(url))
        let next = relaunched()
        #expect(next.load() == nil && next.problem == nil)
        // The emptied file takes the next draft.
        next.save(draft("Buy bread"))
        #expect(relaunched().load()?.title == "Buy bread")
    }

    @Test("A draft that can be neither removed nor emptied is not offered again and goes on the next try")
    func removalRetried() async {
        defer { cleanUp() }
        let fileStore = store()
        let (model, run) = makeModel(fileStore)
        defer { run.cancel() }
        model.title = "Buy milk"
        faults.failsRemoving = true
        faults.failsOverwriting = true
        #expect(await model.save())
        #expect(model.draftProblem == .notRemoved)
        #expect(model.title.isEmpty && fileStore.load() == nil, "Not in this window, nor in another one")
        model.retryDraft()
        #expect(model.draftProblem == .notRemoved && model.title.isEmpty)

        faults.failsRemoving = false
        fileStore.flush()
        #expect(model.draftProblem == nil)
        #expect(!exists(url))
    }

    @Test("A task that can't be saved keeps its draft on the device")
    func failedTaskSave() async {
        defer { cleanUp() }
        let (model, run) = makeModel(store())
        defer { run.cancel() }
        model.title = "Buy milk"
        await repository.setFailure(.throwingOnce(.offline))
        #expect(await !model.save())
        #expect(relaunched().load() == model.draft)
        #expect(await model.save())
        #expect(relaunched().load() == nil)
    }

    // MARK: - Accounts

    @Test("Text and problems of one account never reach another; a closed account writes nothing back")
    func accounts() {
        defer { cleanUp() }
        let otherURL = folder.appendingPathComponent("Other/draft.json")
        let first = AccountQuickAddDraftStore(store())
        let second = AccountQuickAddDraftStore(FileQuickAddDraftStore(url: otherURL))
        let slot = QuickAddDraftSlot(first, delay: .seconds(60))
        let (model, run) = makeModel(slot.store)
        defer { run.cancel() }
        faults.failsWriting = true
        model.title = "Typed on the first account"
        slot.flush()
        #expect(model.draftProblem == .notStored)

        first.close()
        slot.use(second)
        #expect(model.draftProblem == nil)
        #expect(slot.store.problem == nil && slot.store.load() == nil)
        let (next, nextRun) = makeModel(slot.store)
        defer { nextRun.cancel() }
        #expect(next.title.isEmpty && next.draftProblem == nil)

        // The window of the first account is still open, and the disk works again.
        faults.failsWriting = false
        model.title = "Typed on the first account, late"
        model.retryDraft()
        model.discardEarlierDraft()
        #expect(!exists(url) && !exists(otherURL))
        next.title = "Typed on the second account"
        slot.flush()
        #expect(FileQuickAddDraftStore(url: otherURL).load()?.title == "Typed on the second account")
        #expect(!exists(url))
    }
}
