import OpenTodoFeatures
import SwiftUI

extension View {
    /// Asks before signing out while `gate` has a pending sign-out request. When
    /// changes have not been sent yet, the question says how many are lost and the
    /// button says so too. The sign-out button uses destructive styling. When something was
    /// saved meanwhile that the question did not count, confirming shows it again with the
    /// new count instead of signing out (audit 1).
    func signOutConfirmation(_ gate: SignInGateModel) -> some View {
        modifier(SignOutConfirmation(gate: gate))
    }
}

/// Implements `View.signOutConfirmation(_:)`.
struct SignOutConfirmation: ViewModifier {
    let gate: SignInGateModel

    @ViewBuilder
    func body(content: Content) -> some View {
        // The dialog closes after a button's action: closing must not cancel the question
        // that confirming put in its place.
        let presented = gate.signOutRequest
        content.confirmationDialog(
            Text("Sign out of OpenTodo?", tableName: "SignIn"),
            isPresented: Binding(
                get: { gate.signOutRequest != nil },
                set: { if !$0 { gate.cancelSignOut(presented) } }
            ),
            titleVisibility: .visible,
            presenting: presented
        ) { request in
            Button(role: .destructive) {
                gate.confirmSignOut(request)
            } label: {
                if request.warnsAboutUnsentChanges {
                    Text("Sign Out and Discard Changes", tableName: "SignIn")
                } else {
                    Text("Sign Out", tableName: "SignIn")
                }
            }
            .accessibilityIdentifier("signOut.confirm")
            Button(role: .cancel) {
                gate.cancelSignOut()
            } label: {
                Text("Cancel", tableName: "SignIn")
            }
        } message: { request in
            SignOutMessage(request: request)
        }
    }
}

/// The explanation under the sign-out question.
struct SignOutMessage: View {
    let request: SignInGateModel.SignOutRequest

    var body: some View {
        if request.unsentChangesAreUnknown {
            // The account's database could not be read (issue #28): no number, no promise.
            Text(
                "This device's copy of your tasks couldn't be read, so it may hold changes that haven't been sent to your server yet. If you sign out now, they're lost. Any unsaved note drafts will be lost.",
                tableName: "SignIn")
        } else if request.warnsAboutUnsentChanges {
            Text(
                "\(request.unsentChangeCount) changes haven't been sent to your server yet. If you sign out now, they're lost. Any unsaved note drafts will be lost.",
                tableName: "SignIn")
        } else {
            Text(
                "Your tasks stay on your server. This device forgets your sign-in and its local copy. Any unsaved note drafts will be lost.",
                tableName: "SignIn")
        }
    }
}

#if DEBUG
#Preview("Sign out, 3 unsent changes") {
    @Previewable @State var gate = SignInGateModel(account: .placeholder) {
        SignInModel(service: FakeSignInService())
    }
    Button {
        gate.requestSignOut(unsentChangeCount: 3)
    } label: {
        Text(verbatim: "Sign out")
    }
    .signOutConfirmation(gate)
    .onAppear { gate.requestSignOut(unsentChangeCount: 3) }
}

#Preview("Sign out, nothing unsent") {
    @Previewable @State var gate = SignInGateModel(account: .placeholder) {
        SignInModel(service: FakeSignInService())
    }
    Button {
        gate.requestSignOut(unsentChangeCount: 0)
    } label: {
        Text(verbatim: "Sign out")
    }
    .signOutConfirmation(gate)
    .onAppear { gate.requestSignOut(unsentChangeCount: 0) }
}
#endif
