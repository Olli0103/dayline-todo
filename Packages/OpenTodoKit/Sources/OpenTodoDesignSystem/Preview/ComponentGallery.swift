#if DEBUG && canImport(SwiftUI)
import Foundation
import OpenTodoFixtures
import OpenTodoModel
import SwiftUI

/// Sample content for `#Preview`s and the snapshot tests: each component in its
/// relevant states, built from ``Fixtures`` with a fixed date, calendar and locale,
/// so every rendering is reproducible. DEBUG only.
enum Gallery {
    /// The fixed "now": Wednesday 11 March 2026, 11:00 in Berlin.
    static let now = Fixtures.referenceDate
    static let calendar = Fixtures.referenceCalendar
    static let width: CGFloat = 390

    static func locale(_ language: FixtureLanguage) -> Locale {
        switch language {
        case .english: Locale(identifier: "en_US")
        case .german: Locale(identifier: "de_DE")
        }
    }

    /// One gallery row: a fixture task and what the list passes in with it.
    struct Row {
        var task: TaskItem
        var projectName: String?
        /// The project's `color` as the server sends it (the fixture projects' colours).
        var projectColor: String?
        var labelNames: [String] = []
    }

    /// Label names for the row gallery, chosen per row to show one chip, two chips and
    /// "+n" (the fixture tasks carry fewer labels).
    static func labelNames(_ language: FixtureLanguage) -> (errands: String, more: [String]) {
        switch language {
        case .english: ("Errands", ["Paperwork", "Weekend", "Quick"])
        case .german: ("Besorgungen", ["Papierkram", "Wochenende", "Schnell"])
        }
    }

    static func task(_ key: Fixtures.SampleTask, _ language: FixtureLanguage) -> TaskItem? {
        Fixtures.sample(language, now: now, calendar: calendar).tasks.first { $0.id == key.id(language) }
    }

    /// Fixture tasks for the row gallery, each with the state it demonstrates.
    static func rows(_ language: FixtureLanguage) -> [Row] {
        let data = Fixtures.sample(language, now: now, calendar: calendar)
        let projects = Dictionary(uniqueKeysWithValues: data.projects.map { ($0.id, $0) })
        let labels = labelNames(language)
        func row(
            _ key: Fixtures.SampleTask,
            _ state: SyncState = .synced,
            priority: Int? = nil,
            labels: [String] = []
        ) -> Row? {
            guard var task = Gallery.task(key, language) else { return nil }
            task.syncState = state
            if let priority { task.priority = priority }
            let project = task.projectID.flatMap { projects[$0] }
            return Row(task: task, projectName: project?.name, projectColor: project?.color, labelNames: labels)
        }
        return [
            row(.buyMilk, labels: [labels.errands]),  // Inbox: title and one label
            row(.longTitle, labels: labels.more),  // very long title, today 18:00, "+1"
            row(.expenseReport, .failed(.offline)),  // P1, overdue since yesterday, failed
            row(.renewPassport, .notSynced),  // P2, overdue for 3 days, pending
            row(.tokyoCall, .sentToPhone),  // other time zone
            row(.prepareSlides, .savedOnWatch, priority: 3),  // P3 (neutral), tomorrow
            row(.electricityBill, .rejected(reason: "invalid")),  // refused
            row(.waterPlants, priority: 1),  // completed, P1
            row(.returnContract),  // P2, no due date, deadline today (orange)
            row(.cancelMembership),  // due in two days, deadline passed yesterday (red)
            row(.printPhotos),  // no due date, deadline in four days
        ].compactMap { $0 }
    }

