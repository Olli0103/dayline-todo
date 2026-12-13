# Cloudflare Tunnel and Access

The test server (and possibly production) is reachable only through a **Cloudflare Tunnel**. The app must work with that as a first-class setup, not as an edge case. This document defines what the client supports, how it detects each situation, and which server-side settings the owner controls. WP-05 verifies it on real devices; WP-15, WP-20 and WP-21 implement it.

## What the app sees

A tunnel publishes the OpenTodo server under a public HTTPS hostname on Cloudflare's edge. For the app this is a normal HTTPS endpoint. The difficulties come from what Cloudflare may put in front of it:

| Layer | Effect on a native client |
|---|---|
| **Tunnel only** | Works like any HTTPS server. Cloudflare returns its own error pages when the connector (`cloudflared`) is down. |
| **Cloudflare Access** application on the hostname | Every request needs a valid Access credential. Without one, Cloudflare answers with a redirect to `<team>.cloudflareaccess.com` or to `/cdn-cgi/access/login/…` on the same host, or with a login page, not with JSON. |
| **WAF / Bot Fight Mode / managed challenges** | Cloudflare may answer API calls with a browser challenge (HTML). A native app can't solve it. |
| **Edge limits** | Cloudflare answers HTTP 524 when the origin sends no response within 125 seconds (Proxy Read Timeout; only Enterprise can change it), and after 30 seconds without progress while sending to the origin (Proxy Write Timeout). With a tunnel, `cloudflared`'s own origin timeouts also apply; the shorter wins. Request bodies are limited to 100 MB on Free and Pro, 200 MB on Business. OpenTodo's own limits are far lower (4 MB per request, see server-contract.md), so body size never binds; time to first byte can, for example for the assistant's server-sent events. |

## Connection modes the app supports

Each server profile stores a **connection mode**. Sign-in detects the mode automatically and asks only when there is a choice. Credentials for every mode live in the Keychain per server and account, next to the OpenTodo API token. The OpenTodo token is always sent as well: Access protects the hostname, the token authenticates the user to OpenTodo.

