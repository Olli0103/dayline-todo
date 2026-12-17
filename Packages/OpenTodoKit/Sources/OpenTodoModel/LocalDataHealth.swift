/// Whether the lists show everything the local copy holds. The store reports it for the
/// queries that are being observed, so it says what is missing on the screen right now.
public struct LocalDataHealth: Hashable, Sendable {
    /// Tasks left out of the lists because their stored values cannot be read. They stay
    /// stored as they are, and come back once a sync writes readable values.
    public var unreadableTaskCount: Int
    /// `true` while a query keeps failing: lists show their last rows, or none yet. The
    /// store tries again by itself.
    public var isReadFailing: Bool

    public init(unreadableTaskCount: Int = 0, isReadFailing: Bool = false) {
        self.unreadableTaskCount = unreadableTaskCount
        self.isReadFailing = isReadFailing
    }

    public static let healthy = LocalDataHealth()
}