    /// Tasks with notes (``NotesPreview``): Markdown notes shown as plain text, long notes
    /// cut at the line's end, notes over a metadata line, notes that only repeat the
    /// title, and a task without notes, which shows no extra line. The notes are made up.
    static func notesRows(_ language: FixtureLanguage) -> [(caption: String, row: Row)] {
        let german = language == .german
        let byID = Dictionary(uniqueKeysWithValues: Gallery.rows(language).map { ($0.task.id, $0) })
        func row(_ key: Fixtures.SampleTask, notes: String?) -> Row? {
            guard var row = byID[key.id(language)] else { return nil }
            row.task.notes = notes
            return row
        }
        let markdown =
            german
            ? "## Einkauf\n- **Hafermilch**, 2 Liter\n- [Angebote](https://example.com/angebote) ansehen"
            : "## Shopping\n- **Oat milk**, 2 litres\n- Check the [offers](https://example.com/offers)"
        let long =
            german
            ? "Belege vom Februar zuerst sortieren, dann die Reisekosten aus Hamburg nachtragen und alles vor Freitag einreichen."
            : "Sort the February receipts first, then add the travel costs from Hamburg and hand everything in before Friday."
        let entries: [(String, Row?)] = [
            ("Markdown", row(.buyMilk, notes: markdown)),
            ("Long, with metadata", row(.expenseReport, notes: long)),
            ("Same as the title", byID[Fixtures.SampleTask.printPhotos.id(language)].map { row in
                var row = row
                row.task.notes = row.task.title
                return row
            }),
            ("No notes", row(.returnContract, notes: nil)),
        ]
        return entries.compactMap { caption, row in row.map { (caption: caption, row: $0) } }
    }

    /// The same tasks in the lists that name a day or a project
    /// (``TaskRowContext``), each with a caption naming the list.
    static func contextRows(_ language: FixtureLanguage) -> [(caption: String, row: Row, context: TaskRowContext)] {
        let today = CalendarDay(now, in: calendar)
        let byID = Dictionary(uniqueKeysWithValues: Gallery.rows(language).map { ($0.task.id, $0) })
        func row(_ key: Fixtures.SampleTask) -> Row? { byID[key.id(language)] }
        let work = Fixtures.SampleProject.work.id(language)
        let entries: [(String, Row?, TaskRowContext)] = [
            ("Today", row(.longTitle), .today),  // "18:00" only
            ("Today", row(.tokyoCall), .today),  // "22:00 · 06:00 in Tokyo"
            ("Today", row(.waterPlants), .today),  // all-day today: no date
            ("Today", row(.expenseReport), .today),  // overdue still in words
            ("Project", row(.expenseReport), .project(work)),  // no project
            ("Upcoming", row(.prepareSlides), .upcoming(today.adding(days: 1))),  // no date
            ("Today", row(.returnContract), .today),  // still "Deadline today"
            ("Upcoming", row(.printPhotos), .upcoming(today.adding(days: 4))),  // "Deadline" only
        ]
        return entries.compactMap { caption, row, context in
            row.map { (caption: caption, row: $0, context: context) }
        }
    }

    /// Tasks planned by a time sector (issue #188), each with a caption naming the sector
    /// and the list: every naming rule of ``SectorPresentation``, a dated task (its date
    /// wins), and Upcoming's planned groups (a heading that names the sector leaves it
    /// out). The three sectored fixture tasks, with other sectors set on them; today is
    /// Wednesday 11 March 2026, ISO week 11.
    static func sectorRows(_ language: FixtureLanguage) -> [(caption: String, row: Row, context: TaskRowContext)] {
        func row(_ key: Fixtures.SampleTask, _ sector: String, due: Due? = nil) -> Row? {
            guard var task = Gallery.task(key, language) else { return nil }
            task.sector = TimeSector(wireValue: sector)
            if let due { task.due = due }
            return Row(task: task)
        }
        let today = CalendarDay(now, in: calendar)
        let entries: [(String, Row?, TaskRowContext)] = [
            ("2026-W11", row(.clearGarage, "2026-W11"), .standard),  // "This week"
            ("2026-W12", row(.clearGarage, "2026-W12"), .standard),  // "Next week"
            ("2026-W13", row(.clearGarage, "2026-W13"), .standard),  // "Week 13"
            ("2027-W02", row(.clearGarage, "2027-W02"), .standard),  // "Week 2, 2027"
            ("2026-W10", row(.clearGarage, "2026-W10"), .standard),  // "From week 10", quiet
            ("2026-03", row(.chooseWallpaper, "2026-03"), .standard),  // "This month"
            ("2026-06", row(.chooseWallpaper, "2026-06"), .standard),  // "June"
            ("2026-Q2", row(.chooseWallpaper, "2026-Q2"), .standard),  // "Next quarter"
            ("2027-Q1", row(.chooseWallpaper, "2027-Q1"), .standard),  // "Q1 2027"
            ("2025-Q4", row(.taxReturn, "2025-Q4"), .standard),  // "From Q4 2025", deadline
            ("2026-W11 + due", row(.clearGarage, "2026-W11", due: .allDay(today.adding(days: 2))), .standard),
            ("Upcoming · This week", row(.clearGarage, "2026-W11"), .planned(.thisWeek)),  // no sector
            ("Upcoming · This month", row(.clearGarage, "2026-W13"), .planned(.thisMonth)),  // "Week 13"
            ("Upcoming · Carried over", row(.taxReturn, "2025-Q4"), .planned(.carriedOver)),  // "From Q4 2025"
        ]
        return entries.compactMap { caption, row, context in
            row.map { (caption: caption, row: $0, context: context) }
        }
    }

