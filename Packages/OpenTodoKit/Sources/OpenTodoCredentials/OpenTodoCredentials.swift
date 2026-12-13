// OpenTodoCredentials (WP-21): storage for the credentials of each server profile and
// account, and the parts of the Cloudflare Access login (mode B) that do not need WebKit.
//
// Parts:
// - `CredentialStore`: the OpenTodo API token and the Cloudflare Access credential
//   (`CF_Authorization` value plus its expiry) per account, with when each was first
//   accepted by the server. `KeychainCredentialStore` on Apple platforms
//   (`#if canImport(Security)`), `InMemoryCredentialStore` for tests and Linux.
// - `AccountID`: names one server profile and account; every credential item and the
//   account's local database are keyed by it.
// - `AccessTokenClaims`: reads `exp` from the Access JWT without verifying it.
// - `AccessLoginCookie`: picks the `CF_Authorization` cookie of the configured host, and
//   nothing else, from the login web view's own cookie store.
//
// The login web view itself (WKWebView with a non-persistent data store) lives in the app
// (App/Shared/SignIn/AccessLoginWebView.swift), because WebKit and SwiftUI are not
// available to this package's Linux build.
//
// Rules (docs/cloudflare.md, "Hard rules"): no credential is ever printed (every type here
// redacts its description), written anywhere but the Keychain, or read from a browser.
