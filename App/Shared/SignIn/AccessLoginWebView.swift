import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI
import WebKit

/// Runs the Cloudflare Access login (connection mode B, docs/cloudflare.md) in a sheet
/// with the app's own `WKWebView`.
///
/// **Data store.** Each server profile gets its own `WKWebsiteDataStore.nonPersistent()`:
/// "Creates a new data store object that stores website data in memory, and doesn't write
/// that data to disk. … Use a nonpersistent data store to implement private browsing in
/// your web view." (WebKit, `WKWebsiteDataStore.nonPersistent()`.) The default store,
/// which "saves website data persistently to disk", is never used, and neither is Safari's
/// or any other shared cookie store. The store lives for this launch only; sign-out (or
/// "Sign in with another account") removes it and its data.
///
/// **Another account.** The sheet's "Sign in with another account" button starts the login
/// over in a fresh session without closing the sheet (issue #123): the store, and with it
/// the identity that logged in (one Access may have denied), is discarded and the login
/// page loads in a new, empty store.
///
/// **Cookie.** The login ends when that store's cookie store (`httpCookieStore`, "the
/// object that manages the HTTP cookies for your website") holds `CF_Authorization` for the
/// configured host exactly (``LiveAccounts/accessToken(in:host:)``). The sheet watches it
/// with a `WKHTTPCookieStoreObserver` ("To detect when the webpage changes a cookie,
/// install a cookie observer using the add(_:) method", WebKit, `WKHTTPCookieStore`;
/// `cookiesDidChange(in:)`: "Use this method to fetch the new cookie values") and checks
/// again after every page load. The Access team domain's own cookie of the same name is
/// never taken. The owner's Access application has HTTP Only off, so the cookie is visible
/// to the store (docs/cloudflare.md, owner checklist).
///
/// **Credentials.** Nothing is injected into the web view: no API token, no header, no
/// cookie. It is a plain browser for the Access login and the identity provider; only
/// `https` pages are loaded. The User-Agent stays WebKit's own (the server has Browser
/// Integrity Check on).
///
/// **Google.** Google refuses OAuth inside embedded web views, so a navigation to
/// Google's sign-in is stopped and the sheet explains that another method (one-time PIN,
/// GitHub) is needed, instead of showing Google's error or hanging.
///
/// **Passkeys** (TF-1). A web view can't use the passkeys of a domain the app has not
/// associated, and Dayline can't associate every self-hosted identity provider
/// (docs/cloudflare.md, "Any identity provider"). WebKit tells the app nothing about a
/// passkey request, so while the page shown is neither the server's, nor Cloudflare
/// Access's team domain, nor GitHub's (``AccessLoginCoordinator/isOwnSignInPage(_:of:)``),
/// the sheet offers to continue in the browser, where the app has that login. The page
/// stays usable: a password works in the sheet.
@Observable
@MainActor
final class AccessLoginController {
    /// One login in progress.
    struct Request: Identifiable {
        let id = UUID()
        let server: ServerAddress
        /// Replaced by ``restartInFreshSession()``; the web view is rebuilt on the new one.
        var dataStore: WKWebsiteDataStore
    }

    /// Something the sheet explains above the web view.
    enum Notice: Hashable {
        /// The chosen identity provider refuses to sign in inside an app's web view.
        case providerRefusesWebViews
        /// The login shows an identity provider's page, where a passkey can't be used in
        /// this web view: the sheet offers the browser.
        case identityProviderPage
    }

    /// Whether the sign-in has the Access login in the system browser to hand over to.
    let offersBrowser: Bool

    /// - Parameter offersBrowser: `true` where the login can go on in the system browser
    ///   (``AccessLoginWebResult/continueInBrowser``).
    init(offersBrowser: Bool = false) {
        self.offersBrowser = offersBrowser
    }

    /// "Continue in Browser" on the notice: ends the login here, so the sign-in goes on in
    /// the system browser.
    func continueInBrowser() {
        finish(.continueInBrowser)
    }

    /// The login the sheet shows; `nil` hides it.
    private(set) var request: Request?
    var notice: Notice?
    /// Incremented to send the web view back to the server's login page.
    private(set) var restartCount = 0

