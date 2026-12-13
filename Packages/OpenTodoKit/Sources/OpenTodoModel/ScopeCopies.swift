import Foundation

// Copies across sharing scopes (issue #334). "A task never leaves its scope": the server
// refuses a `project_id` that would move a task into another sharing scope (reason
// `scope_change`), so the web app copies the task under a new ID in the destination and
// tombstones the original. It does so when a task moves between a shared project and the
// Inbox or a personal project (`moveTaskAcrossScopes`), and when the owner deletes a
// shared project (`deleteProject`: the open tasks are copied into the owner's Inbox and
// its notes into the owner's personal notes). Every rule below is upstream's, at tag
// v1.15.0: web/src/lib/ops.ts (`copyTasks`, `COPY_FIELDS`, `planProjectChange`,
// `deleteProject`, `copyNoteChange`, `unfoldFieldPatches`, `mutateMany`) and
// web/src/generated/opSchema.ts (`OP_DEFAULTS`). docs/server-contract.md, "Deleting a shared
// project and moving tasks across scopes", has the facts and citations.

/// One synced entity as this device holds it: its ID and the winning value of each field,
/// in wire JSON, from the registers and the unconfirmed local ops. Fields this client does
/// not model are included, so a copy carries them over unchanged.
public struct EntityRecord: Hashable, Sendable {
    public var id: String
    /// The winning value of each field that has one, as wire JSON.
    public var fields: [String: Data]

    public init(id: String, fields: [String: Data]) {
        self.id = id
        self.fields = fields
    }

    /// The field's value, or the row default a field without a value has (upstream
    /// `OP_DEFAULTS`: a row starts from its entity's defaults and takes each op on top).
    func value(_ field: String, defaults: [String: Data]) -> Data {
        fields[field] ?? defaults[field] ?? Data("null".utf8)
    }

    /// The JSON value of a field, decoded loosely: `nil` for a missing field or JSON null.
    func decoded(_ field: String, defaults: [String: Data]) -> Any? {
        let data = value(field, defaults: defaults)
        guard let value = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return nil
        }
        return value is NSNull ? nil : value
    }

    /// `true` when the record has a tombstone (`deleted_at` is not null).
    var isDeleted: Bool { decoded("deleted_at", defaults: [:]) != nil }

    /// `true` when a field holds an end-to-end encrypted value (``EncryptedValue``).
    var hasEncryptedValue: Bool {
        fields.keys.contains { EncryptedValue.isEncrypted(decoded($0, defaults: [:]) as? String) }
    }
}

/// The copies of a move or deletion across sharing scopes, field by field as upstream
/// writes them.
public enum ScopeCopy {
    /// The fields a task's copy carries over, in upstream's order (`COPY_FIELDS`): "ids,
    /// tree links and tombstones are new"; `section_id` and `blocked_by` stay behind.
    public static let taskFields = [
        "title", "description", "notes_doc", "priority", "due", "labels", "estimate_minutes", "deadline", "start",
        "evening", "span", "day_part", "energy", "sector", "recurrence", "series_id", "assignee_id", "completed_at",
        "completed_by", "position", "created_at", "origin",
    ]

    /// The task row's defaults for ``taskFields`` (upstream `OP_DEFAULTS.task`), the value a
    /// field has that never received an op.
    static let taskDefaults: [String: Data] = json([
        "title": "\"\"", "description": "\"\"", "notes_doc": "\"\"", "priority": "4", "due": "null", "labels": "[]",
        "estimate_minutes": "null", "deadline": "null", "start": "null", "evening": "false", "span": "false",
        "day_part": "null", "energy": "\"\"", "sector": "\"\"", "recurrence": "null", "series_id": "null",
        "assignee_id": "null", "completed_at": "null", "completed_by": "null", "position": "0", "created_at": "0",
        "origin": "null", "deleted_at": "null", "project_id": "null", "parent_id": "null",
    ])

    /// The note row's defaults (upstream `OP_DEFAULTS.note`) for the fields a note's copy
    /// reads.
    static let noteDefaults: [String: Data] = json([
        "title": "\"\"", "notes_doc": "\"\"", "description": "\"\"", "project_id": "null", "labels": "[]",
        "position": "0", "created_at": "0", "deleted_at": "null", "workspace_id": "null",
    ])

    /// The prefix of a task's custom field values (`fields.<id>`, upstream custom-fields D2).
    static let customFieldPrefix = "fields."

