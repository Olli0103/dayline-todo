import Foundation
import GRDB
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
@testable import OpenTodoPersistence
import OpenTodoSync
import OpenTodoWatchBridge
import Synchronization
import Testing
@testable import OpenTodoRepository

/// A small correctness run in the normal suite. DAYLINE_LARGE_ACCOUNT=1 uses the
/// audit workload and reports elapsed times without imposing machine-specific limits.
struct LargeAccountPerformanceTests {
    private let large = ProcessInfo.processInfo.environment["DAYLINE_LARGE_ACCOUNT"] == "1"

    @Test(.timeLimit(.minutes(10)))
    func largeAccountReadsAndSync() async throws {
        let taskCount = large ? 5_000 : 100
        let projectCount = large ? 200 : 10
        let labelCount = large ? 50 : 5
        let h = try await Harness()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dayline-perf-" + UUID().uuidString)
        let keepDatabase = large && ProcessInfo.processInfo.environment["DAYLINE_KEEP_SYNTHETIC_DB"] == "1"
        defer {
            if keepDatabase {
                print("PERF fixture directory: \(folder.path)")
            } else {
                try? FileManager.default.removeItem(at: folder)
            }
        }
        let store = try LiveRepository.openStore(at: folder.appendingPathComponent("audit.sqlite"))
        let repo = LiveRepository(
            store: store, client: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: .init(autoSync: false), dayChanges: .never)
        let fixture = Fixtures.largeTaskList(count: taskCount)
        let projects = (0..<projectCount).map { ProjectID("project-\($0)") }
        let labels = (0..<labelCount).map { LabelID("label-\($0)") }
        for id in projects { h.server.write("project", id.rawValue, "name", .string(id.rawValue), ts: 1) }
        for id in labels { h.server.write("label", id.rawValue, "name", .string(id.rawValue), ts: 1) }
        let note = String(repeating: "synthetic note. ", count: 256)
        var expectedProject = 0
        for (index, var task) in fixture.tasks.enumerated() {
            task.projectID = index < taskCount / 2 ? projects[0] : projects[1 + index % (projectCount - 1)]
            task.labelIDs = [labels[index % labelCount]]
            if index.isMultiple(of: 10) { task.notes = note }
            if index < 32 {
                task.completedAt = nil
                if index > 0 { task.parentID = fixture.tasks[index - 1].id }
            }
            if task.projectID == projects[0], task.completedAt == nil { expectedProject += 1 }
            h.server.seed(task)
        }
        let initialOps = h.server.appliedOpCount
        await timed("first sync") { await repo.refresh() }
        #expect(try await store.syncCheckpoint().cursor == Int64(initialOps))
        #expect(try await store.projectsSnapshot().count == projectCount)
        #expect(try await store.labelsSnapshot().count == labelCount)
        if large { print("PERF first sync: \(initialOps) ops, \(h.server.syncCalls.count) pages") }
        let reopened = try await timed("open current schema") {
            try LiveRepository.openStore(at: folder.appendingPathComponent("audit.sqlite"))
        }
        #expect(try await reopened.syncCheckpoint().cursor == Int64(initialOps))
        let edited = fixture.tasks[1].id
        for index in 1...3 {
            let title = "Synthetic change \(index)"
            h.server.write(edited, "title", .string(title), ts: Int64(index + 1))
            await timed("one-field sync") { await repo.refresh() }
            #expect(try await store.task(edited)?.title == title)
        }

        try await measureReads(
            store, project: projects[0], expectedProject: expectedProject, expectedMatches: taskCount / 10)
        _ = try await measureStreams(
            repo, store: store, project: projects[0], edited: edited,
            expectedProject: expectedProject, expectedMatches: taskCount / 10, projected: false)
        let today = try await measureStreams(
            repo, store: store, project: projects[0], edited: edited,
            expectedProject: expectedProject, expectedMatches: taskCount / 10, projected: true)
        try measureWatch(today)
        try await quietSyncDoesNotReplan(repo, store: store, server: h.server)
        if large {
            try await measureBackgroundReads(repo)
            try await measureWindows(store, harness: h, taskID: try #require(today.all.first?.id))
            try await measureSyncAccessPaths(repo, store: store, h: h, fixture: fixture.tasks, commonLabel: labels[1])
        }
    }

    private func measureSyncAccessPaths(
        _ repo: LiveRepository, store: SQLiteLocalStore, h: Harness, fixture: [TaskItem], commonLabel: LabelID
    ) async throws {
        let rareID = LabelID("synthetic-rare")
        let first = fixture[0].id
        h.server.write("label", rareID.rawValue, "name", .string("Synthetic rare"), ts: 1)
        h.server.write(first, "labels", .array([.string(rareID.rawValue)]), ts: 10)
        await repo.refresh()
        for _ in 1...5 {
            let rows = try await timed("rare label") { try await store.labelTasksSnapshot(rareID) }
            let common = try await timed("common label") { try await store.labelTasksSnapshot(commonLabel) }
            #expect(rows.map(\.id) == [first])
            #expect(!common.isEmpty)
        }

        for (index, task) in fixture.enumerated() where index.isMultiple(of: 10) {
            h.server.write(task.id, "priority", .number(task.priority == 2 ? 3 : 2), ts: 20)
        }
        await timed("priority pull on long notes") { await repo.refresh() }
        #expect(try await store.searchSnapshot("synthetic note").count == fixture.count / 10)

        let date = CalendarDay(year: 2026, month: 3, day: 11)
        let root = TaskID("synthetic-series")
        h.server.seedSeries(
            TaskItem(id: root, title: "Synthetic series", due: .allDay(date), createdAt: h.clock.now),
            next: [date.adding(days: 7)])
        let recordID = TaskID.occurrenceRecord(of: root, on: date)
        h.server.seed(TaskItem(id: recordID, title: "Synthetic record", due: .allDay(date), createdAt: h.clock.now))
        h.server.write(recordID, "series_id", .string(root.rawValue), ts: 1)
        h.server.write(recordID, "occurrence_date", .string(date.description), ts: 1)
        await timed("sparse series pull and repair") { await repo.refresh() }
        #expect(try await store.task(root)?.due?.date == date.adding(days: 7))
        await repo.flush()

        // One true exception and a history of unrelated dates on the same lineage.
        for offset in 1...32 {
            let historical = date.adding(days: -offset)
            let id = TaskID.occurrenceRecord(of: root, on: historical)
            h.server.seed(TaskItem(id: id, title: "Synthetic record", due: .allDay(historical), createdAt: h.clock.now))
            h.server.write(id, "series_id", .string(root.rawValue), ts: 1)
        }
        for offset in 1...12 {
            let id = TaskID("synthetic-piece-\(offset)")
            let start = date.adding(days: offset - 1)
            h.server.seedSeries(
                TaskItem(id: id, title: "Synthetic split", due: .allDay(start), createdAt: h.clock.now),
                next: [start.adding(days: 30)])
            h.server.write(id, "split_from", .object(["series": .string(root.rawValue), "date": .string(start.description)]), ts: 1)
        }
        await timed("split series pull and repair") { await repo.refresh() }
        #expect(try await store.task("synthetic-piece-1")?.due?.date == date.adding(days: 30))
        await repo.flush()

        let count = fixture.count
        let ops = (0..<2).flatMap { round in
            (0..<count).map { index in
                LocalOp(entity: .task(fixture[index].id), field: "priority", value: JSONCoding.encode(round + 1))
            }
        }
        let now = h.clock.now
        try await store.write { tx in _ = try tx.enqueue(ops, commandID: nil, now: now) }
        let calls = h.server.syncCalls.count
        await timed("offline outbox flush") { await repo.flush() }
        #expect(try await store.pendingOps(.all, limit: 1).isEmpty)
        let uploads = h.server.syncCalls.dropFirst(calls).filter { !$0.ops.isEmpty }
        #expect(uploads.count > 1)
        #expect(uploads.reduce(0) { $0 + $1.ops.count } == ops.count)
        print("PERF offline outbox: \(ops.count) operations in \(uploads.count) uploads")
    }

    private func measureReads(
        _ store: SQLiteLocalStore, project: ProjectID, expectedProject: Int, expectedMatches: Int
    ) async throws {
        let now = Fixtures.referenceDate
        let calendar = Fixtures.referenceCalendar
        for _ in 0..<(large ? 5 : 1) {
            let today = try await timed("Today") { try await store.todaySnapshot(now: now, calendar: calendar) }
            let upcoming = try await timed("Upcoming") {
                try await store.upcomingSnapshot(now: now, calendar: calendar)
            }
            let groups = try await timed("project") { try await store.groupedProjectSnapshot(project) }
            let matches = try await timed("search") { try await store.searchSnapshot("synthetic note") }
            let projectRows = groups.reduce(0) { $0 + $1.tasks.count }
            let futureRows = upcoming.reduce(0) { $0 + $1.tasks.count }
            #expect(today.count > 0 && futureRows > 0)
            #expect(projectRows == expectedProject)
            #expect(matches.count == expectedMatches)
            if large {
                print(
                    "PERF rows: \(today.count) Today, \(futureRows) Upcoming, \(projectRows) project, \(matches.count) search"
                )
            }
        }
    }

    private func measureStreams(
        _ repo: LiveRepository, store: SQLiteLocalStore, project: ProjectID, edited: TaskID,
        expectedProject: Int, expectedMatches: Int, projected: Bool
    ) async throws -> TodayBuckets {
        let mode = projected ? "projected" : "full"
        let today = try #require(
            await timed("\(mode) Today stream first") {
                await firstValue(from: projected ? repo.todayRows() : repo.today())
            })
        let future = await timed("\(mode) Upcoming stream first") {
            await firstValue(from: projected ? repo.upcomingRows() : repo.upcoming())
        }
        let search = await timed("\(mode) search stream first") {
            await firstValue(from: projected ? repo.searchRows("synthetic note") : repo.search("synthetic note"))
        }
        #expect(future?.isEmpty == false)
        #expect(search?.count == expectedMatches)
        let projectStart = ContinuousClock.now
        let projectStream = projected ? repo.groupedProjectRows(project) : repo.groupedProject(project)
        var iterator = projectStream.makeAsyncIterator()
        let first = await iterator.next()
        if large { print("PERF \(mode) project stream first: \(projectStart.duration(to: .now))") }
        #expect(first?.first?.tasks.count == expectedProject)
        var changed = try #require(try await store.task(edited))
        changed.title = "Observed in \(mode) stream"
        let updated = changed
        let next = try await timed("\(mode) write to project stream delivery") {
            try await store.write { try $0.upsertTask(updated) }
            return await iterator.next()
        }
        #expect(next?.first?.tasks.contains { $0.id == edited && $0.title == updated.title } == true)
        return today
    }

