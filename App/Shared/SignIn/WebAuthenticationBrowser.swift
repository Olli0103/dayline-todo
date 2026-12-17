import AuthenticationServices
import OpenTodoFeatures
import OpenTodoModel
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// The system browser of the Access login in the browser ("mode T", issue #115):
/// `ASWebAuthenticationSession`. On iPhone it is "a secure, embedded web view"; on the Mac
/// it is the user's default browser if that supports web authentication sessions, and
/// Safari otherwise (Apple, `ASWebAuthenticationSession`). Google accepts it where it
/// refuses the app's `WKWebView`, and the passkeys of the user's own identity provider are
/// offered there, which the app's web view can't do (docs/cloudflare.md, "Any identity
/// provider"; the owner's device test is still open).
///
/// **Shared session.** `prefersEphemeralWebBrowserSession` is off for a normal login (owner
/// decision 2026-12-08, #115, Q4: "Shared browser session (not private)"), so the user's
/// session with their identity provider in the browser is reused. It is on only for "Sign in with
/// another account". Either way the app reads nothing of the browser: no cookie, no page.
/// The token comes from Cloudflare's relay (``BrowserAccessLogin``), never from here.
///
/// **No callback.** The handover returns nothing to the app; its last page is the
/// configured server itself (research › 1). `ASWebAuthenticationSession` still needs a
/// callback, so it waits for a private scheme no page ever opens, and the app ends the
/// session itself (``close()``) once the token has arrived.
@MainActor
final class WebAuthenticationBrowser: NSObject, SystemBrowser, ASWebAuthenticationPresentationContextProviding {
    /// The callback scheme nothing opens (see above).
    static let unusedCallbackScheme = "dayline-access-login"

    private var session: ASWebAuthenticationSession?
    private var continuation: CheckedContinuation<SystemBrowserEnd, Never>?
    private var anchor: ASPresentationAnchor?
    /// Tells an old session's late completion from the current one's.
    private var generation = 0

    func open(_ url: URL, privateSession: Bool) async -> SystemBrowserEnd {
        close()
        guard let anchor = Self.currentAnchor() else { return .failed(.contract()) }
        self.anchor = anchor
        generation += 1
        let generation = generation
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            let session = ASWebAuthenticationSession(
                url: url, callback: .customScheme(Self.unusedCallbackScheme)
            ) { @Sendable _, error in
                // Called when the user closes the browser (`canceledLogin`); never with a
                // callback URL, since no page opens the scheme.
                let end: SystemBrowserEnd =
                    switch (error as? ASWebAuthenticationSessionError)?.code {
                    case .presentationContextNotProvided?, .presentationContextInvalid?: .failed(.contract())
                    default: .closed
                    }
                Task { @MainActor in self.finish(end, generation: generation) }
            }
            session.prefersEphemeralWebBrowserSession = privateSession
            session.presentationContextProvider = self
            self.session = session
            if !session.start() { finish(.failed(.contract()), generation: generation) }
        }
    }

    func close() {
        guard let session else { return }
        self.session = nil
        session.cancel()
        finish(.closed, generation: generation)
        #if os(macOS)
        // The login ran in another app: bring Dayline back to the front.
        NSApplication.shared.activate()
        #endif
    }

    private func finish(_ end: SystemBrowserEnd, generation: Int) {
        guard generation == self.generation, let waiting = continuation else { return }
        continuation = nil
        session = nil
        anchor = nil
        waiting.resume(returning: end)
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            // `open` returns before starting when there is no window, so this is set.
            anchor ?? Self.currentAnchor()!
        }
    }

    /// The window the browser is shown from: the key window of the active scene (iPhone),
    /// the key or main window (Mac).
    private static func currentAnchor() -> ASPresentationAnchor? {
        #if os(iOS)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let active = scenes.filter { $0.activationState == .foregroundActive }
        return active.flatMap(\.windows).first(where: \.isKeyWindow)
            ?? active.flatMap(\.windows).first ?? scenes.flatMap(\.windows).first
        #else
        let app = NSApplication.shared
        return app.keyWindow ?? app.mainWindow ?? app.windows.first(where: \.isVisible)
        #endif
    }
}
