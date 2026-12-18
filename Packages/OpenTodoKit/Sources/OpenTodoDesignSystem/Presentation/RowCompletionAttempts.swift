/// The "done" look a task row shows between the tap on its circle and the list's answer
/// (``TaskRow``, issue #36), one completion attempt at a time.
///
/// A tap that completes starts an attempt: the circle fills and the title is struck
/// through at once. The attempt ends when the list answers (the task changes), when the
/// row is reopened, or when its timeout runs out unanswered (a failed write, explained by
/// the list's failure banner): the row then shows the task's own state again and takes the
/// next tap.
///
/// Every attempt has a number of its own, and a timeout ends only the attempt that started
/// it. A row that stays in its list through complete, reopen and complete again keeps the
/// second attempt's look when the first attempt's timeout runs out (plan U2; audit "A
/// delayed visual reset can affect a later tap").
struct RowCompletionAttempts: Equatable, Sendable {
    /// The attempt the row shows as done; `nil` while it shows the task's own state.
    private(set) var pending: Int?
    /// The number of the latest attempt.
    private var latest = 0

    /// Whether the row shows its own "done" look.
    var isPending: Bool { pending != nil }

    /// Starts an attempt.
    /// - Returns: Whether one started: not while another is pending, so a second tap
    ///   meanwhile does nothing.
    mutating func begin() -> Bool {
        guard pending == nil else { return false }
        latest &+= 1
        pending = latest
        return true
    }

    /// The list answered, or the row was reopened: the row shows the task's own state.
    /// - Returns: Whether an attempt was pending, so the look changes back.
    mutating func end() -> Bool {
        guard pending != nil else { return false }
        pending = nil
        return true
    }

    /// The timeout of `attempt` ran out without an answer.
    /// - Returns: Whether `attempt` was still pending and has ended now; `false` for an
    ///   attempt that was answered or followed by another since.
    mutating func timeOut(_ attempt: Int) -> Bool {
        guard pending == attempt else { return false }
        pending = nil
        return true
    }

    /// Waits for an attempt's timeout with `sleep`.
    /// - Returns: `true` when the timeout ran out; `false` when the wait was cancelled (a
    ///   newer attempt or the list's answer took its place, or the row left the screen) or
    ///   `sleep` failed.
    static func timeoutRunsOut(_ sleep: @Sendable () async throws -> Void) async -> Bool {
        do {
            try await sleep()
        } catch {
            return false
        }
        return !Task.isCancelled
    }
}