    private func measureWatch(_ today: TodayBuckets) throws {
        let snapshot = TodaySnapshot(
            generatedAt: Fixtures.referenceDate, buckets: today, dayStartMinutes: 0, accountKey: "fixture")
        let envelope = try WatchEnvelope.snapshot(snapshot)
        let bytes = try PropertyListSerialization.data(
            fromPropertyList: envelope.dictionary, format: .binary, options: 0)
        #expect(snapshot.items.count == min(today.count, TodaySnapshot.maximumItemCount))
        if large {
            var longTitles = snapshot
            for index in longTitles.items.indices {
                longTitles.items[index].title = String(repeating: "a", count: 2_000)
            }
            let longEnvelope = try WatchEnvelope.snapshot(longTitles)
            let longBytes = try PropertyListSerialization.data(
                fromPropertyList: longEnvelope.dictionary, format: .binary, options: 0)
            print("PERF Watch long titles: \(longBytes.count) binary plist bytes")
        }
        if large {
            print(
                "PERF Watch: \(snapshot.items.count) rows, \(envelope.body.count) JSON bytes, \(bytes.count) binary plist bytes"
            )
        }
    }

    private func quietSyncDoesNotReplan(
        _ repo: LiveRepository, store: SQLiteLocalStore, server: FakeServer
    ) async throws {
        let cursor = try await store.syncCheckpoint().cursor
        let revision = store.reminderRevision
        let cases: [(String, SyncTrigger, Int)] = [
            ("periodic", .periodic, 1),
            ("current live hint", .pushHint(cursor: cursor), 0),
            ("live reconnect", .pushHint(cursor: nil), 1),
            ("network recovery", .networkAvailable, 1),
        ]
        for (name, trigger, calls) in cases {
            let previous = server.syncCalls.count
            await repo.syncEngine.trigger(trigger)
            await repo.syncEngine.waitUntilIdle()
            let actual = server.syncCalls.count - previous
            #expect(actual == calls)
            #expect(store.reminderRevision == revision)
            if large { print("PERF quiet \(name): \(actual) exchanges, 0 reminder revisions") }
        }
        let previous = server.syncCalls.count
        server.update { $0.dropSyncResponses = 1 }
        let report = await repo.syncEngine.sync()
        #expect(report.outcome == .completed)
        #expect(report.opsPulled == 0)
        let actual = server.syncCalls.count - previous
        #expect(actual == 2)
        #expect(store.reminderRevision == revision)
        if large { print("PERF quiet transport retry: \(actual) exchanges, 0 reminder revisions") }
    }

