// OpenTodoSync (Linux): the `SyncEngine` actor, which implements the OpenTodo sync
// protocol (upstream docs/sync.md and docs/build-a-client.md at v1.15.0; summary in
// docs/server-contract.md, section 5). It does not invent its own sync scheme.
//
// - `SyncEngine`: triggers, debounce and backoff, and the client loop of one run
//   (plan a request from the outbox, exchange, apply the answer, repeat while the server
//   has more or the outbox is not empty).
// - `OutboxBatchPlanner`: which outbox ops go into the next request.
// - `ExchangeApplier`: applies one answer in one LocalStore transaction (acks, refusals,
//   pulled ops by the winner rule, purges, memberships, rows, cursor, clock).
// - `RowMaterializer`: task and project rows from the field registers plus unconfirmed
//   local ops.
//
// What the engine deliberately does not do (decision D9 is open; see docs/architecture.md,
// "Sync"): merge Yjs note documents, project recurrence, recompute reminders, decrypt.
// Those fields are kept as registers, never interpreted and never lost.