    /// Due dates covering every text rule of ``DuePresentation``.
    static func dues() -> [(due: Due, isCompleted: Bool)] {
        let today = CalendarDay(now, in: calendar)
        let tokyo = TimeZone(identifier: "Asia/Tokyo") ?? TimeZone(secondsFromGMT: 9 * 3_600)!
        return [
            (.allDay(today), false),
            (.floating(today, hour: 18), false),
            (.allDay(today.adding(days: 1)), false),
            (.floating(today.adding(days: 1), hour: 9, minute: 30), false),
            (.allDay(today.adding(days: 3)), false),
            (.allDay(today.adding(days: 40)), false),
            (.allDay(today.adding(days: 300)), false),
            (.zoned(today.adding(days: 1), hour: 6, timeZone: tokyo), false),
            (.allDay(today.adding(days: -1)), false),
            (.floating(today.adding(days: -3), hour: 9), false),
            (.allDay(today.adding(days: -1)), true),
        ]
    }

    /// Every ``SyncState`` shape.
    static let syncStates: [SyncState] = [
        .synced, .notSynced, .savedOnWatch, .sentToPhone,
        .failed(.offline), .failed(.server(statusCode: 503)),
        .rejected(reason: "forbidden"), .rejected(reason: "invalid"), .rejected(reason: "unknown-code"),
    ]

    /// Every ``AppError`` case. The Ray ID is invented.
    static let errors: [AppError] = [
        .offline,
        .tunnelUnavailable(cfRay: "0123456789abcdef"),
        .timeout(),
        .accessGate,
        .accessExpired,
        .accessDenied(cfRay: "0123456789abcdef"),
        .challenge(cfRay: "0123456789abcdef"),
        .unauthorized,
        .expired,
        .insufficientScope,
        .rateLimited(retryAfter: 30),
        .server(statusCode: 500),
        .contract(serverVersion: "1.15.0", minimumVersion: "1.16.0"),
        .contract(),
    ]

    /// The banners with the most content: two actions, details, a long note.
    static let representativeErrors: [AppError] = [
        .accessGate,
        .challenge(cfRay: "0123456789abcdef"),
        .contract(serverVersion: "1.15.0", minimumVersion: "1.16.0"),
    ]
}

extension View {
    /// Fixed calendar, time zone and locale for gallery content.
    func galleryContext(_ language: FixtureLanguage) -> some View {
        self
            .environment(\.calendar, Gallery.calendar)
            .environment(\.timeZone, Gallery.calendar.timeZone)
            .environment(\.locale, Gallery.locale(language))
    }
}

struct TaskRowGallery: View {
    var language: FixtureLanguage = .english

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(Gallery.rows(language).enumerated()), id: \.offset) { _, row in
                TaskRow(
                    task: row.task, projectName: row.projectName, projectColor: row.projectColor,
                    labelNames: row.labelNames, now: Gallery.now,
                    onToggleCompletion: {}, onRetrySync: {})
                    .padding(.vertical, 6)
                Divider()
            }
        }
        .galleryContext(language)
    }
}

