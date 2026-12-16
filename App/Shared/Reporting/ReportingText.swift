import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// Texts of Reporting on iPhone and Mac, string table `Reporting`
/// (App/Shared/Reporting/Reporting.xcstrings, EN + DE).
enum ReportingText {
    static var title: Text { Text("Reporting", tableName: "Reporting") }

    // MARK: Filters

    static func category(_ category: ActivityCategory) -> Text {
        switch category {
        case .completed: Text("Completed", tableName: "Reporting")
        case .created: Text("Added", tableName: "Reporting")
        case .commented: Text("Comments", tableName: "Reporting")
        case .assigned: Text("Assignments", tableName: "Reporting")
        case .rescheduled: Text("Rescheduled", tableName: "Reporting")
        case .time: Text("Time tracked", tableName: "Reporting")
        case .other: Text("Other changes", tableName: "Reporting")
        }
    }

    static func member(_ member: ProjectMember) -> Text {
        member.name.isEmpty ? Text("Someone else", tableName: "Reporting") : Text(verbatim: member.name)
    }

    /// A project's name, never the raw value of an encrypted one.
    static func project(_ name: String) -> Text {
        EncryptedValue.isEncrypted(name) ? Text("Encrypted project", tableName: "Reporting") : Text(verbatim: name)
    }

    // MARK: Rows

    static func actor(_ actor: ReportingActor) -> String {
        switch actor {
        case .you: String(localized: "You", table: "Reporting")
        case let .member(name): name
        case .someoneElse: String(localized: "Someone else", table: "Reporting")
        case .publicLink: String(localized: "Public link", table: "Reporting")
        case let .guest(name?) where !name.isEmpty: String(localized: "\(name) (guest)", table: "Reporting")
        case .guest: String(localized: "Guest", table: "Reporting")
        case .automation: String(localized: "Automation", table: "Reporting")
        case .notRecorded: String(localized: "Person not recorded", table: "Reporting")
        }
    }

    /// What happened, without the person: "Completed", "Assigned to Alex".
    static func change(_ event: ActivityEvent, assignee: ReportingActor?) -> String {
        switch event.kind {
        case .created where event.entity == "project": String(localized: "Project added", table: "Reporting")
        case .deleted where event.entity == "project": String(localized: "Project deleted", table: "Reporting")
        case .created: String(localized: "Added", table: "Reporting")
        case .completed: String(localized: "Completed", table: "Reporting")
        case .reopened: String(localized: "Marked as not done", table: "Reporting")
        case .deleted: String(localized: "Deleted", table: "Reporting")
        case .restored: String(localized: "Restored", table: "Reporting")
        case .rescheduled: String(localized: "Rescheduled", table: "Reporting")
        case .assigned:
            switch assignee {
            case nil: String(localized: "Assigned", table: "Reporting")
            case .you?: String(localized: "Assigned to you", table: "Reporting")
            case let other?: String(localized: "Assigned to \(actor(other))", table: "Reporting")
            }
        case .unassigned: String(localized: "Assignment removed", table: "Reporting")
        case .moved: String(localized: "Moved", table: "Reporting")
        case .dependencies: String(localized: "Dependencies changed", table: "Reporting")
        case .archived: String(localized: "Archived", table: "Reporting")
        case .unarchived: String(localized: "Unarchived", table: "Reporting")
        case .edited: String(localized: "Edited", table: "Reporting")
        case .commented: String(localized: "Comment added", table: "Reporting")
        case .commentEdited: String(localized: "Comment edited", table: "Reporting")
        case .commentDeleted: String(localized: "Comment deleted", table: "Reporting")
        case .timeTracked:
            if let minutes = event.minutes {
                String(localized: "Tracked \(duration(minutes))", table: "Reporting")
            } else {
                String(localized: "Time tracked", table: "Reporting")
            }
        case .timeChanged: String(localized: "Tracked time changed", table: "Reporting")
        default: String(localized: "Changed", table: "Reporting")
        }
    }

    static func subject(_ event: ActivityEvent) -> String {
        let name = event.taskID == nil ? event.projectName : event.taskTitle
        guard let name, !name.isEmpty else { return String(localized: "Untitled", table: "Reporting") }
        return EncryptedValue.isEncrypted(name) ? String(localized: "Encrypted", table: "Reporting") : name
    }

    /// The project under a task's row; `nil` for a project's own row.
    static func place(_ event: ActivityEvent) -> String? {
        guard event.taskID != nil else { return nil }
        guard event.projectID != nil else { return String(localized: "Inbox", table: "Reporting") }
        guard let name = event.projectName, !name.isEmpty else { return nil }
        return EncryptedValue.isEncrypted(name) ? String(localized: "Encrypted project", table: "Reporting") : name
    }

    static func symbol(_ event: ActivityEvent) -> String {
        switch event.kind {
        case .completed: "checkmark.circle"
        case .reopened: "arrow.uturn.backward.circle"
        case .created: "plus.circle"
        case .deleted, .commentDeleted: "trash"
        case .restored: "arrow.uturn.backward"
        case .commented, .commentEdited: "text.bubble"
        case .assigned, .unassigned: "person.crop.circle"
        case .rescheduled: "calendar"
        case .timeTracked, .timeChanged: "stopwatch"
        case .moved: "folder"
        case .archived, .unarchived: "archivebox"
        default: "pencil"
        }
    }

    // MARK: Sums

    static func duration(_ minutes: Int) -> String {
        Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }

    /// "3 completed, 5 added, 1 comment, 42 min tracked": only what is not zero, after the
    /// two counts that always show.
    static func counts(_ counts: ActivityCounts) -> String {
        var parts = [
            String(localized: "\(counts.completed) completed", table: "Reporting"),
            String(localized: "\(counts.created) added", table: "Reporting"),
        ]
        if counts.comments > 0 { parts.append(String(localized: "\(counts.comments) comments", table: "Reporting")) }
        if counts.minutes > 0 {
            parts.append(String(localized: "\(duration(counts.minutes)) tracked", table: "Reporting"))
        }
        return parts.formatted(.list(type: .and, width: .narrow))
    }

    static func changes(_ count: Int) -> Text { Text("\(count) changes", tableName: "Reporting") }

    // MARK: Limits

    static func limitationTitle(_ limitation: ReportingLimitation) -> Text {
        switch limitation {
        case .noServer: Text("No server activity here", tableName: "Reporting")
        case .offline: Text("Offline", tableName: "Reporting")
        case .signInNeeded: Text("Activity needs a new sign-in", tableName: "Reporting")
        case .unavailable: Text("Activity is not available for this workspace", tableName: "Reporting")
        case .unreachable: Text("Couldn’t load the server’s activity", tableName: "Reporting")
        }
    }

    static func limitationMessage(showsEarlierAnswer: Bool) -> Text {
        showsEarlierAnswer
            ? Text(
                "These changes were loaded earlier. Newer ones are missing until the server answers.",
                tableName: "Reporting")
            : Text(
                "This list is incomplete. It shows only what this device stores: tasks and projects added or deleted, tasks completed, and comments. Other changes and some names are missing.",
                tableName: "Reporting")
    }
}
