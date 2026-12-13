import SwiftUI

/// A list without a local copy while sync waits for "Sign in again" (`ListPhase.waitingForSignIn`,
/// issue #123). The "Sign in again" banner above it (``SignInAgainBanners``) names what expired
/// and has the action, so this state doesn't repeat it: it only says why the list is empty.
/// Never an empty list that looks like "nothing to do". iPhone and Mac.
struct WaitingForSignInView: View {
    var body: some View {
        ContentUnavailableView {
            Label {
                Text("No tasks on this device yet", tableName: "SignIn")
            } icon: {
                Image(systemName: "person.crop.circle.badge.clock")
            }
        } description: {
            Text("Your tasks appear here once you've signed in again.", tableName: "SignIn")
        }
        .accessibilityIdentifier("waitingForSignIn")
    }
}

#if DEBUG
#Preview("Waiting for sign-in") {
    WaitingForSignInView()
}
#endif
