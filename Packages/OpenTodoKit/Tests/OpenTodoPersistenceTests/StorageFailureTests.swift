import Foundation
import GRDB
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence

/// Which errors say that the device could not store a change, so the app offers Retry and
/// does not say that the task changed.
@Suite("Local storage failures")
struct StorageFailureTests {
    @Test(
        "Every error of the database is a storage failure",
        arguments: [
            ResultCode.SQLITE_FULL, .SQLITE_IOERR, .SQLITE_BUSY, .SQLITE_CANTOPEN, .SQLITE_READONLY, .SQLITE_CORRUPT,
        ])
    func databaseErrors(_ code: ResultCode) {
        #expect(LocalStoreError.isStorageFailure(DatabaseError(resultCode: code)))
    }

    @Test("A stored value that can't be read is a storage failure; a change that no longer fits is not")
    func otherErrors() {
        #expect(LocalStoreError.isStorageFailure(LocalStoreError.corruptValue("due")))
        #expect(!LocalStoreError.isStorageFailure(LocalStoreError.duplicateOpID("op")))
        #expect(!LocalStoreError.isStorageFailure(LocalStoreError.commandNotCancellable("command")))
        #expect(!LocalStoreError.isStorageFailure(CommandError.taskNotFound("task")))
        #expect(!LocalStoreError.isStorageFailure(AppError.offline))
        #expect(!LocalStoreError.isStorageFailure(CancellationError()))
    }
}