    @ObservationIgnored private var continuation: CheckedContinuation<AccessLoginWebResult, Never>?
    @ObservationIgnored private var stores: [ServerAddress: WKWebsiteDataStore] = [:]

    /// The ``AccessLoginPresenter`` the sign-in service and the account manager use.
    var presenter: any AccessLoginPresenter { AccessLoginPresenterBridge(controller: self) }

    func logIn(at server: ServerAddress, freshSession: Bool) async -> AccessLoginWebResult {
        guard !server.usesHTTP else { return .failed(.contract()) }
        finish(.cancelled)
        if freshSession { await discardSession(for: server) }
        let store = stores[server] ?? WKWebsiteDataStore.nonPersistent()
        stores[server] = store
        notice = nil
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            request = Request(server: server, dataStore: store)
        }
    }

    /// Ends the login in progress, if any, with `result` and closes the sheet.
    func finish(_ result: AccessLoginWebResult) {
        let waiting = continuation
        continuation = nil
        request = nil
        notice = nil
        waiting?.resume(returning: result)
    }

    /// Sends the web view back to the server's login page (after a refused provider).
    func restart() {
        notice = nil
        restartCount += 1
    }

    /// Starts the login in progress over in a fresh session, keeping the sheet open: the
    /// server's web data is discarded and the login page loads in a new, empty store, so
    /// another identity can log in. Nothing is taken from any other store.
    func restartInFreshSession() async {
        guard let server = request?.server else { return }
        await discardSession(for: server)
        // The login may have ended while the data was removed.
        guard request?.server == server else { return }
        let store = WKWebsiteDataStore.nonPersistent()
        stores[server] = store
        notice = nil
        request?.dataStore = store
    }

    func discardSession(for server: ServerAddress) async {
        guard let store = stores.removeValue(forKey: server) else { return }
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }
}

/// Lets non-isolated callers (the sign-in service, the account manager) run the login on
/// the main actor.
private struct AccessLoginPresenterBridge: AccessLoginPresenter {
    let controller: AccessLoginController

    func logIn(at server: ServerAddress, freshSession: Bool) async -> AccessLoginWebResult {
        await controller.logIn(at: server, freshSession: freshSession)
    }

    func discardSession(for server: ServerAddress) async {
        await controller.discardSession(for: server)
    }
}

extension View {
    /// Shows the Access login sheet while `controller` has a login in progress.
    func accessLoginSheet(_ controller: AccessLoginController?) -> some View {
        // Dismissing the sheet (a swipe, Escape) sets the item to nil: the login is cancelled.
        sheet(
            item: Binding(
                get: { controller?.request },
                set: { if $0 == nil { controller?.finish(.cancelled) } })
        ) { request in
            if let controller {
                AccessLoginSheet(controller: controller, request: request)
            }
        }
    }
}

/// The sheet: the web view, a Cancel button, progress while a page loads.
struct AccessLoginSheet: View {
    let controller: AccessLoginController
    let request: AccessLoginController.Request
    @State private var isLoading = true
    @Environment(\.locale) private var locale

    var body: some View {
        // The controller's request, so a fresh session (a new data store) shows at once.
        let current = controller.request.flatMap { $0.id == request.id ? $0 : nil } ?? request
        NavigationStack {
            AccessLoginWebView(request: current, controller: controller, isLoading: $isLoading)
                // A new data store needs a new web view (its configuration is fixed).
                .id(ObjectIdentifier(current.dataStore))
                .overlay {
                    if isLoading {
                        ProgressView()
                            .controlSize(.large)
                            .accessibilityLabel(Text("Loading the Cloudflare login…", tableName: "SignIn"))
                    }
                }
                .safeAreaInset(edge: .top) {
                    switch controller.notice {
                    case .providerRefusesWebViews:
                        AccessLoginProviderNotice { controller.restart() }
                    case .identityProviderPage:
                        AccessLoginBrowserNotice { controller.continueInBrowser() }
                    case nil:
                        EmptyView()
                    }
                }
                .navigationTitle(Text("Cloudflare Access", tableName: "SignIn"))
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button {
                            controller.finish(.cancelled)
                        } label: {
                            barButtonLabel(Text("Cancel", tableName: "SignIn"), systemImage: "xmark")
                        }
                        .accessibilityIdentifier("accessLogin.cancel")
                    }
                    ToolbarItem(placement: .primaryAction) {
                        let title = ErrorAction.signInWithAnotherAccount.title(locale: locale)
                        Button {
                            Task { await controller.restartInFreshSession() }
                        } label: {
                            Label(title, systemImage: "person.2")
                        }
                        .help(title)
                        .accessibilityIdentifier("accessLogin.anotherAccount")
                    }
                }
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 560, minHeight: 600, idealHeight: 720)
        #endif
        .accessibilityIdentifier("accessLogin")
    }
}

