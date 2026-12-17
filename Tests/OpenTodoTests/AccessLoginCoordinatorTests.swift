import Foundation
import OpenTodoFeatures
import Testing
import WebKit
@testable import OpenTodo

/// A web view that is gone never finishes a login (audit VM-2): "Sign in with another
/// account" builds a new web view on a new data store, and a cookie check of the old one
/// that was still running must not end the new login with the old identity's token.
/// Invented host and token only.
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
}