    private func measureBackgroundReads(_ repo: LiveRepository) async throws {
        let reminderSnapshot = try await timed("reminder snapshot") {
            try await RepositoryReminderSource(repository: repo).reminderSnapshot()
        }
        #expect(reminderSnapshot.reminders.isEmpty)
        let catalog = try #require(
            await timed("Spotlight catalog first") {
                await firstValue(from: OpenTaskCatalog.items(of: repo), timeout: .seconds(60))
            })
        #expect(reminderSnapshot == ReminderSnapshot())
        #expect(catalog.count == 4_618)
        print("PERF reminder tasks: \(reminderSnapshot.tasks.count), Spotlight tasks: \(catalog.count)")

        let listCatalog = try #require(
            await timed("Spotlight list-backed catalog control first") {
                await firstValue(from: OpenTaskCatalog.snapshots(of: repo), timeout: .seconds(60))
            })
        #expect(listCatalog.tasks.count == 4_618)
    }

    @MainActor
    private func measureWindows(_ store: SQLiteLocalStore, harness: Harness, taskID: TaskID) async throws {
        for windowCount in [1, 2] {
            let days = ManualDayChanges()
            let repo = LiveRepository(
                store: store, client: harness.client, clock: harness.clock.clock,
                calendar: Fixtures.referenceCalendar, options: .init(autoSync: false), dayChanges: days.signal)
            let windows = (0..<windowCount).map { _ in TaskLists(repository: repo) }
            let start = ContinuousClock.now
            let runners = windows.map { window in Task { await window.run() } }
            defer { for runner in runners { runner.cancel() } }
            // The launch's first usable list (issue #414): Today's rows alone.
            try await waitForWindows { windows.allSatisfy { $0.today.hasLoaded } }
            print("PERF \(windowCount) window(s) Today first: \(start.duration(to: .now))")
            try await waitForWindows {
                windows.allSatisfy { $0.today.hasLoaded && $0.upcoming.hasLoaded && $0.counts.counts.today > 0 }
            }
            print(
                "PERF \(windowCount) window(s) first: \(start.duration(to: .now)), \(days.subscriberCount) dated sources"
            )

            let before = windows.map { $0.today.tasks }
            // Refresh with no new server operations while the lists are observed.
            await repo.refresh()
            try await Task.sleep(for: .milliseconds(150))
            #expect(windows.map { $0.today.tasks } == before)

            var changed = try #require(try await store.task(taskID))
            changed.title = "Observed in \(windowCount) windows"
            let updated = changed
            let editStart = ContinuousClock.now
            try await store.write { try $0.upsertTask(updated) }
            try await waitForWindows {
                windows.allSatisfy { $0.today.tasks.contains { $0.id == taskID && $0.title == updated.title } }
            }
            print("PERF \(windowCount) window(s) title delivery: \(editStart.duration(to: .now))")
            for runner in runners { runner.cancel() }
            for runner in runners { await runner.value }
        }
    }

    @MainActor
    private func waitForWindows(_ predicate: () -> Bool) async throws {
        let end = ContinuousClock.now.advanced(by: .seconds(30))
        while !predicate() && ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(1))
        }
        try #require(predicate())
    }

    private func timed<T>(_ name: String, _ operation: () async throws -> T) async rethrows -> T {
        let start = ContinuousClock.now
        let result = try await operation()
        if large { print("PERF \(name): \(start.duration(to: .now))") }
        return result
    }

    // MARK: - The completed history and the shared observations (audit A-3, A-4, C-7, R6)

    /// The audit's completed history: 35,000 completed tasks beside 1,000 open ones and 3,000
    /// subtasks in 200 projects (a small copy in the normal suite). Every open task is the
    /// parent of three subtasks. Two windows observe the subtask rows and the completed
    /// counts, one shows Completed › All. Every statement the store runs is timed with
    /// SQLite's profile trace, one commit at a time, for five kinds of commit: a parent's
    /// title and its completion, the title of a completed task without subtasks, and a
    /// subtask's title and its completion. The observations' queries run on the writer
    /// before the commit's write returns, so each commit's statements are its own. A commit
    /// that changes a subtask row also reports when both windows have it.
    @Test(.timeLimit(.minutes(10)))
    func completedHistoryPerCommit() async throws {
        let sizes =
            large
            ? (completed: 35_000, open: 1_000, subtasks: 3_000, projects: 200)
            : (completed: 600, open: 40, subtasks: 60, projects: 8)
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("dayline-history-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let profile = StatementProfile()
        var configuration = Configuration()
        configuration.prepareDatabase { db in
            db.trace(options: .profile) { event in profile.record(event) }
        }
        let pool = try DatabasePool(
            path: folder.appendingPathComponent("history.sqlite").path, configuration: configuration)
        let store = try SQLiteLocalStore(writer: pool, faultInjector: nil)
        let history = CompletedHistory(
            sizes.completed, open: sizes.open, subtasks: sizes.subtasks, projects: sizes.projects)
        try await timed("seed \(sizes.completed) completed tasks") { try await history.seed(store) }

        let h = try await Harness()
        let repo = LiveRepository(
            store: store, client: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: .init(autoSync: false), dayChanges: .never)
        // Two windows (``TaskLists`` observes both in each), and Completed › All in one.
        let subtasks = [repo.subtaskRows(), repo.subtaskRows()].map(LatestValue.init)
        let counts = [repo.completedTaskCounts(), repo.completedTaskCounts()].map(LatestValue.init)
        let page = LatestValue(repo.completed(.all, limit: CompletedList.pageSize))
        defer {
            for latest in subtasks { latest.cancel() }
            for latest in counts { latest.cancel() }
            page.cancel()
        }
        try await waitUntil {
            page.value?.totalCount == history.completedCount && subtasks.allSatisfy { $0.value != nil }
        }
        try await waitUntil { counts.allSatisfy { $0.value?.values.reduce(0, +) == history.completedInProjects } }
        #expect(subtasks.allSatisfy { $0.value?.count == history.visibleSubtaskCount })

        // Enough single commits per kind for a 95th percentile in the audit workload.
        let rounds = large ? 100 : 4
        try await measureCommits("title edit", in: store, rounds: rounds, profile: profile) { round in
            var task = history.openTask(round)
            task.title = "Synthetic title \(round)"
            return task
        }
        let before = page.value?.totalCount ?? 0
        try await measureCommits("completion", in: store, rounds: rounds, profile: profile) { round in
            var task = history.openTask(rounds + round)
            task.completedAt = Fixtures.referenceDate
            return task
        }
        try await waitUntil { page.value?.totalCount == before + rounds }
        try await measureCommits("independent title edit", in: store, rounds: rounds, profile: profile) { round in
            var task = history.completedTask(round)
            task.title = "Synthetic done title \(round)"
            return task
        }
        // Open subtasks have odd indexes. Completions take the first ones, titles later ones.
        try await measureCommits(
            "subtask title edit", in: store, rounds: rounds, profile: profile, windows: subtasks,
            shows: { task, rows in rows.contains { $0.id == task.id && $0.title == task.title } },
            { round in
                var task = history.subtask(2 * (2 * rounds + round) + 1)
                task.title = "Synthetic subtask title \(round)"
                return task
            })
        try await measureCommits(
            "subtask completion", in: store, rounds: rounds, profile: profile, windows: subtasks,
            shows: { task, rows in rows.contains { $0.id == task.id && $0.isCompleted } },
            { round in
                var task = history.subtask(2 * round + 1)
                task.completedAt = Fixtures.referenceDate
                return task
            })
        #expect(subtasks.allSatisfy { $0.value?.count == history.visibleSubtaskCount })
        try await waitUntil { page.value?.totalCount == before + 2 * rounds }

        var snapshotTime = Duration.zero
        for _ in 0..<rounds {
            let start = ContinuousClock.now
            let snapshot = try await store.completedSnapshot(.all, limit: CompletedList.pageSize)
            snapshotTime += start.duration(to: .now)
            #expect(snapshot.totalCount == before + 2 * rounds)
        }
        if large { print("PERF Completed › All snapshot: \(snapshotTime / rounds) on average") }
    }

    /// Writes `rounds` tasks one at a time and reports, per commit, the time of the
    /// subtask-row statements and of all statements, the commit as its caller waits for it
    /// (the observations' queries on the writer included) and, with `shows`, the time until
    /// every one of `windows` shows the written task. p50 and p95 are nearest-rank values of
    /// the single commits.
    private func measureCommits(
        _ name: String, in store: SQLiteLocalStore, rounds: Int, profile: StatementProfile,
        windows: [LatestValue<[TaskItem]>] = [], shows: (@Sendable (TaskItem, [TaskItem]) -> Bool)? = nil,
        _ change: (Int) -> TaskItem
    ) async throws {
        // Queued behind every observation's start on the writer: nothing of theirs is counted.
        try await store.write { _ in }
        var subtaskTimes: [Double] = []
        var statementTimes: [Double] = []
        var commitTimes: [Double] = []
        var deliveryTimes: [Double] = []
        var totals: [String: StatementProfile.Total] = [:]
        var subtaskStatements = 0
        var statements = 0
        for round in 0..<rounds {
            let task = change(round)
            profile.reset()
            let start = ContinuousClock.now
            try await store.write { try $0.upsertTask(task) }
            commitTimes.append(start.duration(to: .now).milliseconds)
            let kinds = profile.take()
            if let shows {
                for window in windows { await window.wait { shows(task, $0) } }
                deliveryTimes.append(start.duration(to: .now).milliseconds)
            }
            let subtask = kinds.filter { $0.key.hasPrefix("subtask rows") }.values
            subtaskTimes.append(subtask.reduce(0) { $0 + $1.duration } * 1_000)
            statementTimes.append(kinds.values.reduce(0) { $0 + $1.duration } * 1_000)
            subtaskStatements += subtask.reduce(0) { $0 + $1.count }
            statements += kinds.values.reduce(0) { $0 + $1.count }
            for (kind, total) in kinds {
                totals[kind, default: .init()].count += total.count
                totals[kind, default: .init()].duration += total.duration
            }
        }
        guard large else { return }
        for (kind, total) in totals.sorted(by: { $0.key < $1.key }) {
            let perCommit = total.duration / Double(rounds) * 1_000
            print(
                "PERF per \(name) commit, \(kind): \(String(format: "%.2f", perCommit)) ms in "
                    + "\(String(format: "%.2f", Double(total.count) / Double(rounds))) statements")
        }
        func percentiles(_ values: [Double]) -> String {
            let sorted = values.sorted()
            func rank(_ p: Double) -> Double { sorted[max(0, Int((Double(sorted.count) * p).rounded(.up)) - 1)] }
            return String(format: "p50 %.3f ms, p95 %.3f ms, max %.3f ms", rank(0.5), rank(0.95), sorted.last ?? 0)
        }
        print(
            "PERF \(name), \(rounds) single commits: subtask SQL \(percentiles(subtaskTimes)), "
                + String(format: "%.2f", Double(subtaskStatements) / Double(rounds)) + " subtask statements per commit")
        print(
            "PERF \(name), \(rounds) single commits: all SQL \(percentiles(statementTimes)), "
                + String(format: "%.2f", Double(statements) / Double(rounds)) + " statements per commit")
        print("PERF \(name), \(rounds) single commits: commit \(percentiles(commitTimes))")
        if !deliveryTimes.isEmpty {
            print("PERF \(name), \(rounds) single commits: both windows show it \(percentiles(deliveryTimes))")
        }
    }

    /// One Today with 500 tasks, a fifth of them assigned to someone else and hidden: the
    /// reads of one pass of the Today screen's body (``TodayModel`` and the outline rows),
    /// 1,000 times.
    @Test(.timeLimit(.minutes(5)))
    @MainActor
    func todayGroupReads() async throws {
        let count = large ? 500 : 50
        let day = CalendarDay(Fixtures.referenceDate, in: Fixtures.referenceCalendar)
        let tasks = (0..<count).map { index in
            TaskItem(
                id: TaskID("today-\(index)"), title: "Synthetic \(index)",
                due: index % 10 == 0 ? .allDay(day.adding(days: -1)) : .allDay(day),
                evening: index % 7 == 0, assigneeID: index % 5 == 0 ? "other" : nil,
                createdAt: Fixtures.referenceDate, position: Double(index))
        }
        let repository = FixtureRepository(
            tasks: tasks, calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        await repository.setTeam(Team(me: "me", memberships: [ProjectMembership(projectID: "shared", role: .editor)]))
        let lists = TaskLists(
            repository: repository, now: { Fixtures.referenceDate }, calendar: Fixtures.referenceCalendar)
        let run = Task { await lists.run() }
        defer { run.cancel() }
        try await waitUntilOnMain { lists.today.hasLoaded && lists.team.team.me == "me" }
        #expect(lists.today.tasks.count == count - count / 5)

        let passes = large ? 1_000 : 50
        let start = ContinuousClock.now
        var rows = 0
        for _ in 0..<passes {
            let model = lists.today
            _ = model.phase
            for section in model.sections {
                rows += lists.dayRows(section.tasks, among: Set(model.tasks.map(\.id))).count
            }
            _ = (model.buckets.overdue.isEmpty, lists.todayRows.count, model.badgeCount)
        }
        #expect(rows == passes * (count - count / 5))
        if large { print("PERF Today body pass (\(count) tasks): \(start.duration(to: .now) / passes) on average") }

        // The groups alone (audit C-7), without the outline's rows.
        let groupsStart = ContinuousClock.now
        var shown = 0
        for _ in 0..<passes {
            let model = lists.today
            _ = (model.phase, model.badgeCount, model.dayOrderRows.count, model.tasks.count)
            for section in model.sections { shown += model.tasks(in: section.group).count }
        }
        #expect(shown == passes * (count - count / 5))
        if large {
            print("PERF Today groups read (\(count) tasks): \(groupsStart.duration(to: .now) / passes) on average")
        }
    }

    private func waitUntil(_ predicate: @Sendable () -> Bool) async throws {
        let end = ContinuousClock.now.advanced(by: .seconds(60))
        while !predicate() && ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(5))
        }
        let satisfied = predicate()
        try #require(satisfied)
    }

    @MainActor
    private func waitUntilOnMain(_ predicate: @MainActor () -> Bool) async throws {
        let end = ContinuousClock.now.advanced(by: .seconds(60))
        while !predicate() && ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(5))
        }
        let satisfied = predicate()
        try #require(satisfied)
    }
}

