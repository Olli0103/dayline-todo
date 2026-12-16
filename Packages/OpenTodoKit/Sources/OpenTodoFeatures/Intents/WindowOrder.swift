/// The app's windows by when the user last worked in them, so that a tapped reminder, a
/// Spotlight result or Open Today goes to the window in use instead of the first one that
/// notices the request. iPad windows can be on screen side by side.
public struct WindowOrder<ID: Hashable & Sendable>: Hashable, Sendable {
    /// Oldest first.
    private var windows: [ID] = []

    public init() {}

    /// The window the user worked in last.
    public var front: ID? { windows.last }

    /// The user turned to `window`: it became active, or the key window.
    public mutating func activated(_ window: ID) {
        windows.removeAll { $0 == window }
        windows.append(window)
    }

    /// `window` closed or went to the background. The one used before it takes over.
    public mutating func left(_ window: ID) {
        windows.removeAll { $0 == window }
    }
}
