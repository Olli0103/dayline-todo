import Foundation
import OpenTodoDesignSystem
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing

/// Issue #384: the notes preview of a list row, from the store's row streams to
/// ``TaskRowPresentation``. The fixtures' rows always carried the whole note; the SQLite
/// rows carried none, so a live list showed no preview. Both stores are held to the same
/// result here: every row with a plaintext note has its preview, an end-to-end encrypted
/// note never reaches a row, and a row carries the start of a long note only.
@Suite("Notes previews from the store's list rows")
struct RowNotesPreviewStoreTests {
    enum Store: String, CaseIterable, Sendable {
        case fixtures, sqlite
    }

    static let now = Fixtures.referenceDate
    static let calendar = Fixtures.referenceCalendar
    static let project = Project(id: "notes-project", name: "Synthetic project")
    static let cipher = "enc:v1:c3ludGhldGljLWNpcGhlcnRleHQ"

    /// Synthetic tasks, six each: in the Inbox (no project, no date), in the project and due
    /// tomorrow (Upcoming), and in the project and due today (Today). Search finds all.
    static func tasks() -> [TaskItem] {
        let today = CalendarDay(now, in: calendar)
        let tomorrow = CalendarDay(now.addingTimeInterval(86_400), in: calendar)
        let long = "# Long note\n\n" + String(repeating: "word ", count: 4_000) + "the-end"
        let groups: [(prefix: String, projectID: ProjectID?, due: Due?)] = [
            ("inbox", nil, nil), ("project", project.id, .allDay(tomorrow)), ("today", project.id, .allDay(today)),
        ]
        var result: [TaskItem] = []
        for (index, group) in groups.enumerated() {
            let notes: [(name: String, notes: String?)] = [
                ("markdown", "# Heading\nA line of **text** with a [link](https://example.com)."),
                ("plain", "Call back before noon"),
                ("long", long),
                ("none", nil),
                ("sealed", cipher),
                // Plain text that only starts like the envelope is the user's own text.
                ("lookalike", "enc:very rough draft"),
            ]
            for (offset, note) in notes.enumerated() {
                result.append(
                    TaskItem(
                        id: TaskID("\(group.prefix)-\(note.name)"), title: "Synthetic \(group.prefix) \(note.name)",
                        notes: note.notes, due: group.due, projectID: group.projectID, createdAt: now,
                        position: Double(index * 100 + offset + 1)))
            }
        }
        return result
    }

    private func makeStore(_ kind: Store) async throws -> any LocalStore {
        switch kind {
        case .fixtures:
            return InMemoryLocalStore(projects: [Self.project], tasks: Self.tasks())
        case .sqlite:
            let store = try SQLiteLocalStore.inMemory()
            try await store.applyServerChanges(
                ServerChanges(tasks: Self.tasks(), projects: [Self.project], cursor: 1))
            return store
        }
    }

    private func first<Element: Sendable>(_ stream: AsyncStream<Element>) async -> Element? {
        for await element in stream { return element }
        return nil
    }

    /// The rows of every list-row stream, by the list's name.
    private func rows(of store: any LocalStore) async throws -> [(list: String, rows: [TaskItem])] {
        let (calendar, now) = (Self.calendar, Self.now)
        let today = try #require(await first(store.observeTodayRows(calendar: calendar, now: { now })))
        let upcoming = try #require(await first(store.observeUpcomingRows(calendar: calendar, now: { now })))
        let inbox = try #require(await first(store.observeInboxRows()))
        let project = try #require(await first(store.observeProjectRows(Self.project.id)))
        let grouped = try #require(await first(store.observeGroupedProjectRows(Self.project.id)))
        let search = try #require(await first(store.observeSearchRows("Synthetic")))
        return [
            ("Today", today.all), ("Upcoming", upcoming.flatMap(\.tasks)), ("Inbox", inbox), ("Project", project),
            ("Project by section", grouped.flatMap(\.tasks)), ("Search", search),
        ]
    }

    private func presentation(_ task: TaskItem) -> TaskRowPresentation {
        TaskRowPresentation(
            task: task, projectName: nil, now: Self.now, calendar: Self.calendar, locale: Locale(identifier: "en_US"))
    }

    @Test("Every row with a plaintext note shows its preview; an encrypted note shows none", arguments: Store.allCases)
    func previews(kind: Store) async throws {
        let store = try await makeStore(kind)
        let stored = Dictionary(uniqueKeysWithValues: Self.tasks().map { ($0.id, $0) })
        let lists = try await rows(of: store)
        #expect(lists.first { $0.list == "Inbox" }?.rows.count == 6)
        #expect(lists.first { $0.list == "Project" }?.rows.count == 12)
        #expect(lists.first { $0.list == "Project by section" }?.rows.count == 12)
        #expect(lists.first { $0.list == "Today" }?.rows.count == 6)
        #expect(lists.first { $0.list == "Upcoming" }?.rows.contains { $0.id == "project-markdown" } == true)
        #expect(lists.first { $0.list == "Search" }?.rows.count == 18)

        for (list, rows) in lists {
            var eligible = 0
            var shown = 0
            for row in rows {
                let full = try #require(stored[row.id])
                let presented = presentation(row)
                if full.areNotesEncrypted {
                    #expect(presented.notesPreview == nil, "\(list): \(full.id)")
                    #expect(!presented.accessibilityLabel.contains("enc:"), "\(list): \(full.id)")
                    continue
                }
                // The row says what a row with the whole note would say.
                let expected = NotesPreview.text(for: full.notes)
                #expect(presented.notesPreview == expected, "\(list): \(full.id)")
                guard let expected else { continue }
                eligible += 1
                if presented.notesPreview != nil { shown += 1 }
                #expect(presented.accessibilityLabel.contains("Notes: \(expected)"), "\(list): \(full.id)")
            }
            #expect(shown == eligible, "\(list): \(shown) of \(eligible) previews")
            #expect(eligible > 0, "\(list) has no row with a note")
        }
    }

    @Test("The preview keeps the words and drops the Markdown", arguments: Store.allCases)
    func markdown(kind: Store) async throws {
        let store = try await makeStore(kind)
        let inbox = try #require(await first(store.observeInboxRows()))
        let row = try #require(inbox.first { $0.id == "inbox-markdown" })
        #expect(presentation(row).notesPreview == "Heading A line of text with a link.")
        let lookalike = try #require(inbox.first { $0.id == "inbox-lookalike" })
        #expect(presentation(lookalike).notesPreview == "enc:very rough draft")
    }

    @Test("A SQLite row carries the start of a long note and no ciphertext; the task itself is whole")
    func boundedRows() async throws {
        let store = try await makeStore(.sqlite)
        for (list, rows) in try await rows(of: store) {
            for row in rows {
                #expect((row.notes ?? "").count <= 1_001, "\(list): \(row.id)")
                #expect(!EncryptedValue.isEncrypted(row.notes), "\(list): \(row.id)")
                if row.id.rawValue.hasSuffix("-sealed") { #expect(row.notes == nil, "\(list): \(row.id)") }
            }
        }
        let long = try #require(Self.tasks().first { $0.id == "inbox-long" })
        #expect(try await store.task("inbox-long")?.notes == long.notes)
        #expect(try await store.task("inbox-sealed")?.notes == Self.cipher)
        // A long note's preview ends with "…", as with the whole note.
        let inbox = try #require(await first(store.observeInboxRows()))
        let row = try #require(inbox.first { $0.id == "inbox-long" })
        #expect(presentation(row).notesPreview?.hasSuffix("…") == true)
    }
}
