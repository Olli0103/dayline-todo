import Foundation
import OpenTodoModel
import OpenTodoWatchBridge
import Testing
@testable import OpenTodoExtensionBridge

/// A fresh shared folder in the temporary directory, removed by `cleanUp()`.
struct TemporaryContainer {
    let container: SharedContainer

    init() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ExtensionBridgeTests-\(UUID().uuidString)", isDirectory: true)
        container = SharedContainer(url: url)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: container.url)
    }
}

let referenceNow = Date(timeIntervalSince1970: 1_773_223_200)

var utcCalendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
    return calendar
}

func todayState(account: String? = "account-1", items: [TodaySnapshot.Item], totalCount: Int? = nil)
    -> SharedTodayState
{
    SharedTodayState(
        account: account.map(SharedAccount.init(id:)),
        today: TodaySnapshot(generatedAt: referenceNow, items: items, totalCount: totalCount))
}

func item(_ id: TaskID, due: CalendarDay? = nil, overdue: Bool = false, evening: Bool = false) -> TodaySnapshot.Item {
    TodaySnapshot.Item(
        id: id, title: "Task \(id.rawValue)", due: due.map { Due.allDay($0) }, isOverdue: overdue, isEvening: evening)
}

@Suite("Shared container")
struct SharedContainerTests {
    @Test("The Today state is written, read back, and not rewritten when nothing changed")
    func stateRoundTrip() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        #expect(container.readState() == nil, "Nothing written yet")

        let state = todayState(items: [item("a")])
        #expect(try container.writeState(state))
        #expect(container.readState() == state)

        var later = state
        later.today.generatedAt = referenceNow.addingTimeInterval(60)
        #expect(try !container.writeState(later), "Only the time differs: no write, no reload")

