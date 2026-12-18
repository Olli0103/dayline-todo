import Foundation
import OpenTodoModel
import OpenTodoPersistence

/// Task, project, section, label, saved-location and reminder rows from the field
/// registers plus the unconfirmed local ops.
///
/// The protocol's model is "a map of LWW registers" (docs/sync.md v1.15.0, intro): a
/// row is derived from the winning value of each field. The winner of a field is the
/// greater `(ts, device)` (docs/sync.md, "Winner rule") among
/// - its register (the last value the server confirmed or sent), and
/// - this device's outbox ops for it that are pending or failed. Refused ops are left
///   out: "the device drops its local change and shows the server's value" (docs/sync.md,
///   "Sharing scopes").
///
/// A field with neither keeps the row's current value (a local row the server has never
/// seen, such as a refused create, stays as it is). A value that does not decode is
/// skipped and reported; the row keeps its previous value of that field.
package enum RowMaterializer {
    /// The winning value of every field that has a register or an unconfirmed op.
    package static func winners(registers: [FieldRegister], pending: [PendingOp]) -> [String: FieldRegister] {
        SyncedRows.winners(registers: registers, pending: pending)
    }

    /// The saved-location row (WP-45), shared with the store's migration v7
    /// (``SyncedRows/place(_:current:winners:)``).
    package static func place(
        _ id: PlaceID, current: Place?, winners: [String: FieldRegister]
    ) -> (row: Place?, skipped: [String]) {
        SyncedRows.place(id, current: current, winners: winners)
    }

    /// The reminder row (WP-45), shared with the store's migration v7
    /// (``SyncedRows/reminder(_:current:winners:)``).
    package static func reminder(
        _ id: ReminderID, current: Reminder?, winners: [String: FieldRegister]
    ) -> (row: Reminder?, skipped: [String]) {
        SyncedRows.reminder(id, current: current, winners: winners)
    }

    /// The comment row (issue #159), shared with the store's migration v12
    /// (``SyncedRows/comment(_:current:winners:)``).
    package static func comment(
        _ id: CommentID, current: TaskComment?, winners: [String: FieldRegister]
    ) -> (row: TaskComment?, skipped: [String]) {
        SyncedRows.comment(id, current: current, winners: winners)
    }

    /// The task row, or `nil` when nothing modelled is known about it. `skipped` lists
    /// fields whose winning value did not decode. Also derives the row of a task whose
    /// stored row cannot be read (the one-time date repair, `LiveRepository+DateRepair`).
    package static func task(
        _ id: TaskID, current: TaskItem?, winners: [String: FieldRegister]
    ) -> (row: TaskItem?, skipped: [String]) {
        let modelled = TaskField.allCases.filter { winners[$0.rawValue] != nil }
        guard current != nil || !modelled.isEmpty else { return (nil, []) }
        var skipped: [String] = []
        let oldest = winners.values.map(\.ts).min()
        var row = current ?? TaskItem(id: id, title: "", createdAt: Date(timeIntervalSince1970: 0))
        var applied: Set<TaskField> = []
        for field in modelled {
            guard let winner = winners[field.rawValue] else { continue }
            do {
                try field.apply(winner.value, to: &row)
                applied.insert(field)
            } catch {
                skipped.append(field.rawValue)
            }
        }
        // Fields this client reads but never writes (#77): whatever the registers hold,
        // so a fact that was cleared on the server is cleared here too.
        row.serverFacts = serverFacts(winners)
        // Defaults depend only on the registers, never on the order ops arrived in, so
        // that every device derives the same row.
        if let oldest {
            if !applied.contains(.createdAt) {
                // No usable created_at: the oldest clock among the task's fields.
                row.createdAt = Date(timeIntervalSince1970: Double(oldest) / 1_000)
            }
            if !applied.contains(.position) {
                // The server's default: "New tasks get their creation time" (Manual order).
                row.position = Double(JSONCoding.milliseconds(row.createdAt))
            }
        }
        return (row, skipped)
    }

    /// The project row and its tombstone, or `nil` when nothing modelled is known.
    static func project(
        _ id: ProjectID, current: Project?, currentDeletedAt: Date?, winners: [String: FieldRegister]
    ) -> (row: Project?, deletedAt: Date?, skipped: [String]) {
        let modelled = ProjectField.allCases.filter { winners[$0.rawValue] != nil }
        guard current != nil || !modelled.isEmpty else { return (nil, nil, []) }
        var row = current ?? Project(id: id, name: "")
        var deletedAt = currentDeletedAt
        var skipped: [String] = []
        for field in modelled {
            guard let value = winners[field.rawValue]?.value else { continue }
            let name = "project." + field.rawValue
            do {
                switch field {
                case .name: row.name = try JSONCoding.decode(String.self, value, field: name)
                case .position: row.position = try JSONCoding.decode(Double.self, value, field: name)
                case .parentID:
                    row.parentID = try JSONCoding.decode(String?.self, value, field: name).map { ProjectID($0) }
                case .color: row.color = try? JSONDecoder().decode(String.self, from: value)
                case .deletedAt: deletedAt = try JSONCoding.decodeDate(value, field: name)
                case .workspaceID: row.workspaceID = try SyncedRows.workspaceID(value, field: name)
                case .archived: row.isArchived = try SyncedRows.isArchived(value, field: name)
                }
            } catch {
                skipped.append(field.rawValue)
            }
        }
        return (row, deletedAt, skipped)
    }

    /// The server facts of a task (``TaskServerFacts``) from its winning values.
    package static func serverFacts(_ winners: [String: FieldRegister]) -> TaskServerFacts {
        var values: [TaskFactField: Data] = [:]
        for field in TaskFactField.allCases {
            if let winner = winners[field.rawValue] { values[field] = winner.value }
        }
        return TaskServerFacts(values: values)
    }

    /// The section row (WP-27), or `nil` when nothing modelled is known or its project is
    /// not known yet (`project_id` is fixed at creation, so a row never exists without it).
    /// Without a usable `position`, the section sorts by its creation time, else by the
    /// oldest clock among its fields, as for tasks.
    static func section(
        _ id: SectionID, current: ProjectSection?, winners: [String: FieldRegister]
    ) -> (row: ProjectSection?, skipped: [String]) {
        let modelled = SectionField.allCases.filter { winners[$0.rawValue] != nil }
        guard current != nil || !modelled.isEmpty else { return (nil, []) }
        var row = current ?? ProjectSection(id: id, name: "", projectID: ProjectID(""))
        var skipped: [String] = []
        var knownProject = current != nil
        var createdAt: Date?
        var positioned = false
        for field in modelled {
            guard let value = winners[field.rawValue]?.value else { continue }
            let name = "section." + field.rawValue
            do {
                switch field {
                case .name: row.name = try JSONCoding.decode(String.self, value, field: name)
                case .projectID:
                    row.projectID = ProjectID(try JSONCoding.decode(String.self, value, field: name))
                    knownProject = true
                case .position:
                    row.position = try JSONCoding.decode(Double.self, value, field: name)
                    positioned = true
                case .color: row.color = try? JSONDecoder().decode(String.self, from: value)
                case .createdAt: createdAt = try JSONCoding.decodeDate(value, field: name)
                case .deletedAt: row.deletedAt = try JSONCoding.decodeDate(value, field: name)
                }
            } catch {
                skipped.append(field.rawValue)
            }
        }
        guard knownProject else { return (nil, skipped) }
        if !positioned, let position = defaultPosition(createdAt: createdAt, winners: winners) {
            row.position = position
        }
        return (row, skipped)
    }

    /// The label row (WP-27), or `nil` when nothing modelled is known. Default position
    /// as for sections.
    static func label(
        _ id: LabelID, current: TaskLabel?, winners: [String: FieldRegister]
    ) -> (row: TaskLabel?, skipped: [String]) {
        let modelled = LabelField.allCases.filter { winners[$0.rawValue] != nil }
        guard current != nil || !modelled.isEmpty else { return (nil, []) }
        var row = current ?? TaskLabel(id: id, name: "")
        var skipped: [String] = []
        var createdAt: Date?
        var positioned = false
        for field in modelled {
            guard let value = winners[field.rawValue]?.value else { continue }
            let name = "label." + field.rawValue
            do {
                switch field {
                case .name: row.name = try JSONCoding.decode(String.self, value, field: name)
                case .position:
                    row.position = try JSONCoding.decode(Double.self, value, field: name)
                    positioned = true
                case .color: row.color = try? JSONDecoder().decode(String.self, from: value)
                case .createdAt: createdAt = try JSONCoding.decodeDate(value, field: name)
                case .deletedAt: row.deletedAt = try JSONCoding.decodeDate(value, field: name)
                case .workspaceID: row.workspaceID = try SyncedRows.workspaceID(value, field: name)
                }
            } catch {
                skipped.append(field.rawValue)
            }
        }
        if !positioned, let position = defaultPosition(createdAt: createdAt, winners: winners) {
            row.position = position
        }
        return (row, skipped)
    }

    /// `created_at` in milliseconds, else the oldest clock among the entity's fields;
    /// `nil` without registers. Depends only on the registers, so every device agrees.
    private static func defaultPosition(createdAt: Date?, winners: [String: FieldRegister]) -> Double? {
        if let createdAt { return Double(JSONCoding.milliseconds(createdAt)) }
        return winners.values.map(\.ts).min().map(Double.init)
    }

    /// `true` when two task rows store the same values (sync state ignored).
    static func sameStoredValues(_ a: TaskItem, _ b: TaskItem) -> Bool {
        a.serverFacts == b.serverFacts && TaskField.allCases.allSatisfy { $0.value(of: a) == $0.value(of: b) }
    }
}
