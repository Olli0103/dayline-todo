import OpenTodoModel

extension StatusBanner {
    /// This banner without what the sign-in gate already shows (issue #123).
    ///
    /// An error that needs a sign-in (`AppError.requiresSignIn`: an ended Access session,
    /// a rejected token, …) is the gate's: ``AccountSession`` marks the account for every
    /// such error the repository reports, and the gate shows "Sign in again" with its
    /// action above every screen, until the user signed in again. A list therefore never
    /// shows a second "Sign in again":
    /// - ``needsAttention(_:)`` for such an error is left out;
    /// - ``notSynced(failedChanges:error:)`` keeps the count and Retry, without the error.
    ///
    /// Offline and "server unreachable" banners are unchanged.
    public var leavingSignInToGate: StatusBanner? {
        switch self {
        case let .needsAttention(error) where error.requiresSignIn:
            nil
        case let .notSynced(failedChanges, error?) where error.requiresSignIn:
            .notSynced(failedChanges: failedChanges, error: nil)
        default:
            self
        }
    }
}
