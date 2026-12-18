import Foundation
import GRDB
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoFeatures
@testable import OpenTodoRepository

/// The stored-date repair's log lines (audit R5): counts and fixed codes, never an error's
/// own text or anything stored. Every error here carries a synthetic marker in its text, as
/// a task title or a stored value could be.
@Suite("Stored date repair log")
struct StoredDateRepairLogTests {
    static let canary = "R5-CANARY-Milk-for-Alex"

    struct MarkedError: Error, CustomStringConvertible {
        var description: String { "could not repair “\(StoredDateRepairLogTests.canary)”" }
    }

    static let errors: [(any Error, StoredDateRepairLog.Failure)] = [
        (
            DatabaseError(resultCode: .SQLITE_CORRUPT, message: canary, sql: "UPDATE task SET title = '\(canary)'"),
            .storage
        ),
        (DatabaseError(resultCode: .SQLITE_FULL, message: canary), .storage),
        (LocalStoreError.corruptValue(canary), .storage),
        (LocalStoreError.generationChanged(stored: canary, received: canary), .other),
        (MarkedError(), .other),
        (EncodingError.invalidValue(canary, .init(codingPath: [], debugDescription: canary)), .other),
    ]

    @Test("A failure is one of the fixed codes, without the error's text", arguments: errors.indices)
    func failureLine(index: Int) {
        let (error, expected) = Self.errors[index]
        // What the app logged before: the error interpolated, marker and all.
        #expect(String(describing: error).contains(Self.canary))

        let failure = StoredDateRepairLog.Failure(error)
        #expect(failure == expected)
        let line = StoredDateRepairLog.line(for: failure)
        #expect(!line.contains(Self.canary))
        #expect(
            Set(StoredDateRepairLog.Failure.allCases.map(StoredDateRepairLog.line(for:))).contains(line),
            "Only a fixed line can be logged")
    }

    @Test("A report's line holds its counts only")
    func reportLine() {
        let value = StoredDateRepairReport.Value(
            taskID: TaskID(Self.canary), field: "due", stored: "\(Self.canary)-2569-12-16", written: nil)
        let report = StoredDateRepairReport(
            date: Date(timeIntervalSince1970: 1_765_000_000), repaired: [value, value], left: [value],
            rederived: [TaskID(Self.canary)])
        let line = StoredDateRepairLog.line(for: report)
        #expect(line == "Stored dates: 2 repaired, 1 left, 1 rows derived anew")
        #expect(!line.contains(Self.canary))
    }
}
