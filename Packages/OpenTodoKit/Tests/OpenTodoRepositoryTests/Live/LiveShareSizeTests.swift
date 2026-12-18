import Foundation
import OpenTodoAPI
import OpenTodoExtensionBridge
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// Audit 7 end to end: a task saved from the share sheet at the server's limit for one value
/// (65,536 bytes as sent) is taken in by the app, sent, stored by the server and read by
/// another device with every character: quotes, backslashes, line breaks, emoji and the
/// shared address. The server here refuses a value over the limit, as the real one does.
@Suite("LiveRepository: shared tasks at the size limit reach another device whole (audit 7)")
struct LiveShareSizeTests {
    private let account = "account-1"
    private let address = URL(string: "https://example.com/article?id=7")!

    /// `x`, then `unit`s and `a`s, then `x`: exactly `bytes` bytes encoded (its quotes too),
    /// with no white space at its ends (the share sheet trims it).
    private func content(bytes: Int, of unit: String) -> String {
        let unitBytes = SyncValueSize.encodedBytes(of: unit) - 2
        let inner = bytes - 4
        return "x" + String(repeating: unit, count: inner / unitBytes)
            + String(repeating: "a", count: inner % unitBytes)
            + "x"
    }

    /// The server's rule (upstream docs/sync.md v1.15.0, "Limits"), counted on the value as it
    /// arrived: re-encoded as the client encodes it, which gives the same bytes.
    private func refuseOverLimit(_ server: FakeServer) {
        server.update { state in
            state.refuse = { op in
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                let bytes = (try? encoder.encode(op.value))?.count ?? .max
                return bytes > 64 * 1_024 ? "too_large" : nil
            }
        }
    }

