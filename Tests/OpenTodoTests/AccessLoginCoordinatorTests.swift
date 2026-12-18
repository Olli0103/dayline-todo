import Foundation
import OpenTodoFeatures
import Testing
import WebKit
@testable import OpenTodo

/// A web view that is gone never finishes a login (audit VM-2): "Sign in with another
/// account" builds a new web view on a new data store, and a cookie check of the old one
/// that was still running must not end the new login with the old identity's token.
/// While the login is on an identity provider's page, the sheet offers the browser, where
/// a passkey works (TF-1). Invented hosts and token only.
@MainActor
struct AccessLoginCoordinatorTests {
    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }

    /// A login in progress whose data store holds the host's Access cookie.
    private func loginWithCookie(
        _ controller: AccessLoginController
    ) async throws -> (Task<AccessLoginWebResult, Never>, AccessLoginController.Request) {
        let server = try ServerAddress(parsing: "todo.example.test")
        let login = Task { await controller.logIn(at: server, freshSession: false) }
        try await waitFor { controller.request != nil }
        let request = try #require(controller.request)
        let cookie = try #require(
            HTTPCookie(properties: [
                .name: "CF_Authorization", .value: "invented-token", .domain: "todo.example.test", .path: "/",
                .expires: Date().addingTimeInterval(3_600),
            ]))
        await request.dataStore.httpCookieStore.setCookie(cookie)
        return (login, request)
    }

    /// The setup itself: an attached web view's cookie check ends the login with the token.
    @Test func attachedWebViewFinishesWithTheToken() async throws {
        let controller = AccessLoginController()
        let (login, request) = try await loginWithCookie(controller)
        let coordinator = AccessLoginCoordinator(request: request, controller: controller)
        coordinator.cookiesDidChange(in: request.dataStore.httpCookieStore)
        #expect(await login.value == .token(Secret("invented-token")))
    }

    @Test func detachedWebViewNeverFinishesTheLogin() async throws {
        let controller = AccessLoginController()
        let (login, request) = try await loginWithCookie(controller)
        let coordinator = AccessLoginCoordinator(request: request, controller: controller)

        // The sheet rebuilds the web view: the old coordinator is detached first.
        coordinator.detach()
        coordinator.cookiesDidChange(in: request.dataStore.httpCookieStore)
        // Long enough for the cookie check to read the store and decide.
        try await Task.sleep(for: .milliseconds(500))
        #expect(controller.request?.id == request.id)

        controller.finish(.cancelled)
        #expect(await login.value == .cancelled)
    }

    // MARK: Continue in Browser (TF-1)

    @Test(
        "The login's own pages: the server, Cloudflare Access's team domain and GitHub",
        arguments: [
            ("https://todo.example.test/", true),
            ("https://TODO.example.test/cdn-cgi/access/authorized", true),
            ("https://team.cloudflareaccess.com/cdn-cgi/access/login/todo.example.test", true),
            ("https://github.com/login/oauth/authorize", true),
            ("https://id.example.test/login", false),
            ("https://todo.example.test.id.example.test/", false),
            ("https://notcloudflareaccess.com/", false),
            ("https://cloudflareaccess.com.example.test/", false),
        ])
    func ownSignInPages(url: String, isOwn: Bool) throws {
        let server = try ServerAddress(parsing: "todo.example.test")
        let page = try #require(URL(string: url))
        #expect(AccessLoginCoordinator.isOwnSignInPage(page, of: server) == isOwn)
    }

    @Test func noticeOffersTheBrowserOnAnIdentityProvidersPage() async throws {
        let controller = AccessLoginController(offersBrowser: true)
        let server = try ServerAddress(parsing: "todo.example.test")
        let login = Task { await controller.logIn(at: server, freshSession: false) }
        try await waitFor { controller.request != nil }
        let coordinator = AccessLoginCoordinator(request: try #require(controller.request), controller: controller)
        let accessPage = try #require(URL(string: "https://team.cloudflareaccess.com/cdn-cgi/access/login"))
        let providerPage = try #require(URL(string: "https://id.example.test/login"))

        coordinator.showPage(accessPage)
        #expect(controller.notice == nil)
        coordinator.showPage(providerPage)
        #expect(controller.notice == .identityProviderPage)
        // Back on Access's page (the provider sent the user back, or Back was used).
        coordinator.showPage(accessPage)
        #expect(controller.notice == nil)

        coordinator.showPage(providerPage)
        controller.continueInBrowser()
        #expect(await login.value == .continueInBrowser)
        #expect(controller.request == nil)
        #expect(controller.notice == nil)
    }

    @Test func noticeNeedsTheBrowserLoginAndLeavesGooglesNotice() async throws {
        let server = try ServerAddress(parsing: "todo.example.test")
        let providerPage = try #require(URL(string: "https://id.example.test/login"))

        let withoutBrowser = AccessLoginController()
        let first = Task { await withoutBrowser.logIn(at: server, freshSession: false) }
        try await waitFor { withoutBrowser.request != nil }
        AccessLoginCoordinator(request: try #require(withoutBrowser.request), controller: withoutBrowser)
            .showPage(providerPage)
        #expect(withoutBrowser.notice == nil, "no browser login to offer")
        withoutBrowser.finish(.cancelled)
        _ = await first.value

        let controller = AccessLoginController(offersBrowser: true)
        let second = Task { await controller.logIn(at: server, freshSession: false) }
        try await waitFor { controller.request != nil }
        controller.notice = .providerRefusesWebViews
        AccessLoginCoordinator(request: try #require(controller.request), controller: controller)
            .showPage(providerPage)
        #expect(controller.notice == .providerRefusesWebViews, "Google's notice stays until Back")
        controller.finish(.cancelled)
        _ = await second.value
    }
}
