import OpenTodoModel
import OpenTodoPersistence
import Synchronization
import Testing
@testable import OpenTodoRepository

/// A read that fails keeps what was read before: a database that is busy for a moment is not
/// an account without workspaces.
@Suite("The last value read from the store")
struct LastReadTests {
    private struct Unreadable: Error {}

    @Test("A failed read gives the last value, and the empty one only while nothing was read",
          arguments: StoreKind.allCases)
    func keepsTheLastValue(kind: StoreKind) async throws {
        let store = try await kind.make()
        let next = Mutex<[String]?>(nil)
        let names = LastRead<[String]>(empty: []) { _ in
            guard let value = next.withLock({ $0 }) else { throw Unreadable() }
            return value
        }
        #expect(await names(store) == [], "Nothing was ever read")
        next.withLock { $0 = ["Home", "Work"] }
        #expect(await names(store) == ["Home", "Work"])
        next.withLock { $0 = nil }
        #expect(await names(store) == ["Home", "Work"], "The failure says nothing about the account")
        next.withLock { $0 = [] }
        #expect(await names(store) == [], "An empty answer that was read is one")
        next.withLock { $0 = nil }
        #expect(await names(store) == [])
    }
}