    /// The writes that copy `tasks` into `projectID` (`nil`: the Inbox) under new IDs,
    /// keeping the parent links between copied tasks (a parent that is not copied becomes
    /// `null`), and the old-to-new ID map. Upstream `copyTasks`, then `unfoldFieldPatches`:
    ///
    /// 1. ``taskFields`` with the task's values, then `overrides` (of the task's ID) on
    ///    top: a field already there keeps its place, a new one goes after them.
    /// 2. Left out when they carry nothing: `notes_doc` unless a non-empty string,
    ///    `day_part` unless a string, `energy` and `sector` unless a non-empty string,
    ///    `origin` unless an object.
    /// 3. `completed_by` only for a completed task (null when unknown).
    /// 4. `assignee_id` left out unless a string, and `null` unless the person may be
    ///    assigned in the destination (`assignable`): "the copy keeps its assignee only when
    ///    that person may be assigned in the destination; the server would refuse it
    ///    otherwise".
    /// 5. `project_id`, `parent_id`, `deleted_at` null.
    /// 6. Each custom field value (`fields.<id>`), when the task has any, at the end.
    ///
    /// The copies are writes of entities the change creates (`previous` `nil`).
    public static func tasks(
        _ tasks: [EntityRecord], into projectID: ProjectID?, assignable: Set<UserID>,
        overrides: [String: [(field: String, value: FieldValue)]] = [:], newID: () -> String
    ) -> (writes: [FieldWrite], ids: [String: String]) {
        var ids: [String: String] = [:]
        for task in tasks { ids[task.id] = newID() }
        var writes: [FieldWrite] = []
        for task in tasks {
            guard let copyID = ids[task.id] else { continue }
            var patch: [(field: String, value: FieldValue)] = taskFields.map {
                ($0, .json(task.value($0, defaults: taskDefaults)))
            }
            for override in overrides[task.id] ?? [] {
                if let index = patch.firstIndex(where: { $0.field == override.field }) {
                    patch[index].value = override.value
                } else {
                    patch.append(override)
                }
            }
            func drop(_ field: String, unless keep: (Any?) -> Bool) {
                guard let index = patch.firstIndex(where: { $0.field == field }) else { return }
                if !keep(loose(patch[index].value)) { patch.remove(at: index) }
            }
            drop("notes_doc") { ($0 as? String).map { !$0.isEmpty } ?? false }
            drop("day_part") { $0 is String }
            drop("energy") { ($0 as? String).map { !$0.isEmpty } ?? false }
            drop("sector") { ($0 as? String).map { !$0.isEmpty } ?? false }
            drop("origin") { $0 is [String: Any] }
            let completed = patch.first { $0.field == "completed_at" }.flatMap { loose($0.value) } != nil
            if !completed { drop("completed_by") { _ in false } }
            if let index = patch.firstIndex(where: { $0.field == "assignee_id" }) {
                if let assignee = loose(patch[index].value) as? String {
                    if !assignable.contains(UserID(assignee)) { patch[index].value = .null }
                } else {
                    patch.remove(at: index)
                }
            }
            patch.append(("project_id", .optional(projectID?.rawValue)))
            let parent = task.decoded("parent_id", defaults: taskDefaults) as? String
            patch.append(("parent_id", .optional(parent.flatMap { ids[$0] })))
            patch.append(("deleted_at", .null))
            let custom = task.fields.keys.filter(isCustomField).sorted()
            for field in custom {
                patch.append((field, .json(task.fields[field] ?? Data("null".utf8))))
            }
            writes += patch.map { FieldWrite(.task, copyID, $0.field, $0.value, previous: nil) }
        }
        return (writes, ids)
    }

    /// The writes that copy a standalone note into the owner's personal notes in
    /// `workspaceID` (upstream `copyNoteChange` with no project): a new ID with the same
    /// title, document, text, labels and position. The document is copied as stored: the
    /// web app passes it through its merge with the new row's empty document, which
    /// returns it unchanged, and writes its projection as the text, which the stored text
    /// already is.
    public static func note(_ note: EntityRecord, workspaceID: WorkspaceID?, now: Date, newID: () -> String)
        -> [FieldWrite]
    {
        let id = newID()
        // `note.created_at || Date.now()`: a note without a creation time gets now.
        let stored = note.value("created_at", defaults: noteDefaults)
        let created = (try? JSONDecoder().decode(Double.self, from: stored)) ?? 0
        let createdAt: FieldValue = created != 0 ? .json(stored) : .date(now)
        let fields: [(String, FieldValue)] = [
            ("title", .json(note.value("title", defaults: noteDefaults))),
            ("notes_doc", .json(note.value("notes_doc", defaults: noteDefaults))),
            ("description", .json(note.value("description", defaults: noteDefaults))),
            ("labels", .json(note.value("labels", defaults: noteDefaults))),
            ("project_id", .null),
            ("workspace_id", .optional(workspaceID?.rawValue)),
            ("position", .json(note.value("position", defaults: noteDefaults))),
            ("created_at", createdAt),
            ("deleted_at", .null),
        ]
        return fields.map { FieldWrite(.note, id, $0.0, $0.1, previous: nil) }
    }

    /// `true` for a custom field value's op field (`fields.<id>`, an ID of 1 to 64 of
    /// `[A-Za-z0-9_-]`).
    static func isCustomField(_ field: String) -> Bool {
        guard field.hasPrefix(customFieldPrefix) else { return false }
        let id = field.dropFirst(customFieldPrefix.count)
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        return (1...64).contains(id.count) && id.allSatisfy { allowed.contains($0) }
    }

    /// A value decoded loosely (JSON null and an undecodable value as `nil`).
    static func loose(_ value: FieldValue) -> Any? {
        switch value {
        case .null: nil
        case let .bool(bool): bool
        case let .milliseconds(milliseconds): milliseconds
        case let .number(number): number
        case let .string(string): string
        case let .strings(strings): strings
        case let .json(data):
            (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])).flatMap {
                $0 is NSNull ? nil : $0
            }
        }
    }

    private static func json(_ values: [String: String]) -> [String: Data] {
        values.mapValues { Data($0.utf8) }
    }
}