/// Rows in Today, a project and an Upcoming day: each leaves out what its list says.
struct TaskRowContextGallery: View {
    var language: FixtureLanguage = .english

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(Gallery.contextRows(language).enumerated()), id: \.offset) { _, entry in
                Text(verbatim: entry.caption)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .padding(.top, 8)
                TaskRow(
                    task: entry.row.task, projectName: entry.row.projectName,
                    projectColor: entry.row.projectColor, labelNames: entry.row.labelNames,
                    context: entry.context, now: Gallery.now,
                    onToggleCompletion: {}, onRetrySync: {})
                    .padding(.bottom, 6)
                Divider()
            }
        }
        .galleryContext(language)
    }
}

/// Rows with a notes preview under the title (``Gallery/notesRows(_:)``).
struct TaskRowNotesGallery: View {
    var language: FixtureLanguage = .english

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(Gallery.notesRows(language).enumerated()), id: \.offset) { _, entry in
                Text(verbatim: entry.caption)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .padding(.top, 8)
                TaskRow(
                    task: entry.row.task, projectName: entry.row.projectName,
                    projectColor: entry.row.projectColor, labelNames: entry.row.labelNames,
                    now: Gallery.now, onToggleCompletion: {}, onRetrySync: {})
                    .padding(.bottom, 6)
                Divider()
            }
        }
        .galleryContext(language)
    }
}

/// Rows of tasks with an end-to-end encrypted title (``TaskTitlePresentation``): a lock
/// and "Encrypted title" where the title would be, open and completed, never the stored
/// value. The value is made up.
struct TaskRowEncryptedGallery: View {
    var language: FixtureLanguage = .english

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(Gallery.notesRows(language).prefix(2).enumerated()), id: \.offset) { index, entry in
                TaskRow(
                    task: Self.encrypted(entry.row.task, isCompleted: index == 1),
                    projectName: entry.row.projectName, projectColor: entry.row.projectColor,
                    labelNames: entry.row.labelNames, now: Gallery.now, onToggleCompletion: {}, onRetrySync: {})
                    .padding(.vertical, 6)
                Divider()
            }
        }
        .galleryContext(language)
    }

    private static func encrypted(_ task: TaskItem, isCompleted: Bool) -> TaskItem {
        var task = task
        task.title = "enc:v1:bm9uY2U:Y2lwaGVydGV4dA"
        task.notes = nil
        if isCompleted { task.completedAt = Gallery.now }
        return task
    }
}

/// A task's notes formatted for reading (``FormattedNotes``, issue #391): every element,
/// then the placeholders of an end-to-end encrypted title and note (issue #401).
struct FormattedNotesGallery: View {
    var language: FixtureLanguage = .english

    static func notes(_ language: FixtureLanguage) -> String {
        switch language {
        case .english:
            """
            # Weekend trip

            Pack **today**, *not* tomorrow. ~~Rain gear~~ is `optional`.
            Tickets: [the booking page](https://example.com/booking)

            ## To bring

            - Passport
              - A copy of it
            - [x] Charger
            - [ ] Sunscreen, the large bottle from the cupboard in the hall

            1. Water the plants
            2. Lock the door

            > Don't forget the keys

            ```
            door code: 0000
            ```

            ---

            ### Later

            Write to <mailto:team@example.com>
            """
        case .german:
            """
            # Wochenendausflug

            **Heute** packen, *nicht* morgen. ~~Regenkleidung~~ ist `optional`.
            Tickets: [die Buchungsseite](https://example.com/booking)

            ## Mitnehmen

            - Reisepass
              - Eine Kopie davon
            - [x] Ladegerät
            - [ ] Sonnencreme, die große Flasche aus dem Schrank im Flur

            1. Pflanzen gießen
            2. Tür abschließen

            > Schlüssel nicht vergessen

            ```
            Türcode: 0000
            ```

            ---

            ### Später

            Schreib an <mailto:team@example.com>
            """
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            FormattedNotes(NotesMarkdown(Self.notes(language)))
                .foregroundStyle(.secondaryText)
            Divider()
            EncryptedValueLabel(.title)
                .font(.title3.weight(.semibold))
            EncryptedValueLabel(.notes)
        }
        .galleryContext(language)
    }
}