/// Explains that the chosen identity provider (Google) can't be used here.
struct AccessLoginProviderNotice: View {
    let onBack: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(
                    "Google doesn't allow signing in inside apps. Choose another way to sign in, for example a one-time PIN sent by email.",
                    tableName: "SignIn")
            } icon: {
                Image(systemName: "exclamationmark.triangle")
            }
            .fixedSize(horizontal: false, vertical: true)
            Button(action: onBack) {
                Text("Back to the Login Choices", tableName: "SignIn")
                    .onAccentLabel()
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("accessLogin.back")
        }
        .accessLoginNotice("accessLogin.providerNotice")
    }
}

/// Offers the system browser while the login shows an identity provider's page, where a
/// passkey can't be used in this web view (TF-1). The page stays usable under it.
struct AccessLoginBrowserNotice: View {
    let onContinue: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text("If this sign-in asks for a passkey, continue in your browser.", tableName: "SignIn")
            } icon: {
                Image(systemName: "person.badge.key")
            }
            .fixedSize(horizontal: false, vertical: true)
            Button(action: onContinue) {
                Text("Continue in Browser", tableName: "SignIn")
                    .onAccentLabel()
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("accessLogin.continueInBrowser")
        }
        .accessLoginNotice("accessLogin.browserNotice")
    }
}

extension View {
    /// A notice of the login sheet: floats over the login page, which scrolls under it.
    fileprivate func accessLoginNotice(_ identifier: String) -> some View {
        padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .controlSurface(in: .rect(cornerRadius: Radius.large))
            .padding(.horizontal)
            .padding(.vertical, 8)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(identifier)
    }
}

/// The `WKWebView` of one login.
@MainActor
struct AccessLoginWebView {
    let request: AccessLoginController.Request
    let controller: AccessLoginController
    @Binding var isLoading: Bool

    func makeCoordinator() -> AccessLoginCoordinator {
        AccessLoginCoordinator(request: request, controller: controller)
    }

    fileprivate func makeWebView(_ coordinator: AccessLoginCoordinator) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = request.dataStore
        let webView = WKWebView(frame: .zero, configuration: configuration)
        coordinator.attach(webView, isLoading: $isLoading)
        coordinator.loadLoginPage()
        return webView
    }
}

#if os(iOS)
extension AccessLoginWebView: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView { makeWebView(context.coordinator) }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.restartIfNeeded(controller.restartCount)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: AccessLoginCoordinator) {
        coordinator.detach()
    }
}
#else
extension AccessLoginWebView: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView { makeWebView(context.coordinator) }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.restartIfNeeded(controller.restartCount)
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: AccessLoginCoordinator) {
        coordinator.detach()
    }
}
#endif

/// Navigation policy, page-load progress and the cookie watch of one login.
@MainActor
final class AccessLoginCoordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKHTTPCookieStoreObserver {
    /// Google's sign-in host; Google refuses OAuth in embedded web views.
    static let refusingProviderHosts: Set<String> = ["accounts.google.com"]
    /// Hosts whose sign-in works in this web view: GitHub's password login.
    static let ownSignInHosts: Set<String> = ["github.com"]
    /// Cloudflare Access's team domains (`<team>.cloudflareaccess.com`): its login page and
    /// the one-time PIN.
    static let accessTeamDomain = "cloudflareaccess.com"

    /// `true` for a page of the login itself: the configured server, Cloudflare Access's
    /// team domain, or GitHub. Any other page is an identity provider's, whose passkey this
    /// web view can't use (TF-1, docs/cloudflare.md, "Any identity provider").
    static func isOwnSignInPage(_ url: URL, of server: ServerAddress) -> Bool {
        guard let host = url.host()?.lowercased() else { return true }
        return host == server.url.host()?.lowercased() || ownSignInHosts.contains(host)
            || host.hasSuffix("." + accessTeamDomain)
    }