        let changed = todayState(items: [item("a"), item("b")])
        #expect(try container.writeState(changed))
        #expect(container.readState()?.today.items.map(\.id) == ["a", "b"])
    }

    @Test("The whole shared folder is kept out of backups, before its first file; a failed mark costs nothing")
    func keptOutOfBackups() throws {
        struct Refused: Error {}
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        var marks: [(url: URL, isEmpty: Bool)] = []
        let mark: (URL) throws -> Void = { url in
            let contents = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? ["?"]
            marks.append((url, contents.isEmpty))
        }

        container.keepOutOfBackups(mark)
        // The folder that holds today.json, the queue and the open request, while empty.
        #expect(marks.map(\.url) == [container.url])
        #expect(marks.first?.isEmpty == true)
        let inside = container.url.standardizedFileURL.path + "/"
        for file in [container.stateFile, container.queueFolder, container.openRequestFile] {
            #expect(file.standardizedFileURL.path.hasPrefix(inside), "\(file.lastPathComponent)")
        }

        // Every launch marks it again; a mark that fails leaves the folder usable.
        #expect(try container.writeState(todayState(items: [item("a")])))
        container.keepOutOfBackups(mark)
        #expect(marks.count == 2 && marks.last?.isEmpty == false)
        container.keepOutOfBackups { _ in throw Refused() }
        #expect(container.readState()?.today.items.map(\.id) == ["a"])
    }

    @Test("Every launch sets the file protection of the folder and everything an earlier build left in it")
    func protectsExistingFiles() throws {
        struct Refused: Error {}
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        var protected: [String] = []
        container.protectExistingFiles { protected.append($0.lastPathComponent) }
        #expect(protected.isEmpty, "No folder yet")

        try container.writeState(todayState(items: [item("a")]))
        try container.enqueue(
            ExtensionCommand(
                id: "c1", accountID: "account-1", action: .create(taskID: "new", title: "Milk", notes: nil),
                issuedAt: referenceNow, source: .share))
        try container.requestOpen(.quickAdd, at: referenceNow)
        // One refusal does not keep the rest from being protected.
        container.protectExistingFiles { file in
            protected.append(file.lastPathComponent)
            throw Refused()
        }
        // The queue's lock (audit 1) is a file of the folder too.
        #expect(
            Set(protected) == [
                container.url.lastPathComponent, "today.json", "queue", "c1.json", "open-request.json", "queue.lock",
            ])
        #expect(protected.count == 6)

        container.protectExistingFiles()
        #expect(container.readState()?.today.items.map(\.id) == ["a"])
        #expect(container.queuedCommands().map(\.id) == ["c1"])
    }

    @Test("Files are written whole, and on iPhone and Watch encrypted until the first unlock")
    func writingOptions() {
        #expect(SharedContainer.writingOptions.contains(.atomic))
        #if os(iOS) || os(watchOS)
        #expect(SharedContainer.writingOptions.contains(.completeFileProtectionUntilFirstUserAuthentication))
        #endif
    }

    @Test("Signed out carries no tasks, even when built with some")
    func signedOutIsEmpty() {
        let state = todayState(account: nil, items: [item("a")])
        #expect(state.account == nil)
        #expect(state.today.items.isEmpty)
        #expect(state == .signedOut)
    }

    @Test("A state of another schema version or a damaged file reads as nothing")
    func otherVersion() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        var state = todayState(items: [item("a")])
        state.version = ExtensionSchema.version + 1
        try container.writeState(state)
        #expect(container.readState() == nil)

        try Data("{not json".utf8).write(to: container.stateFile)
        #expect(container.readState() == nil)
    }

    @Test("Queued commands come back oldest first and leave one by one")
    func queueOrder() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let late = ExtensionCommand(
            id: "c2", accountID: "account-1", action: .complete("a"), issuedAt: referenceNow.addingTimeInterval(5),
            source: .widget)
        let early = ExtensionCommand(
            id: "c1", accountID: "account-1", action: .create(taskID: "new", title: "Milk", notes: nil),
            issuedAt: referenceNow, source: .share)
        try container.enqueue(late)
        try container.enqueue(early)
        try container.enqueue(early)  // the same command again replaces its file
        #expect(container.queuedCommands() == [early, late])

        container.removeCommand("c1")
        #expect(container.queuedCommands() == [late])
        container.removeAllCommands()
        #expect(container.queuedCommands().isEmpty)
    }

    @Test("A damaged command is removed; one of another schema version waits for its app")
    func damagedAndForeignCommands() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let good = ExtensionCommand(
            id: "good", accountID: "account-1", action: .complete("a"), issuedAt: referenceNow, source: .widget)
        try container.enqueue(good)
        var newer = good
        newer.id = "newer"
        newer.version = ExtensionSchema.version + 1
        try container.enqueue(newer)
        let damaged = container.queueFolder.appendingPathComponent("damaged.json")
        try Data("{\"version\": 1, \"id\": 3}".utf8).write(to: damaged)
        // A valid command stored under another ID's name is not trusted either.
        let misnamed = container.queueFolder.appendingPathComponent("other.json")
        try ExtensionCoder.encode(good).write(to: misnamed)

        #expect(container.queuedCommands() == [good])
        #expect(!FileManager.default.fileExists(atPath: damaged.path))
        #expect(!FileManager.default.fileExists(atPath: misnamed.path))
        #expect(
            FileManager.default.fileExists(
                atPath: container.queueFolder.appendingPathComponent("newer.json").path),
            "Left for an app that speaks its version")
    }

    @Test("A command ID that cannot be a file name is refused")
    func malformedID() {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let command = ExtensionCommand(
            id: "../../escape", accountID: "account-1", action: .complete("a"), issuedAt: referenceNow,
            source: .widget)
        #expect(throws: SharedContainerError.malformedCommandID) { try temporary.container.enqueue(command) }
        #expect(temporary.container.queuedCommands().isEmpty)
    }

    @Test("An open request is taken once, and only while fresh")
    func openRequest() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        #expect(container.takeOpenRequest(now: referenceNow) == nil)

        try container.requestOpen(.quickAdd, at: referenceNow)
        #expect(container.takeOpenRequest(now: referenceNow.addingTimeInterval(10))?.place == .quickAdd)
        #expect(container.takeOpenRequest(now: referenceNow.addingTimeInterval(11)) == nil, "Taken already")

        try container.requestOpen(.quickAdd, at: referenceNow)
        #expect(container.takeOpenRequest(now: referenceNow.addingTimeInterval(SharedOpenRequest.lifetime + 1)) == nil)
        #expect(container.takeOpenRequest(now: referenceNow) == nil, "A stale request is discarded")
    }

    @Test("Reset leaves the signed-out state and nothing queued")
    func reset() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(todayState(items: [item("a")]))
        try container.enqueue(
            ExtensionCommand(accountID: "account-1", action: .complete("a"), issuedAt: referenceNow, source: .widget))
        try container.requestOpen(.quickAdd, at: referenceNow)

        try container.reset()
        #expect(container.readState() == .signedOut)
        #expect(container.queuedCommands().isEmpty)
        #expect(container.takeOpenRequest(now: referenceNow) == nil)
    }

    @Test("After a sign-out, reset removes that account's commands only; without one, every command")
    func resetForAccount() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let forA = share("For A", account: "A")
        let forB = share("For B", account: "B")
        try container.enqueue(forA)
        try container.enqueue(forB)
        try container.requestOpen(.quickAdd, at: referenceNow)

        try container.reset(retiring: "A")
        #expect(container.queuedCommands() == [forB], "What B queued is never removed by A's cleanup")
        #expect(container.isRetired("A"))
        #expect(!container.isRetired("B"))
        #expect(container.readState() == .signedOut)
        #expect(container.takeOpenRequest(now: referenceNow) == nil)

        try container.reset()
        #expect(container.queuedCommands().isEmpty, "A launch while signed out: nobody can take them in")
    }

    @Test("Commands survive encoding with every action")
    func commandCoding() throws {
        let commands = [
            ExtensionCommand(accountID: "a", action: .complete("t"), issuedAt: referenceNow, source: .widget),
            ExtensionCommand(
                accountID: "a", action: .create(taskID: "n", title: "Read “this”", notes: "https://example.com/x"),
                issuedAt: referenceNow, source: .share),
        ]
        for command in commands {
            let decoded = try ExtensionCoder.decode(ExtensionCommand.self, from: ExtensionCoder.encode(command))
            #expect(decoded == command)
        }
    }
}

