import OpenTodoPersistence

/// Tells a failure of this device's storage from a change that no longer fits.
public enum StorageFailure {
    /// `true` when `error` means that the local copy could not be read or written: a full
    /// disk, an I/O error, a damaged value. Nothing was changed, and trying again may help.
    public static func isCause(of error: any Error) -> Bool {
        LocalStoreError.isStorageFailure(error)
    }
}
