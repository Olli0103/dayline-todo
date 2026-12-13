/// A final Watch intake decision recorded in the account database.
public struct WatchCommandRefusal: Error, Sendable {
    public let reason: String

    public init(reason: String) { self.reason = reason }

    public init(_ error: CommandError) {
        if case .taskNotFound = error {
            self.init(reason: "not_found")
        } else {
            self.init(reason: "invalid")
        }
    }
}