/// A Share save for `account`.
private func share(_ title: String, account: String, id: CommandID = .generate()) -> ExtensionCommand {
    ExtensionCommand(
        id: id, accountID: account, action: .create(taskID: .generate(), title: title, notes: nil),
        issuedAt: referenceNow,
        source: .share)
}

/// Gives `path` the POSIX permissions `mode` until `restore` runs.
private func setPermissions(_ mode: Int, of path: String) throws {
    try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
}

/// Audit 1: what the extensions saved is never lost unannounced at sign-out. The app and an
/// extension are separate processes; the queue's lock and the retired accounts are what
/// they share.
@Suite("Shared container: sign-out and the extensions' saves")
struct SharedContainerSignOutTests {
    @Test("The queue is counted per account; a file of another version counts when it names the account")
    func countsPerAccount() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        #expect(container.queuedCommandIDs(for: "A") == [], "No queue yet: nothing waiting")

        let first = share("First", account: "A", id: "a1")
        try container.enqueue(first)
        try container.enqueue(share("Other account", account: "B", id: "b1"))
        var newer = share("Newer build", account: "A", id: "a2")
        newer.version = ExtensionSchema.version + 1
        try container.enqueue(newer)
        // Damaged, or named after another ID: never applied, so never lost either.
        try Data("{\"version\": 1, \"id\": 3}".utf8).write(to: container.queueFolder.appendingPathComponent("x.json"))
        try ExtensionCoder.encode(first).write(to: container.queueFolder.appendingPathComponent("misnamed.json"))

