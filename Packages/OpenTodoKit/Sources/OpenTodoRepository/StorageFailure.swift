import OpenTodoPersistence

extension Error {
    /// `true` when a write failed because the device's own database could not be read or
    /// written. Nothing was stored, and the same write may succeed later, for example once
    /// there is free space again.
    public var isLocalStorageFailure: Bool { LocalStoreError.isStorageFailure(self) }
}