/// The completed history of ``LargeAccountPerformanceTests/completedHistoryPerCommit()``:
/// completed tasks every ten minutes back from the reference date, a quarter of them
/// without a project; open tasks; and subtasks of the open tasks, every other one completed.
private struct CompletedHistory {
    let completedCount: Int
    let openCount: Int
    let subtaskCount: Int
    let projects: [Project]

    init(_ completed: Int, open: Int, subtasks: Int, projects: Int) {
        completedCount = completed + subtasks / 2
        openCount = open
        subtaskCount = subtasks
        self.projects = (0..<projects).map { Project(id: ProjectID("history-project-\($0)"), name: "Synthetic \($0)") }
        self.plainCompleted = completed
    }

    private let plainCompleted: Int

    /// The completed tasks in a project.
    var completedInProjects: Int {
        (0..<plainCompleted).filter { !$0.isMultiple(of: 4) }.count + subtaskCount / 2
    }

    /// The subtask rows: every subtask's parent is open and in its project.
    var visibleSubtaskCount: Int { subtaskCount }

    func openTask(_ index: Int) -> TaskItem {
        TaskItem(
            id: TaskID("history-open-\(index)"), title: "Synthetic open \(index)",
            due: index.isMultiple(of: 3)
                ? .allDay(CalendarDay(Fixtures.referenceDate, in: Fixtures.referenceCalendar)) : nil,
            projectID: projects[index % projects.count].id, createdAt: Fixtures.referenceDate,
            position: Double(index))
    }