| Mode | How the app authenticates to Cloudflare | Owner setup | Trade-offs |
|---|---|---|---|
| **A. Tunnel only** | Nothing extra. | None. | Simplest. The hostname is then protected only by the OpenTodo token. |
| **B. Access, interactive login** | The app opens the Access login in its own web view, with a separate, non-persistent data store per server profile. After login it takes the `CF_Authorization` token from that web view only. It never reads Safari or any other browser. It then sends it on every request as the `cf-access-token` header. Details: [Mode B in the app](#mode-b-in-the-app-wp-21). | None beyond the existing Access app. | Works with any identity provider and needs no policy change. The session expires after the Access app's session duration; background sync, widgets and intents then report "Sign in again" until the user logs in again. |
| **C. Access, service token entered by the user** | The user pastes a Client ID and Client Secret they created in Cloudflare Zero Trust. They are sent as the `CF-Access-Client-Id` and `CF-Access-Client-Secret` headers. | The owner adds a *Service Auth* policy for that token to the Access application. | Most robust for background sync, push-triggered refresh, widgets and the Watch path. The token is per user and device, can be revoked, and is **never bundled in the app**. |
| **D. Device enrolled in Cloudflare One (WARP)** | Nothing in the app. The device client satisfies the Access policy. | Device enrollment and policy in Zero Trust. | Transparent, but depends on the client app running on each device. Behaves like mode A in the app. |

**Decision D4 (owner, 2026-12-07): mode B only** on the test server: Access with interactive login. Modes C and D are not set up; the app still treats D like A. Mode C stays in the design but is not built or tested until the owner allows a Service Auth policy.

**Consequence for the probe:** with Access in front, even OpenTodo's unauthenticated `GET /api/v1/health` and `GET /api/v1/openapi.json` need the Access credential. The upstream iOS docs recommend letting Access bypass `/api/v1/health` and `/healthz`; **the owner decided (2026-12-07) to keep no bypass** (server-contract.md, Q13). Before sign-in the probe therefore sees `accessGate`, and the sign-in goes straight to the Access login; "server down" and "login needed" are told apart only after the login. The app does not depend on a bypass: if one is added later, the probe sees OpenTodo's health answer first, and the flow is the same from the Access login on.

## Hard rules
- **No bundled credentials.** No Cloudflare service token, Access secret or team-specific configuration ships inside the app.
- **No browser data.** The app never reads Safari or another browser's cookies. Mode B uses only the app's own web view data store, and that store is wiped on sign-out.
  - *Mode T (the system-browser login, #115):* T's login runs in the system browser's shared session, which the app's sign-out cannot wipe; the app still reads none of its cookies and takes the token only from Cloudflare's relay. Owner decision 2026-12-08 (#115, Q4): "Shared browser session (not private)." The web view path keeps the rule above unchanged.
- **No loosening without the owner.** The app never requires loosening the Access policy. Adding a Service Auth policy (mode C) or a WAF skip rule is the owner's decision, made in Cloudflare and documented here.
- **No credentials to the wrong host.** OpenTodo and Access credentials are sent only to the configured hostname. Redirects are handled manually; a redirect to `*.cloudflareaccess.com` or any other host is classified, not followed with credentials.
- **No credentials in logs.** Cloudflare credentials are never logged, and neither are `cf-ray` IDs together with personal data. A `cf-ray` ID alone may appear in diagnostics, because it helps when debugging with Cloudflare.
- **Mode T: the relay and the browser.** Receiving an end-to-end encrypted token from Cloudflare's relay sends no credential to another host (owner decision 2026-12-08, #115, Q1). The app sends the relay `login.cloudflareaccess.org` only a public key made for that one login, keeps only the application token and drops the global session token at once (Q2). The login runs in the system browser's shared session (Q4), which the app's sign-out cannot wipe; the app reads none of its cookies and takes the token only from the relay. See "Mode T in the app" below.

## Detection signals (used by the API layer's error taxonomy)

| Situation | Signal | Error case |
|---|---|---|
| Access wants a login | 302/303 to `*.cloudflareaccess.com` (recorded in WP-05: the 302 also carries `WWW-Authenticate: Cloudflare-Access resource_metadata=…`), or 302 to the **same host** under `/cdn-cgi/access/login/<host>?kid=…&meta=…&redirect_url=<path>` (recorded on the test server for every path, `/api/v1/health`, `/healthz` and `/api/v1/openapi.json` included, with `content-type: text/html`, `cache-control: private, max-age=0, no-store, …`, the same `WWW-Authenticate` header and no `cf-mitigated`; fixture `access-gate-same-host`), 401/403 with that header, or an HTML response from the Access login page, where JSON was expected | `accessGate` |
| Access credential expired or revoked | Previously working credential now gets the `accessGate` response. "Previously working" is persisted: the Keychain item records when the server first accepted it, so this holds across launches | `accessExpired` → "Sign in again" (keeps drafts and queue) |
| Access denies this identity | 403 from Access (HTML, not an OpenTodo JSON error, without `WWW-Authenticate: Cloudflare-Access`; whether the denial page carries that header is still to be recorded in WP-05) | `accessDenied` → explains that the account has no access |
| Browser challenge | Response header `cf-mitigated: challenge`, or a challenge HTML page | `challenge` → tells the owner to add a WAF skip rule for API paths (see below) |
| Tunnel or origin down | HTTP 530 / Cloudflare error 1033, or 502/503/504 with a Cloudflare HTML error page | `tunnelUnavailable` → "Server not reachable right now", retry with backoff, data stays local |
| Edge timeout | HTTP 524 | `timeout`; retry. Long operations must be split or polled. |
| OpenTodo rejects the token | 401 with an OpenTodo JSON error body | `unauthorized` / `expired` |

**`cf-ray` alone does not mean Cloudflare generated the response.** Every response through the tunnel carries `server: cloudflare` and `cf-ray`, including genuine OpenTodo JSON errors. Classify by content type plus a successful decode of OpenTodo's error envelope `{"error":{"code","message"}}`; HTML or an undecodable body is Cloudflare (server-contract.md › 401 and 403).

WP-05 records the exact responses of the real test server for each row, captured on a real device, and updates this table.

## Owner checklist for the Cloudflare side
Read from the Cloudflare dashboard by the owner on 2026-12-07 (test server). No hostname, e-mail, team or account name is recorded here.

- [x] Hostname for the test server; the connector runs reliably (the app shows `tunnelUnavailable` otherwise). The tunnel is healthy; the origin settings live in the owner's local `cloudflared` configuration.
- [x] Access application on the hostname: **yes**, one self-hosted application for the whole hostname (no path). Session duration **24 hours**. Identity providers: GitHub, Google and one-time PIN. Instant Auth is off, so Access shows its provider chooser. One Allow policy (an e-mail rule). **No service tokens**: a Service Auth policy (mode C) is not set up (D4).
  - A second Access application on the `/mcp` path has a Bypass policy. It is the owner's MCP route; the app never uses it.
  - Cookie settings: HTTP Only **off**, Binding Cookie **off**, SameSite not set. `CF_Authorization` is therefore visible in the web view's cookie store, and its value alone works as `cf-access-token` (no `CF_Binding` cookie is needed). The app still reads it only from its own non-persistent store. Whether the value alone keeps working with Binding Cookie on is unknown; the owner can answer by trying it.
- [x] Bot Fight Mode / Super Bot Fight Mode off; no WAF custom rules and no rate-limit rules. **Browser Integrity Check is on**, so the app never strips or blanks the `User-Agent`: API requests send URLSession's default (`<app>/<version> CFNetwork/… Darwin/…`), the login web view sends WebKit's own.
- [x] No caching of API responses: there are no cache rules and no page rules.
- [ ] Ramble uploads stay under the plan's body limit; the first byte of every response, including the assistant's server-sent events, arrives within 125 seconds (OpenTodo has no polling endpoint for assistant turns; a 524 means the turn is repeated, which is safe because a turn writes nothing).
- [ ] The live-updates stream (`GET /api/v1/sync/events`, server-sent events with a ping every 25 s, issue #159) gets through the tunnel and Access as a stream, not buffered: Settings › Sync shows "Live updates: Connected" within about 25 s in the foreground, and a change made in the web app appears on the iPhone within seconds. The request carries the same credentials as every other one. If it stays "Not connected", the app falls back to polling every 30 s on its own (docs/architecture.md, "Live updates").
- Push: nothing to check for v1. APNs push is not planned for v1 (#6 and #26 closed as not planned; upstream registration accepts only a browser session, work-packages.md › Blocked on upstream). Reminders are local notifications scheduled on the device from the synced reminders, so they need nothing from the tunnel (docs/architecture.md, "Notifications"). Changes made elsewhere arrive over the live-updates stream, whose owner check is the item above.
- [x] Decide whether Access may bypass `/api/v1/health` and `/healthz`: **no bypass** (owner, 2026-12-07). The probe sees `accessGate` before sign-in; the app does not design around a bypass.
- [ ] CI integration tests (WP-25) use a **separate** service token stored only as a CI secret, scoped to the demo account's hostname. **Needs an owner decision:** a service token needs a Service Auth policy, which D4 does not allow on the test server ("mode B only"); see [acceptance/m2.md](acceptance/m2.md) › Blocked on.

## Mode B in the app (WP-21)
How the app implements the interactive Access login. Code: `App/Shared/SignIn/AccessLoginWebView.swift` (the web view), `OpenTodoFeatures/SignIn/LiveSignInService.swift` (the flow), `AccountManager.swift` and `AccountSession.swift` (accounts), and `OpenTodoCredentials` (Keychain, cookie and JWT helpers).

**Sign-in.** Server address → probe (`GET /api/v1/health` without credentials) → `accessGate` → the Access login sheet → probe again with the Access credential (now OpenTodo's health and version) → the OpenTodo API token → `GET /api/v1/me` with both → the token must have scope `full` and must not be workspace-limited (`otw_…` tokens are refused before any request; a `403 token_restricted` or `insufficient_scope` from `/me` is shown as "needs full access") → both credentials go to the Keychain → signed in. Every failure maps to a sign-in state of WP-15 (`accessDenied`, `tunnelUnavailable`, `challenge`, `unauthorized`, `insufficientScope`, `serverTooOld`, …).

**The login sheet.** A `WKWebView` in a sheet loads `https://<configured host>/`, and Access redirects it to its login.
- **Data store:** each server profile gets its own `WKWebsiteDataStore.nonPersistent()`. Apple: "Creates a new data store object that stores website data in memory, and doesn't write that data to disk. … Use a nonpersistent data store to implement private browsing in your web view." ([WebKit › WKWebsiteDataStore › nonPersistent()](https://developer.apple.com/documentation/webkit/wkwebsitedatastore/nonpersistent())) The default store and Safari's cookies are never touched.
- **Cookie:** the sheet watches only that store's `httpCookieStore` with a `WKHTTPCookieStoreObserver` ("To detect when the webpage changes a cookie, install a cookie observer using the add(_:) method", [WebKit › WKHTTPCookieStore](https://developer.apple.com/documentation/webkit/wkhttpcookiestore)), and reads it again after each page load. It takes `CF_Authorization` only when the cookie's domain is the configured host (exactly, or `.<host>`); the Access team domain's cookie of the same name is never taken. The value's JWT `exp` is stored as the credential's expiry. It is read without verifying the signature, because Access verifies it.
- **Sending:** the value goes out only as the `cf-access-token` header, and only on requests to the configured host. The transport never follows redirects; a 3xx is classified, never followed with credentials. Nothing is injected into the web view: no token, no header, no cookie.
- **Identity providers:** the one-time PIN flow (e-mail entry, then code entry) and GitHub run inside the sheet. **Google refuses OAuth in embedded web views** (its `disallowed_useragent` error). So a navigation to Google's sign-in is stopped, and the sheet says to choose another method, with a button back to the provider chooser, instead of showing Google's error or hanging. Only `https` pages load. The `User-Agent` stays WebKit's default (Browser Integrity Check is on).
- **Google and GitHub in the system browser** ("mode T", #115) is the second login path behind the same `AccessLoginPresenter` protocol; the sign-in step offers it first, and this sheet stays for the one-time PIN and for GitHub (owner, Q7). See "Mode T in the app" below.

**Expiry.** The Access session lasts the application's session duration (24 hours on the test server). When a request that used a previously accepted Access credential gets the Access gate again, the API layer reports `accessExpired`. The app then:
- marks the account "Sign in again";
- pauses its transport, so no request leaves the device and sync, refresh and App Intents stop without retrying against the gate;
- keeps drafts and the outbox.

"Sign in again" runs only the Access login, in the same per-server store, and checks the result with `/me` and the account's OpenTodo token: the one its requests carry, read from the Keychain only when none is loaded, so a Keychain that kept nothing or cannot be read right now does not look like a rejected token. The token is kept. Sync then resumes and resends what failed. At launch, a stored Access credential whose `exp` has passed is treated the same way, before any request. If Access denies the identity that logged in (`accessDenied`), the banner offers "Sign in with another account": the same re-login in a fresh session, after the server's web view store was emptied, so another identity can log in. The login sheet also has that button, which starts over in a new, empty store without closing the sheet. Either way only the app's own store is used, never browser cookies, and the check follows no redirect.

Three things keep "Sign in again" from ending where it started:
- **The ended session's cookie is not a login.** The per-server store of this launch may still hold the `CF_Authorization` cookie of the session that ended. A value whose JWT `exp` has passed is never taken (`AccessLoginCookie.value(in:host:notExpiredAt:)`). If the login still hands back the credential that stopped working and Access turns it down again, the login runs once more in a fresh session (`AccountManager.reauthenticateAccess`).
- **The login sheet is shown from the topmost sheet.** While the flow that renews the token is open, its sheet presents the Access login; the window below shows one sheet at a time and would only queue it (`SignInGate`).
- **The wait is bounded.** The web view login ends as `timeout`, with Retry, after 10 minutes without a result, like the login in the system browser (`TimeLimitedAccessLogin`).

**Sign-out.** After the warning about unsent changes, sync stops and the repository closes. Then these are deleted: the account's OpenTodo token and Access credential, the server's web view data store (`removeData(ofTypes:modifiedSince:)` with all types), and the account's data folder: its local database, the Quick Add draft, the Mac's Quick Entry draft and the iPhone's ledger of Watch commands.

**Keychain.** Each account and credential is a generic-password item (service `OpenTodo credentials`), with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`. Background sync and intents must read the items while the device is locked, and the credentials never leave the device through backups or iCloud Keychain. The access group comes from the build setting `OPENTODO_KEYCHAIN_ACCESS_GROUP`; empty means the app's default group, so no Team-ID entitlement is needed. On macOS the data protection keychain is used; a Debug build signed without a team falls back to the login keychain (TN3137), a Release build never does and reports the missing entitlement instead (architecture.md, "Authentication and access" › Storage).

## Mode T in the app (#115)
The Access login in the system browser, with Cloudflare's `cloudflared` token handover. The owner allowed the handover on 2026-12-08 and decided on 2026-12-10 to build it. The handover is not documented by Cloudflare; how it works, and the check against the hard rules: [research/access-system-browser.md](research/access-system-browser.md) › 1 and 3. Code: `OpenTodoFeatures/SignIn/BrowserLogin/` (`AccessHandover`, `BrowserAccessLogin`), `OpenTodoCredentials/NaCl/` (the NaCl box) and `App/Shared/SignIn/WebAuthenticationBrowser.swift` (the browser).

**Sign-in.** At the Access step the user picks "Continue with Google or GitHub" (the system browser) or "Sign In with Email Code" (the web view of mode B). Both return the same application token; the probe with it, `/me`, the Keychain, expiry and sign-out are mode B's. One login:
1. **The server's Access application:** `HEAD` of the server address with `cf-access-metadata-request: true` and no credential. The answer's `cf-access-metadata` JWT names the application's AUD tag; its `type` must be `match` and its `hostname` the configured host. Its signature is not checked (the app contacts no other host for keys; a wrong AUD only makes the login fail). Without it, the `kid` of the same-host login redirect is read (not followed).
2. **The browser:** a fresh key pair (X25519, from the system's secure random source, never stored or reused), then `ASWebAuthenticationSession` opens `https://<host>/cdn-cgi/access/cli?aud=…&edge_token_transfer=true&redirect_url=https://<host>?aud=…&token=<public key>&token=<public key>`: public values only. `send_org_token=true` is left out (Q2: try without it first). The browser talks to Access, the team domain and Google or GitHub; the app sees none of it.
3. **The relay:** the app long-polls `https://login.cloudflareaccess.org/transfer/<public key>` (FedRAMP accounts: `login.fed.cloudflareaccess.org`) with no cookie and no credential, through a transport that keeps no cookies and follows no redirect. A 200 carries base64 of a nonce and a NaCl box (X25519, XSalsa20, Poly1305), sealed to the app's key by Cloudflare's key in the `service-public-key` header. The app opens it and keeps only `app_token`; `org_token` is never decoded into a string and the plaintext buffer is overwritten. A plaintext that is no JSON object is taken as the bare application token (the answer without `send_org_token` is not known yet).
4. **Done:** the app ends the browser session itself and continues with the token like mode B.

**The NaCl box** is the app's own (owner, Q5: no third-party package): `Curve25519` (TweetNaCl's ladder), `Salsa20` (Salsa20/20, HSalsa20, XSalsa20) and `Poly1305` (the 26-bit "donna" layout), checked against RFC 7748 (5.2, 6.1), RFC 8439 (2.5.2) and NaCl's `box`, `box2`, `core1`, `core2` and `onetimeauth` vectors (`Tests/OpenTodoCredentialsTests/NaClBoxTests.swift`).

**How a login ends.**
- The token arrives: the browser closes, and on the Mac Dayline comes to the front.
- The user closes the browser: the relay gets 5 more seconds, then the login is cancelled. On the Mac, "Open Browser Again" shows the same page again while the app waits, and Cancel ends it.
- No token after 10 minutes (`cloudflared`'s 10 polls of 60 seconds): `timeout`. Access denying the identity shows only in the browser, so it ends this way too.
- The relay fails 3 times in a row: `offline` or `server`. An answer that doesn't open: `contract`. The metadata request keeps its own classification (`offline`, `tunnelUnavailable`, `challenge`, …); a server without an Access application is `contract`.

**Browser session.** Shared (owner, Q4): the browser's own Google or GitHub session is reused, and the app's sign-out does not remove it (it is the browser's, not the app's). "Sign in again" runs where the account last signed in (the account record keeps the route, no secret). "Sign in with another account" uses a private browser session (`prefersEphemeralWebBrowserSession`) for that one login, so the shared session does not log the same identity in again.

**What the Access application needs.** Nothing changes in Cloudflare. With **Allow automatic cloudflared authentication** off (the default), Access shows its approval page after the identity provider's login and the user confirms it in the browser; with it on, that page is skipped. The flow works either way. Whether it is on for the test server's application is the owner's to read in the dashboard (#115, Q3); the app does not depend on it.

## Effects on other parts of the app
- **Sign-in (design brief, flow 1):** server URL → probe → detect mode A/B/C → the matching step → OpenTodo token.
- **Background work (sync, notification-triggered refresh, App Intents, widgets):** these can't show a login. In mode B with an expired session they stop and mark the account "Sign in again"; nothing is dropped. The account's transport stays paused until the user signs in again, so no request is sent against the gate.
- **Watch:** never talks to Cloudflare; it goes through the iPhone, so no Cloudflare credentials are needed there.
- **Extensions:** they use the shared Keychain access group (`OPENTODO_KEYCHAIN_ACCESS_GROUP`, which needs the Keychain Sharing entitlement and so a Team ID, D2). They read credentials but never start a login.
