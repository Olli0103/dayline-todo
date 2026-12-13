import Foundation
import OpenTodoModel

/// Where tapping a widget takes the user, as the URL the widget hands to the app
/// (`widgetURL`, `Link`). WidgetKit opens the containing app with it, whatever its scheme,
/// so the scheme is not registered with the system: no other app or web page can open
/// these URLs. The app maps them to its own open requests. The Watch complication uses
/// ``quickAdd`` the same way: the Watch app opens its dictation screen.
public enum ExtensionLink: Hashable, Sendable {
    /// Today, at the top.
    case today
    /// One task's detail.
    case task(TaskID)
    /// Quick Add, ready to type.
    case quickAdd

    public static let scheme = "opentodo-extension"

    /// `opentodo-extension://today`, `…://task/<id>`, `…://quick-add`.
    public var url: URL {
        var components = URLComponents()
        components.scheme = Self.scheme
        switch self {
        case .today:
            components.host = "today"
        case let .task(id):
            components.host = "task"
            components.path = "/" + id.rawValue
        case .quickAdd:
            components.host = "quick-add"
        }
        // The components are plain ASCII (task IDs are well formed), so this never fails.
        return components.url ?? URL(fileURLWithPath: "/")
    }

    /// The link a URL stands for; `nil` for any other URL, and for a task ID that is not
    /// well formed.
    public init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme, let host = url.host?.lowercased() else { return nil }
        let parts = url.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        switch host {
        case "today" where parts.isEmpty:
            self = .today
        case "quick-add" where parts.isEmpty:
            self = .quickAdd
        case "task" where parts.count == 1:
            let id = TaskID(parts[0])
            guard id.isWellFormed else { return nil }
            self = .task(id)
        default:
            return nil
        }
    }
}
