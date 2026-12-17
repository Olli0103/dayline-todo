import GRDB

extension LocalStoreError {
    /// `true` when `error` says that the device could not read or write its database (a full
    /// disk, an I/O error, a locked or damaged file), and not that a change no longer fits
    /// what is stored. Errors of the database pass through the store unchanged, and only
    /// this module knows their type.
    public static func isStorageFailure(_ error: any Error) -> Bool {
        switch error {
        case is DatabaseError: true
        case LocalStoreError.corruptValue: true
        default: false
        }
    }
}
