import Foundation
import OpenTodoModel
import OpenTodoPersistence

/// The pieces of a split repeating series (issue #223), read from the stored tasks.
///
/// Upstream docs/sync.md v1.15.0, "Recurring tasks": "Changing a series from one occurrence
/// on (series-split) writes … a new series, the *piece*, … with `split_from` = `{series,
/// date}` … The pieces of a lineage (the root and every task whose `split_from` chain leads
/// to it), ordered by their dates, each produce occurrences from their own date to the day
/// before the next piece's, whatever their stored `until`; records of any piece are
/// exceptions of all". This client never splits a series and keeps `split_from` only as a
/// register; it reads the lineage for the taken-date check
/// (``WriteSafety/isException(of:on:in:)``).
///
/// A port of upstream web/src/lib/lineage.ts v1.15.0 (`splitOf`, `lineageOf`, `pieceEnd`,
/// `MAX_PIECES`), over the rows upstream web/src/lib/lineageRows.ts reads: every task with a
/// `split_from` and the series each of them names.
struct SeriesLineage {
    /// One piece: the task and the first date it produces occurrences on (its
    /// `split_from.date`; `nil` for the root).
    struct Piece {
        var task: TaskItem
        var start: CalendarDay?
    }

    /// A task's `split_from` when it is well formed.
    struct Split {
        var series: TaskID
        var date: CalendarDay
    }

    /// "Pieces of one lineage taken into account at most; older ones end at their own
    /// `until`" (upstream `MAX_PIECES`).
    static let maxPieces = 50

    private let splits: [TaskID: Split]
    private let pieces: [TaskItem]
    private let tasksByID: [TaskID: TaskItem]

    init(registers: [FieldRegister], in tx: any LocalStoreTransaction) throws {
        let splits = Self.splits(from: registers)
        self.splits = splits
        let pieces = try splits.keys.sorted().compactMap { id -> TaskItem? in
            guard let task = try WriteSafety.current(id, in: tx), Self.isSeriesRow(task) else { return nil }
            return task
        }
        self.pieces = pieces
        var tasksByID = Dictionary(uniqueKeysWithValues: pieces.map { ($0.id, $0) })
        for id in Set(pieces.compactMap { splits[$0.id]?.series }) where tasksByID[id] == nil {
            if let task = try WriteSafety.current(id, in: tx), Self.isSeriesRow(task) { tasksByID[id] = task }
        }
        self.tasksByID = tasksByID
    }

    /// The lineage `series` belongs to: the root first, then the pieces by date (by ID on a
    /// tie). A series nobody split is a lineage of one. Upstream `lineageOf`: pieces are
    /// tasks with a well-formed `split_from` that are neither deleted nor occurrence
    /// records; the root is found by following `split_from` up through such tasks (and the
    /// series they name) to the first that continues none, stopping where a chain closes;
    /// with more than ``maxPieces`` pieces the newest are kept, or the series alone when it
    /// is not among them.
    func pieces(of series: TaskItem, in tx: any LocalStoreTransaction) throws -> [Piece] {
        if pieces.isEmpty, splits[series.id] == nil { return [Piece(task: series, start: nil)] }
        var candidates = pieces
        if splits[series.id] != nil, !pieces.contains(where: { $0.id == series.id }) { candidates.append(series) }
        // The caller can supply a series that was excluded from the stored pieces.
        // Resolve its parent as well if no other piece named it.
        var byID = tasksByID
        if let id = splits[series.id]?.series, id != series.id, byID[id] == nil,
            let task = try WriteSafety.current(id, in: tx), Self.isSeriesRow(task)
        {
            byID[id] = task
        }
        func root(of task: TaskItem) -> TaskItem {
            var seen = Set<TaskID>()
            var current = task
            while let split = splits[current.id], !seen.contains(current.id) {
                seen.insert(current.id)
                guard let up = split.series == series.id ? series : byID[split.series] else { break }
                current = up
            }
            return current
        }
        let rootTask = root(of: series)
        let later =
            candidates
            .filter { $0.id != rootTask.id && root(of: $0).id == rootTask.id }
            .compactMap { piece in
                splits[piece.id].map { Piece(task: piece.id == series.id ? series : piece, start: $0.date) }
            }
            .sorted { a, b in
                guard let left = a.start, let right = b.start, left != right else { return a.task.id < b.task.id }
                return left < right
            }
        let lineage = [Piece(task: rootTask.id == series.id ? series : rootTask, start: nil)] + later
        guard lineage.count > Self.maxPieces else { return lineage }
        let kept = Array(lineage.suffix(Self.maxPieces))
        return kept.contains { $0.task.id == series.id } ? kept : [Piece(task: series, start: nil)]
    }

    /// The last date piece `index` produces occurrences on: the day before the next
    /// piece's date, `nil` for the last piece (upstream `pieceEnd`).
    static func end(of index: Int, in pieces: [Piece]) -> CalendarDay? {
        guard index + 1 < pieces.count else { return nil }
        return pieces[index + 1].start?.adding(days: -1)
    }

    /// A task that can be a piece or a root: not deleted and not an occurrence record.
    private static func isSeriesRow(_ task: TaskItem) -> Bool {
        !task.isDeleted && task.serverFacts.seriesID == nil
    }

    /// The well-formed `split_from` of every task that has one (upstream `splitOf`: an
    /// object whose `series` is a string and whose `date` is `YYYY-MM-DD`; any other value,
    /// from a newer or broken client, is ignored).
    private static func splits(from registers: [FieldRegister]) -> [TaskID: Split] {
        struct Wire: Decodable {
            var series: String
            var date: String
        }
        var splits: [TaskID: Split] = [:]
        for register in registers {
            guard let wire = try? JSONDecoder().decode(Wire.self, from: register.value),
                wire.date.utf8.count == 10, let date = CalendarDay(wire.date)
            else { continue }
            splits[TaskID(register.entity.id)] = Split(series: TaskID(wire.series), date: date)
        }
        return splits
    }
}