    /// Another device on the same server: its own store and device ID, so the server hands it
    /// the first device's ops.
    private func secondDevice(_ server: FakeServer) -> (LiveRepository, any LocalStore) {
        let store = InMemoryLocalStore(deviceID: "opentodo-apple:second-device")
        let configuration = ServerConfiguration(baseURL: URL(string: "https://opentodo.example.com")!)!
        let client = OpenTodoClient(
            server: configuration, transport: server, auth: OpenTodoTokenAuth(token: "ot_test_token_not_real"),
            retryPolicy: .default,
            environment: ClientEnvironment(now: { Fixtures.referenceDate }, jitter: { 0.5 }, sleep: { _ in }))
        let repository = LiveRepository(
            store: store, client: client, clock: TestClock().clock, calendar: Fixtures.referenceCalendar,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }))
        return (repository, store)
    }

    @Test(
        "An oversized legacy share survives relaunch, allows later saves and syncs once edited",
        arguments: StoreKind.allCases)
    func legacyRecovery(kind: StoreKind) async throws {
        let now = Fixtures.referenceDate
        let h = try await Harness(kind)
        refuseOverLimit(h.server)
        let container = SharedContainer(
            url: FileManager.default.temporaryDirectory.appendingPathComponent("ShareReview-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: container.url) }
        let ledger = container.url.appendingPathComponent("ledger.json")
        let original = ExtensionCommand(
            accountID: account,
            action: .create(taskID: "older", title: "Keep", notes: String(repeating: "\"", count: 40_000)),
            issuedAt: now, source: .share)
        let later = ExtensionCommand(
            accountID: account, action: .create(taskID: "later", title: "New", notes: nil),
            issuedAt: now.addingTimeInterval(1), source: .share)
        try container.enqueue(original)
        try container.enqueue(later)
        func launch() async -> ExtensionIntakeReport {
            await ExtensionCommandIntake(
                container: container, accountID: account, repository: h.repository, ledgerFile: ledger, now: { now }
            ).takeIn()
        }
        let report = await launch()
        #expect(report.needsEditing == [original.id])
        #expect(report.stored == [later.id])
        #expect(report.dropped.isEmpty)
        #expect(!report.stoppedEarly)
        #expect(try await h.repository.currentTask(original.taskID) == nil)
        #expect(container.queuedCommandIDs(for: account) == [original.id])
        let relaunched = ExtensionCommandIntake(
            container: container, accountID: account, repository: h.repository, ledgerFile: ledger, now: { now })
        let retry = await relaunched.takeIn()
        #expect(!retry.hasChanges)
        #expect(await relaunched.shareForReview == original)
        #expect(container.queuedCommands() == [original])
        let edited = SharedTaskDraft(title: "Keep", notes: "Reviewed")
        try #require(try await relaunched.reviseShare(original, with: edited))
        #expect(try await !relaunched.reviseShare(original, with: edited))
        #expect(await launch().stored == [original.id])
        #expect(container.queuedCommands().isEmpty)
        #expect(await launch().stored.isEmpty)
        await h.repository.flush()
        #expect(h.server.task(original.taskID)?["description"] == .string("Reviewed"))
        #expect(try await h.repository.commandSyncStateSnapshot(original.id) == .confirmed)

        // A restored copy of the old queue without its ledger must not offer a save
        // that would be silently ignored because the task is already there.
        try container.enqueue(original)
        let restored = ExtensionCommandIntake(
            container: container, accountID: account, repository: h.repository, ledgerFile: nil)
        #expect(await restored.takeIn().alreadyTakenIn == [original.id])
        #expect(await restored.shareForReview == nil)
        #expect(try await h.repository.currentTask(original.taskID)?.notes == "Reviewed")
    }

    @Test("Title and notes of 65,536 bytes as sent arrive whole on another device", arguments: StoreKind.allCases)
    func roundTrip(kind: StoreKind) async throws {
        let now = Fixtures.referenceDate
        let h = try await Harness(kind)
        refuseOverLimit(h.server)
        let container = SharedContainer(
            url: FileManager.default.temporaryDirectory
                .appendingPathComponent("LiveShareSizeTests-\(UUID().uuidString)", isDirectory: true))
        defer { try? FileManager.default.removeItem(at: container.url) }
        try container.writeState(SharedTodayState(account: SharedAccount(id: account), today: .none))

        // Shared from a web page: its title, a selection of 40,000-odd quotes, emoji, backslashes
        // and line breaks, and the page's address below it, 65,536 bytes as sent in all.
        let urlBlock = "\n\n" + address.absoluteString
        let selection = content(
            bytes: SyncValueSize.maximumBytes - (SyncValueSize.encodedBytes(of: urlBlock) - 2),
            of: "\"\"\"\"\"\"\"\"\"\" 😀 \\ \n")
        let shared = try #require(
            SharedTaskDraft(
                items: SharedItems(texts: [selection], urls: [address], title: "Seite \"zitiert\" 😀 \\ ok")))
        let sharedNotes = try #require(shared.notes)
        #expect(sharedNotes == selection + urlBlock)
        #expect(SyncValueSize.encodedBytes(of: sharedNotes) == 65_536)
        #expect(shared.canSave)

        // Typed and pasted into the sheet: a title of 65,536 bytes too.
        let typed = SharedTaskDraft(
            title: content(bytes: 65_536, of: "Zeile \"zitiert\" \\ 👩‍👩‍👧 / "),
            notes: content(bytes: 65_536, of: "\\\n\"https://example.com/a/b\"\n"))
        #expect(SyncValueSize.encodedBytes(of: typed.title) == 65_536)
        #expect(typed.canSave)

        var tasks: [(id: TaskID, command: CommandID, draft: TaskDraft)] = []
        for draft in [shared, typed] {
            let result = try container.queueSharedTask(draft, at: now, shownFor: SharedAccount(id: account))
            guard case let .queued(command) = result, case let .create(taskID, _, _) = command.action else {
                Issue.record("Expected a queued task, got \(result)")
                return
            }
            tasks.append((taskID, command.id, draft.taskDraft))
        }

        let report = await ExtensionCommandIntake(
            container: container, accountID: account, repository: h.repository, ledgerFile: nil, now: { now }
        ).takeIn()
        #expect(Set(report.stored) == Set(tasks.map(\.command)))
        #expect(report.dropped.isEmpty)
        await h.repository.flush()

        let (second, secondStore) = secondDevice(h.server)
        await second.refresh()
        for task in tasks {
            // Sent and confirmed: no field was left out or refused.
            #expect(try await h.repository.commandSyncStateSnapshot(task.command) == .confirmed)
            // On the wire, each value is the bytes the share sheet measured.
            for text in [task.draft.trimmedTitle, task.draft.notes ?? ""] {
                let encoded = String(decoding: SyncValueSize.encoded(text), as: UTF8.self)
                #expect(h.server.syncCalls.contains { $0.rawBody.contains(encoded) })
            }
            // Stored by the server, and read back by the other device, whole.
            let stored = try #require(h.server.task(task.id))
            #expect(stored["title"] == .string(task.draft.trimmedTitle))
            #expect(stored["description"] == .string(task.draft.notes ?? ""))
            let read = try #require(try await secondStore.task(task.id))
            #expect(read.title == task.draft.trimmedTitle)
            #expect(read.notes == task.draft.notes)
        }
    }
}