/// Rows planned by a time sector (``Gallery/sectorRows(_:)``): the sector in the due
/// date's place, carried over in the same quiet colour, left out under a planned group
/// that names it.
struct TimeSectorRowGallery: View {
    var language: FixtureLanguage = .english

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(Gallery.sectorRows(language).enumerated()), id: \.offset) { _, entry in
                Text(verbatim: entry.caption)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .padding(.top, 8)
                TaskRow(
                    task: entry.row.task, projectName: entry.row.projectName,
                    projectColor: entry.row.projectColor, labelNames: entry.row.labelNames,
                    context: entry.context, now: Gallery.now,
                    onToggleCompletion: {}, onRetrySync: {})
                    .padding(.bottom, 6)
                Divider()
            }
        }
        // Monday weeks, whatever the locale's first weekday (en_US: Sunday).
        .environment(\.accountFirstWeekday, 2)
        .galleryContext(language)
    }
}

/// Chips (issue #318): set ones in the accent, priority 1 and 2 and a label colour, with
/// their ×; unset ones; and one whose words wrap. One per line, as a wrapping layout puts
/// them at the largest text size. The words are made up.
struct ChipGallery: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            chip("Wed 18:00", symbol: "calendar", tint: .accentColor, clears: true)
            chip("Priority 1", symbol: "flag.fill", tint: .red, clears: true)
            chip(
                "Priority 2", symbol: "flag.fill", tint: PriorityTint.color(.orange, colorScheme: colorScheme),
                clears: true)
            chip("Errands", symbol: "tag", tint: .teal, clears: true)
            chip("Repeat", symbol: "repeat", tint: nil, clears: false)
            chip("Add", symbol: "plus", tint: nil, clears: false)
            chip("When I leave the library on the corner", symbol: "bell", tint: .purple, clears: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func chip(_ title: String, symbol: String, tint: Color?, clears: Bool) -> some View {
        Chip(tint: tint, clear: clears ? ChipClear(label: Text(verbatim: "Remove"), identifier: "clear") {} : nil) {
            Button {
            } label: {
                ChipLabel(title: Text(verbatim: title), symbol: symbol, symbolStyle: tint ?? .secondary)
            }
            .buttonStyle(.plain)
        }
    }
}

struct CompletionButtonGallery: View {
    var language: FixtureLanguage = .english

    var body: some View {
        HStack(spacing: 16) {
            CompletionButton(isCompleted: false) {}
                .border(.quaternary)
            CompletionButton(isCompleted: true) {}
                .border(.quaternary)
        }
        .galleryContext(language)
    }
}

struct DueLabelGallery: View {
    var language: FixtureLanguage = .english

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(Gallery.dues().enumerated()), id: \.offset) { _, item in
                DueLabel(due: item.due, now: Gallery.now, isCompleted: item.isCompleted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .galleryContext(language)
    }
}

struct SyncStatusBadgeGallery: View {
    var language: FixtureLanguage = .english

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(Gallery.syncStates.enumerated()), id: \.offset) { _, state in
                SyncStatusBadge(state: state, onRetry: {})
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .galleryContext(language)
    }
}

struct EmptyStateGallery: View {
    var kind: EmptyStateKind
    var language: FixtureLanguage = .english

    var body: some View {
        EmptyState(kind, onAddTask: {})
            .galleryContext(language)
    }
}

/// One placeholder row of each shape, as a list shows them on first load.
struct TaskRowPlaceholderGallery: View {
    var language: FixtureLanguage = .english

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<TaskRowPlaceholder.shapeCount, id: \.self) { index in
                TaskRowPlaceholder(index)
                    .padding(.vertical, 6)
                Divider()
            }
        }
        .galleryContext(language)
    }
}

struct ErrorBannerGallery: View {
    var errors: [AppError] = Gallery.representativeErrors
    var language: FixtureLanguage = .english

    var body: some View {
        VStack(spacing: 12) {
            ForEach(Array(errors.enumerated()), id: \.offset) { _, error in
                ErrorBanner(error) { _ in }
            }
        }
        .galleryContext(language)
    }
}

