// Tool-call budget for one request (spike v3). Run 2 showed the tool variants loop: the model
// called findLabel("Milch"), findProject("Milch") and so on dozens of times, every round adding
// to the transcript until the 4,096-token window was full. `maximumResponseTokens` does not stop
// that. This caps the lookups per request and answers repeats and misses in plain sentences.

/// What a lookup tool is allowed to do for one call.
public enum ToolAdmission: Equatable, Sendable {
    /// Look the name up.
    case lookUp
    /// The same kind and name was already looked up in this request.
    case repeated
    /// The request has used all its lookups.
    case exhausted
    /// The model kept calling after "budget used up" (twice the limit in all): end the request,
    /// so a loop fails in seconds instead of filling the context window for minutes.
    case abort
}

/// Counts the lookups of one request. Value type; the executable wraps it in a lock.
public struct ToolBudget: Sendable {
    public let limit: Int
    public private(set) var calls = 0
    public private(set) var stops = 0
    private var seen: Set<String> = []

    public init(limit: Int) {
        self.limit = limit
    }

    /// Records one call and says what the tool should answer. Every call counts, repeats too.
    public mutating func admit(kind: String, name: String) -> ToolAdmission {
        calls += 1
        if calls > 2 * limit { return .abort }
        if calls > limit {
            stops += 1
            return .exhausted
        }
        let key = kind + ":" + fold(name)
        if seen.contains(key) { return .repeated }
        seen.insert(key)
        return .lookUp
    }

    // The tool texts. A plain sentence instead of an empty list, so the model has no reason to ask again.

    public static let exhaustedText = "Tool budget used up; answer now without further lookups."

    public static func repeatedText(kind: String, name: String) -> String {
        "You already looked up \"\(name)\". Do not look it up again; use the earlier answer."
    }

    public static func missText(kind: String, name: String) -> String {
        "No \(kind) matches \"\(name)\". It is not a \(kind); do not look it up again. "
            + (kind == "project" ? "Leave project empty." : "Leave it out.")
    }

    public static func hitText(kind: String, names: [String]) -> String {
        let list = names.map { "\"\($0)\"" }.joined(separator: ", ")
        return names.count == 1
            ? "Existing \(kind): \(list). Use this exact name."
            : "Existing \(kind)s: \(list). Use one of these exact names, or none if none fits."
    }
}

/// The instructions block for the `inline` variant: the existing names, listed, when the lists
/// are short enough. Returns nil when either list is longer than `limit`.
public func inlineCatalogRules(limit: Int = 30) -> String? {
    let projects = Fixtures.projects.map(\.name)
    let labels = Fixtures.labels.map(\.name)
    guard projects.count <= limit, labels.count <= limit else { return nil }
    return """
        - project: one of these existing projects, copied exactly, only when the speaker names it for \
        this task; otherwise empty. A project named for some tasks does not apply to the others. \
        Projects: \(projects.joined(separator: "; ")).
        - labels: only these existing labels, copied exactly, only when the speaker names them for \
        this task, the words right after "Label". Usually empty. Labels: \(labels.joined(separator: "; ")).
        """
}