        #expect(container.queuedCommandIDs(for: "A") == ["a1", "a2"])
        #expect(container.queuedCommandIDs(for: "B") == ["b1"])
        #expect(
            FileManager.default.fileExists(atPath: container.queueFolder.appendingPathComponent("x.json").path),
            "Counting removes nothing")

        // Another version without an account this build can read: it may be anybody's.
        try Data("{\"version\": 99, \"who\": \"A\"}".utf8).write(
            to: container.queueFolder.appendingPathComponent("future.json"))
        #expect(container.queuedCommandIDs(for: "A") == nil)
    }

    @Test("A queue that cannot be read is unknown, never empty")
    func unreadableIsUnknown() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.enqueue(share("Read later", account: "A", id: "a1"))
        let file = container.queueFolder.appendingPathComponent("a1.json")

        try setPermissions(0, of: file.path)
        defer { try? setPermissions(0o644, of: file.path) }
        try #require(!FileManager.default.isReadableFile(atPath: file.path))
        #expect(container.queuedCommandIDs(for: "A") == nil, "A file that can't be read")
        try setPermissions(0o644, of: file.path)

        try setPermissions(0, of: container.queueFolder.path)
        defer { try? setPermissions(0o755, of: container.queueFolder.path) }
        #expect(container.queuedCommandIDs(for: "A") == nil, "A folder that can't be read")
        #expect(container.queuedCommands().isEmpty, "What the intake reads: nothing it could take in")
        try setPermissions(0o755, of: container.queueFolder.path)
        #expect(container.queuedCommandIDs(for: "A") == ["a1"])
    }

    @Test("Retiring an account fences it in every writer, removes its saves only, and keeps another account's")
    func retireFences() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(todayState(account: "A", items: [item("a")]))
        try container.enqueue(share("Waiting", account: "A", id: "a1"))
        try container.enqueue(share("B's", account: "B", id: "b1"))
        try container.requestOpen(.quickAdd, at: referenceNow)

        var seen: Set<CommandID>?
        #expect(
            try container.retire("A") { waiting in
                seen = waiting
                return true
            })
        #expect(seen == ["a1"], "Decided on exactly what was waiting")
        #expect(container.isRetired("A"))
        #expect(container.readState() == .signedOut)
        #expect(container.queuedCommandIDs(for: "A") == [])
        #expect(container.queuedCommandIDs(for: "B") == ["b1"])
        #expect(container.takeOpenRequest(now: referenceNow) == nil)

        // A save, a widget's completion and a publisher that is still stopping: refused.
        #expect(throws: SharedContainerError.accountSignedOut) {
            try container.enqueue(share("Late", account: "A"))
        }
        #expect(throws: SharedContainerError.accountSignedOut) {
            try container.writeState(todayState(account: "A", items: [item("a")]))
        }
        #expect(container.readState() == .signedOut)
        #expect(container.queuedCommandIDs(for: "A") == [])
        // Another account works as before.
        try container.writeState(todayState(account: "B", items: []))
        try container.enqueue(share("B's next", account: "B", id: "b2"))
        #expect(container.queuedCommandIDs(for: "B") == ["b1", "b2"])
    }

    @Test("A retirement the question did not cover changes nothing")
    func refusedRetirement() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let state = todayState(account: "A", items: [item("a")])
        try container.writeState(state)
        try container.enqueue(share("Waiting", account: "A", id: "a1"))

        #expect(try !container.retire("A") { _ in false })
        #expect(!container.isRetired("A"))
        #expect(container.readState() == state)
        #expect(container.queuedCommandIDs(for: "A") == ["a1"])
        try container.enqueue(share("Still welcome", account: "A", id: "a2"))
        #expect(container.queuedCommandIDs(for: "A") == ["a1", "a2"])
    }

    @Test("The Share extension saves nothing for a retired account, also while its state still names it")
    func shareAfterRetirement() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(todayState(account: "A", items: []))
        let draft = try #require(SharedTaskDraft(items: SharedItems(texts: ["Late"])))
        // The sheet opened for A before the sign-out.
        #expect(container.shareDestination() == .inbox(SharedAccount(id: "A")))

        try container.retire("A") { _ in true }
        #expect(container.shareDestination() == .signedOut)
        let result = try container.queueSharedTask(draft, at: referenceNow, shownFor: SharedAccount(id: "A"))
        #expect(result == .notSignedIn, "The sheet keeps the draft")
        #expect(container.queuedCommandIDs(for: "A") == [])

        // The signed-out state could not be written, the retirement was: still fenced.
        let stale = SharedContainer(url: container.url)
        try ExtensionCoder.encode(todayState(account: "A", items: [])).write(to: stale.stateFile)
        #expect(stale.shareDestination() == .signedOut)
        #expect(try stale.queueSharedTask(draft, at: referenceNow) == .notSignedIn)
    }

    @Test("The queue's lock excludes every other holder, also another process's view of the folder")
    func lockIsExclusive() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let app = temporary.container
        let extensionView = SharedContainer(url: app.url)
        _ = try app.withQueueLock {
            #expect(throws: SharedContainerError.lockUnavailable) {
                try extensionView.withQueueLock(waiting: false) {}
            }
        }
        // Released: the next holder gets it at once.
        try extensionView.withQueueLock(waiting: false) {}
    }

    @Test("Damaged retirement data does not reopen a signed-out account")
    func damagedRetirement() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.retire("A") { _ in true }
        try Data("{".utf8).write(to: container.retiredFile)
        #expect(container.isRetired("A"))
        #expect(throws: SharedContainerError.accountSignedOut) {
            try container.enqueue(share("Too late", account: "A", id: "a1"))
        }
        #expect(throws: SharedContainerError.accountSignedOut) {
            try container.writeState(todayState(account: "A", items: []))
        }
        #expect(container.queuedCommandIDs(for: "A") == [])
    }

    @Test("A retirement that cannot be recorded removes nothing")
    func unrecordableRetirement() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(todayState(account: "A", items: []))
        try container.enqueue(share("Waiting", account: "A", id: "a1"))
        // Where the retired accounts are kept is a folder: the file can't be written.
        try FileManager.default.createDirectory(at: container.retiredFile, withIntermediateDirectories: true)

        #expect(throws: (any Error).self) { try container.retire("A") { _ in true } }
        #expect(container.queuedCommandIDs(for: "A") == ["a1"])
        #expect(container.isRetired("A"), "No writes until the retirement record can be read")
        try FileManager.default.removeItem(at: container.retiredFile)
        #expect(!container.isRetired("A"))
        try container.enqueue(share("Next", account: "A", id: "a2"))
        #expect(container.queuedCommandIDs(for: "A") == ["a1", "a2"])
    }
}