    /// A completed task without subtasks; every fourth one has no project.
    func completedTask(_ index: Int) -> TaskItem {
        let completedAt = Fixtures.referenceDate.addingTimeInterval(-Double(index + 1) * 600)
        return TaskItem(
            id: TaskID("history-done-\(index)"), title: "Synthetic done \(index)", completedAt: completedAt,
            projectID: index.isMultiple(of: 4) ? nil : projects[index % projects.count].id,
            createdAt: completedAt.addingTimeInterval(-3_600))
    }

    /// The subtask of an open task, completed when `index` is even.
    func subtask(_ index: Int) -> TaskItem {
        let parent = openTask(index % openCount)
        return TaskItem(
            id: TaskID("history-sub-\(index)"), title: "Synthetic subtask \(index)",
            completedAt: index.isMultiple(of: 2) ? Fixtures.referenceDate.addingTimeInterval(-60) : nil,
            projectID: parent.projectID, parentID: parent.id, createdAt: Fixtures.referenceDate,
            position: Double(index))
    }

    func seed(_ store: SQLiteLocalStore) async throws {
        let projects = projects
        try await store.write { tx in for project in projects { try tx.upsertProject(project) } }
        var batch: [TaskItem] = []
        func flush() async throws {
            let tasks = batch
            batch = []
            try await store.write { tx in for task in tasks { try tx.upsertTask(task) } }
        }
        for index in 0..<plainCompleted {
            batch.append(completedTask(index))
            if batch.count == 2_000 { try await flush() }
        }
        for index in 0..<openCount { batch.append(openTask(index)) }
        for index in 0..<subtaskCount {
            batch.append(subtask(index))
            if batch.count == 2_000 { try await flush() }
        }
        try await flush()
    }
}

