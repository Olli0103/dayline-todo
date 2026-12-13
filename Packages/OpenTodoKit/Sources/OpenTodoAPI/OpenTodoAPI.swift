// OpenTodoAPI (Linux): the HTTP client for the OpenTodo REST and sync endpoints, with
// every failure classified into `AppError` (docs/architecture.md, docs/cloudflare.md).
//
// Parts:
// - `OpenTodoClient`: typed endpoints (health and version check, tasks, projects, sync),
//   retries per `RetryPolicy`, credentials per `AuthProvider`.
// - `HTTPTransport`: the seam tests stub; `URLSessionTransport` never follows redirects
//   and stores no cookies.
// - `ResponseClassifier`: response or transport error -> `AppError`, `OpenTodoRefusal`,
//   success, or a same-origin redirect to follow once.
// - `AuthProvider`: `OpenTodoTokenAuth` + `CloudflareAccessAuth`, composed, attached only
//   for the configured origin. `Secret`, `HTTPHeaders`, `HTTPRequest` and `HTTPResponse`
//   print redacted.
// - `ServerVersion` / `ServerCompatibility`: lenient version parsing, floor 1.6.0,
//   tested baseline 1.15.0.
// - Wire types (`WireTask`, `WireProject`, `NewTask`, `TaskPatch`, sync envelope) and
//   their mapping to the model.
//
// Decision (WP-20, server-contract.md Q11): the client is HAND-WRITTEN over URLSession
// with Codable wire types. swift-openapi-generator was tried and not adopted.
//
// Evidence (Linux, Swift 6.4.3, 2026-12-07): swift-openapi-generator 1.14.4 with
// swift-openapi-runtime 1.13.4 and swift-openapi-urlsession 1.4.0, the pinned v1.15.0
// schema (OpenAPI 3.1.1, 1.8 MB) and an operationId filter (getHealth, getMe, getTasks,
// getTasksById, postTasks, patchTasksById, deleteTasksById, getProjects, postSync).
// It accepts 3.1.1 and the file size and builds (85 s cold, about 5,600 generated lines),
// but:
// 1. It skips every `anyOf: [{$ref}, {type: null}]` property with "Schema "null" is not
//    supported": the generated `Task`, create and PATCH bodies have no `due` at all (also
//    no `location`, `origin`, `split_from`). The client could neither read nor write due
//    dates without editing the pinned schema, which must stay byte-identical.
// 2. Generated bodies encode optionals with `encodeIfPresent`, so a PATCH cannot send
//    `null` (clearing `project_id`, `parent_id`, `due`, reopening via `completed_at`).
// 3. `priority` becomes a frozen enum of 1...4, so one unexpected value fails the whole
//    response; the contract requires ignoring unknown values.
// 4. `GET /api/v1/tasks` has no query parameters in the schema; they would be hand-added
//    anyway, as would the whole Cloudflare classification and redirect handling, which
//    the generated client and its URLSession transport do not provide.
// 5. It adds ten packages (generator, runtime, transport, OpenAPIKit, Yams,
//    swift-argument-parser, swift-algorithms, swift-collections, swift-http-types,
//    swift-numerics) for nine operations.
// The hand-written client covers the few endpoints of server-contract.md section 4 with
// no new dependency. The pinned `openapi.yaml` stays the reference: wire names and types
// here follow it, and it stays excluded from the target.
