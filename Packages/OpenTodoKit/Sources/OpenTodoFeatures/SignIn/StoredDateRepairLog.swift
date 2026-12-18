import OpenTodoRepository

/// The log lines of the one-time repair of stored dates (`AppStoredDateRepair` in the app,
/// ``LiveRepository/repairStoredDatesOnce()``): counts and fixed words only, so the app may
/// log them as public (audit R5). An error's own text never goes in: a database error's holds
/// SQL, and any other error's whatever its type puts there, such as a stored value.
public enum StoredDateRepairLog {
    /// Why the repair failed, as one of a few fixed codes.
    public enum Failure: String, Hashable, Sendable, CaseIterable {
        /// This device's copy could not be read or written (``StorageFailure/isCause(of:)``).
        case storage
        /// Anything else.
        case other

        public init(_ error: any Error) {
            self = StorageFailure.isCause(of: error) ? .storage : .other
        }
    }

    /// The line for a repair that ran.
    public static func line(for report: StoredDateRepairReport) -> String {
        "Stored dates: \(report.repaired.count) repaired, \(report.left.count) left, "
            + "\(report.rederived.count) rows derived anew"
    }

    /// The line for a repair that failed; the app tries again at the next launch.
    public static func line(for failure: Failure) -> String {
        "Stored dates could not be repaired (\(failure.rawValue)); trying again at the next launch"
    }
}