    private let request: AccessLoginController.Request
    private let controller: AccessLoginController
    private weak var webView: WKWebView?
    private var isLoading: Binding<Bool>?
    private var restartCount = 0
    private var finished = false

    init(request: AccessLoginController.Request, controller: AccessLoginController) {
        self.request = request
        self.controller = controller
        restartCount = controller.restartCount
    }

    func attach(_ webView: WKWebView, isLoading: Binding<Bool>) {
        self.webView = webView
        self.isLoading = isLoading
        webView.navigationDelegate = self
        webView.uiDelegate = self
        request.dataStore.httpCookieStore.add(self)
    }

    /// The web view is gone (the sheet closed, or "Sign in with another account" built a new
    /// one): a cookie check or a failed load still under way never ends the login, which
    /// may by now be a newer one (audit VM-2).
    func detach() {
        finished = true
        request.dataStore.httpCookieStore.remove(self)
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
    }

    func loadLoginPage() {
        webView?.load(URLRequest(url: request.server.url))
    }

    func restartIfNeeded(_ count: Int) {
        guard count != restartCount else { return }
        restartCount = count
        loadLoginPage()
    }

    /// Follows the page the web view shows: offers the browser on an identity provider's
    /// page and takes the offer back on the login's own pages. Google's notice stays until
    /// its Back button; nothing is offered without the browser login.
    func showPage(_ url: URL) {
        guard !finished, controller.offersBrowser, controller.notice != .providerRefusesWebViews else { return }
        let notice: AccessLoginController.Notice? =
            Self.isOwnSignInPage(url, of: request.server) ? nil : .identityProviderPage
        if controller.notice != notice { controller.notice = notice }
    }

    // MARK: Cookie watch

    nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        Task { @MainActor [weak self] in await self?.checkCookies() }
    }

    private func checkCookies() async {
        guard !finished, let host = request.server.url.host() else { return }
        let cookies = await request.dataStore.httpCookieStore.allCookies()
        guard !finished, let token = LiveAccounts.accessToken(in: cookies, host: host) else { return }
        finished = true
        webView?.stopLoading()
        controller.finish(.token(token))
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async
        -> WKNavigationActionPolicy
    {
        guard let url = navigationAction.request.url else { return .cancel }
        switch url.scheme?.lowercased() {
        case "https":
            break
        case "about":
            return .allow
        default:
            // No plain http, no app or custom schemes: the login stays in this web view.
            return .cancel
        }
        if let host = url.host()?.lowercased(), Self.refusingProviderHosts.contains(host) {
            controller.notice = .providerRefusesWebViews
            isLoading?.wrappedValue = false
            return .cancel
        }
        if navigationAction.targetFrame == nil {
            // A link that opens a new window: keep it in this web view.
            webView.load(navigationAction.request)
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading?.wrappedValue = true
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        // The main frame shows a new page (redirects included): the provider's, or the
        // login's own again.
        if let url = webView.url { showPage(url) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading?.wrappedValue = false
        Task { await checkCookies() }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        failed(error)
    }

    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error
    ) {
        failed(error)
    }

    // MARK: WKUIDelegate

    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        webView.load(navigationAction.request)
        return nil
    }

    // MARK: Failures

    private func failed(_ error: any Error) {
        isLoading?.wrappedValue = false
        guard !finished, let appError = Self.appError(for: error) else { return }
        finished = true
        controller.finish(.failed(appError))
    }

    /// The taxonomy case for a failed page load, or `nil` when the load was only replaced
    /// (a new navigation, a stopped load or a cancelled policy decision).
    static func appError(for error: any Error) -> AppError? {
        let error = error as NSError
        if error.domain == NSURLErrorDomain {
            switch error.code {
            case NSURLErrorCancelled: return nil
            case NSURLErrorTimedOut: return .timeout()
            default: return .offline
            }
        }
        // WebKitErrorDomain 102: "Frame load interrupted" (a cancelled policy decision).
        if error.domain == "WebKitErrorDomain", error.code == 102 { return nil }
        return nil
    }
}