/// Every statement's time, summed by what it reads (SQLite's profile trace on every
/// connection of the pool).
final class StatementProfile: Sendable {
    struct Total: Sendable {
        var count = 0
        var duration: TimeInterval = 0
    }

    private let totals = Mutex<[String: Total]>([:])

    func record(_ event: Database.TraceEvent) {
        guard case let .profile(statement, duration) = event else { return }
        let kind = Self.kind(of: statement.sql)
        totals.withLock { totals in
            totals[kind, default: Total()].count += 1
            totals[kind, default: Total()].duration += duration
        }
    }

    func reset() { totals.withLock { $0 = [:] } }

    func take() -> [String: Total] { totals.withLock { $0 } }

    static func kind(of sql: String) -> String {
        if sql.contains("t.parent_id IS NOT NULL AND t.id <> t.parent_id") {
            // Only the children of the parents a commit touched (audit R6), or all of them.
            return sql.contains("json_each") ? "subtask rows, touched parents" : "subtask rows"
        }
        if sql.contains("COUNT(*)") && sql.contains("completed_at IS NOT NULL") {
            let oneProject = sql.contains("t.project_id = ") || sql.contains("t.project_id IS NULL AND")
            return oneProject ? "completed count, one project" : "completed counts, whole history"
        }
        if sql.contains("ORDER BY t.completed_at DESC") { return "Completed page" }
        if sql.hasPrefix("INSERT INTO tasks") { return "write" }
        return "other"
    }
}

