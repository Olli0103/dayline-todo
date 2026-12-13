import Foundation
import OpenTodoModel

extension Repository {
    /// Refuses: a repository without a server cannot plan a series' next date (issue
    /// #221). `LiveRepository` and `FixtureRepository` implement it.
    @discardableResult
    public func actOnOccurrence(_ action: OccurrenceAction) async throws -> CommandID {
        throw CommandError.unsupported(action.seriesID, .recurringCompletion)
    }
}