@Suite("Widget links")
struct ExtensionLinkTests {
    @Test("Every link survives its URL; a task with its account")
    func roundTrip() {
        for link in [ExtensionLink.today, .quickAdd, .task("3f1c-task", account: "account-1"), .unownedTask] {
            #expect(ExtensionLink(url: link.url) == link)
        }
        #expect(
            ExtensionLink.task("abc", account: "account-1").url.absoluteString
                == "opentodo-extension://task/abc?account=account-1")
        // The same task ID of two accounts gives two links (issue #60).
        #expect(ExtensionLink.task("abc", account: "a").url != ExtensionLink.task("abc", account: "b").url)
        // An account ID is carried as it is, whatever its characters.
        let odd = ExtensionLink.task("abc", account: "a&account=b #1/ü")
        #expect(ExtensionLink(url: odd.url) == odd)
    }

    @Test("A task link without exactly one account names no task: the ID of an earlier build's link is dropped")
    func unowned() throws {
        for string in [
            "opentodo-extension://task/abc", "opentodo-extension://task/abc?account=",
            "opentodo-extension://task/abc?account=%20", "opentodo-extension://task/abc?other=a",
            "opentodo-extension://task/abc?account=a&account=b", "opentodo-extension://task",
        ] {
            let url = try #require(URL(string: string))
            #expect(ExtensionLink(url: url) == .unownedTask, "\(string)")
        }
        #expect(ExtensionLink.unownedTask.url.absoluteString == "opentodo-extension://task")
    }

    @Test("Other URLs are not links")
    func rejects() throws {
        for string in [
            "https://today", "opentodo-extension://tomorrow",
            "opentodo-extension://task/a/b", "opentodo-extension://today/extra", "opentodo-extension://task/a%20b",
            "opentodo-extension://task/a%20b?account=account-1", "opentodo-extension://task/a/b?account=account-1",
        ] {
            let url = try #require(URL(string: string))
            #expect(ExtensionLink(url: url) == nil, "\(string)")
        }
    }
}