/// The latest value of a stream, kept by a task until ``cancel()``.
private final class LatestValue<Value: Sendable>: Sendable {
    private struct State {
        var value: Value?
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private final class Box: Sendable {
        let state = Mutex(State())
    }

    private let box = Box()
    private let task: Task<Void, Never>

    init(_ stream: AsyncStream<Value>) {
        let box = box
        task = Task {
            for await value in stream {
                let waiters = box.state.withLock { state in
                    state.value = value
                    defer { state.waiters = [] }
                    return state.waiters
                }
                for waiter in waiters { waiter.resume() }
            }
        }
    }

    var value: Value? { box.state.withLock { $0.value } }

    /// Returns when the latest value satisfies `predicate`, woken by each new value (no
    /// polling). Only for values that are sure to come: it does not time out by itself.
    func wait(until predicate: (Value) -> Bool) async {
        while true {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let isSatisfied = box.state.withLock { state in
                    if let value = state.value, predicate(value) { return true }
                    state.waiters.append(continuation)
                    return false
                }
                if isSatisfied { continuation.resume() }
            }
            if let value, predicate(value) { return }
        }
    }

    func cancel() { task.cancel() }
}

extension Duration {
    fileprivate var milliseconds: Double {
        Double(components.seconds) * 1_000 + Double(components.attoseconds) / 1e15
    }
}