/// Every ``StorageNotice`` in the error banner.
struct StorageNoticeGallery: View {
    var language: FixtureLanguage = .english

    var body: some View {
        VStack(spacing: 12) {
            ForEach(StorageNotice.allCases, id: \.self) { notice in
                ErrorBanner(notice) { _ in }
            }
        }
        .galleryContext(language)
    }
}

struct QuickAddFieldGallery: View {
    var language: FixtureLanguage = .english

    var body: some View {
        VStack(spacing: 12) {
            QuickAddField(text: .constant("")) { _ in }
            QuickAddField(text: .constant(language == .german ? "Milch kaufen" : "Buy milk")) { _ in }
        }
        .galleryContext(language)
    }
}

#if !os(watchOS)
/// A task's comment thread (issue #159): the sample comments of the expense report, a
/// comment of this device still on its way, a guest's reply and an encrypted comment.
struct CommentThreadGallery: View {
    var language: FixtureLanguage = .english

    var body: some View {
        let comments = Fixtures.sampleComments(language, now: Gallery.now, calendar: Gallery.calendar)
        let task = comments.first?.taskID ?? "task"
        let extra = [
            TaskComment(
                id: "gallery-sending", taskID: task, authorID: Fixtures.sampleAccountID,
                body: language == .german ? "Belege sind *hochgeladen*." : "Receipts are *uploaded*.",
                createdAt: Gallery.now),
            TaskComment(
                id: "gallery-guest", taskID: task, authorID: Fixtures.sampleAccountID, parentID: "gallery-sending",
                body: language == .german ? "Danke!" : "Thanks!", createdAt: Gallery.now,
                guestName: language == .german ? "Beispielgast" : "Sample guest"),
            TaskComment(
                id: "gallery-encrypted", taskID: task, authorID: Fixtures.sampleTeammateID, body: "enc:v1:Ym9keQ",
                createdAt: Gallery.now),
        ]
        let sending = CommentThreadText(locale: Gallery.locale(language)).sending
        VStack(alignment: .leading, spacing: 12) {
            ForEach(CommentThreads.order(comments + extra)) { thread in
                ForEach(Array(thread.comments.enumerated()), id: \.element.id) { index, comment in
                    CommentRow(
                        comment, isReply: index > 0, accountID: Fixtures.sampleAccountID, now: Gallery.now,
                        status: comment.id == "gallery-sending" ? sending : nil)
                }
                Divider()
            }
        }
        .galleryContext(language)
    }
}

/// The field for a new comment (issue #159): empty, with text, too long, with a notice,
/// and unavailable.
struct CommentComposerGallery: View {
    var language: FixtureLanguage = .english

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let strings = CommentThreadText(locale: Gallery.locale(language))
        VStack(alignment: .leading, spacing: 16) {
            CommentComposer(text: .constant(""), canSend: false) {}
            CommentComposer(
                text: .constant(language == .german ? "Bin dran." : "On it."), canSend: true) {}
            // A text over the limit (64 KB). Not at the accessibility sizes: there the snapshot
            // tests' offscreen renderer drew the field blank (first recording, issue #159). The
            // message under it is the same footnote as the notice below.
            if !dynamicTypeSize.isAccessibilitySize {
                CommentComposer(
                    text: .constant(String(repeating: "a", count: CommentText.maximumBytes)), canSend: false) {}
            }
            CommentComposer(
                text: .constant(language == .german ? "Bitte prüfen" : "Please check"), canSend: true,
                notice: strings.refused) {}
            CommentComposer(
                text: .constant(""), canSend: false,
                unavailable: CommentThreadText.unavailableReason(
                    task: TaskItem(id: "gallery", title: "enc:v1:dGl0bGU", createdAt: Gallery.now),
                    accountID: Fixtures.sampleAccountID,
                    locale: Gallery.locale(language))) {}
        }
        .galleryContext(language)
    }
}
#endif

// MARK: - Previews

#Preview("TaskRow · matrix") {
    PreviewMatrix(width: Gallery.width) { TaskRowGallery() }
}

#Preview("TaskRow · Differentiate Without Color") {
    PreviewMatrix(PreviewVariant.withoutColor, width: Gallery.width) { TaskRowGallery() }
}

#Preview("TaskRow · contexts") {
    PreviewMatrix([.standard], width: Gallery.width) { TaskRowContextGallery() }
}

#Preview("TaskRow · notes preview") {
    PreviewMatrix(width: Gallery.width) { TaskRowNotesGallery() }
}

#Preview("TaskRow · time sectors") {
    PreviewMatrix([.standard], width: Gallery.width) { TimeSectorRowGallery() }
}

#Preview("TaskRow · time sectors · German · extremes") {
    PreviewMatrix(PreviewVariant.extremes, width: Gallery.width) { TimeSectorRowGallery(language: .german) }
}

#Preview("TaskRow · German · extremes") {
    PreviewMatrix(PreviewVariant.extremes, width: Gallery.width) { TaskRowGallery(language: .german) }
}

#Preview("TaskRow · in a List") {
    List {
        ForEach(Array(Gallery.rows(.english).enumerated()), id: \.offset) { _, row in
            TaskRow(task: row.task, projectName: row.projectName, projectColor: row.projectColor,
                    labelNames: row.labelNames, now: Gallery.now,
                    onToggleCompletion: {}, onRetrySync: {})
        }
    }
    .galleryContext(.english)
}

#Preview("Chip · matrix") {
    PreviewMatrix { ChipGallery() }
}

#Preview("CompletionButton · matrix") {
    PreviewMatrix { CompletionButtonGallery() }
}

#Preview("DueLabel · matrix") {
    PreviewMatrix(width: Gallery.width) { DueLabelGallery() }
}

#Preview("DueLabel · German") {
    PreviewMatrix([.standard], width: Gallery.width) { DueLabelGallery(language: .german) }
}

#Preview("SyncStatusBadge · matrix") {
    PreviewMatrix(width: Gallery.width) { SyncStatusBadgeGallery() }
}

#Preview("EmptyState · Today · matrix") {
    PreviewMatrix(width: Gallery.width) { EmptyStateGallery(kind: .today) }
}

#Preview("EmptyState · Inbox · matrix") {
    PreviewMatrix(width: Gallery.width) { EmptyStateGallery(kind: .inbox) }
}

#Preview("EmptyState · German · extremes") {
    PreviewMatrix([.standard] + PreviewVariant.extremes, width: Gallery.width) {
        EmptyStateGallery(kind: .today, language: .german)
    }
}

#Preview("TaskRowPlaceholder · matrix") {
    PreviewMatrix(width: Gallery.width) { TaskRowPlaceholderGallery() }
}

#Preview("TaskRowPlaceholder · in a List") {
    List {
        ForEach(0..<6, id: \.self) { index in
            TaskRowPlaceholder(index)
        }
    }
    .galleryContext(.english)
}

#Preview("ErrorBanner · matrix") {
    PreviewMatrix(width: Gallery.width) { ErrorBannerGallery() }
}

#Preview("ErrorBanner · every error") {
    PreviewMatrix([.standard], width: Gallery.width) { ErrorBannerGallery(errors: Gallery.errors) }
}

#Preview("ErrorBanner · every error · German") {
    PreviewMatrix([.standard], width: Gallery.width) {
        ErrorBannerGallery(errors: Gallery.errors, language: .german)
    }
}

#Preview("ErrorBanner · storage notices") {
    PreviewMatrix([.standard], width: Gallery.width) { StorageNoticeGallery() }
}

#Preview("ErrorBanner · storage notices · German") {
    PreviewMatrix([.standard], width: Gallery.width) { StorageNoticeGallery(language: .german) }
}

#Preview("QuickAddField · matrix") {
    PreviewMatrix(width: Gallery.width) { QuickAddFieldGallery() }
}

#if !os(watchOS)
#Preview("Comment thread · matrix") {
    PreviewMatrix(width: Gallery.width) { CommentThreadGallery() }
}

#Preview("Comment composer · matrix") {
    PreviewMatrix(width: Gallery.width) { CommentComposerGallery() }
}
#endif
#endif
