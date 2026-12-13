# OpenTodoKit

The local Swift package with all non-UI logic of OpenTodo for Apple. Modules and their dependency directions are described in [docs/architecture.md](../../docs/architecture.md#modules).

## Building the package

Requires Swift 6.0 or later (Swift 6 language mode, strict concurrency). Third-party dependencies: [GRDB](https://github.com/groue/GRDB.swift) (SQLite, used only by `OpenTodoPersistence`; on Linux it needs the system SQLite headers, `libsqlite3-dev`) and, for tests only, [swift-snapshot-testing](https://github.com/pointfreeco/swift-snapshot-testing) (iOS snapshot tests of `OpenTodoDesignSystem`).

```sh
cd Packages/OpenTodoKit
swift build
swift test
```

This works on Linux as well as macOS. Modules that need Apple frameworks (SwiftUI, Security, WatchConnectivity, …) must keep that code behind `#if canImport(…)` so the Linux build and CI stay green. Tests use Swift Testing.

## Contracts

`OpenTodoModel` (including `Command`), the `Repository` protocol in `OpenTodoRepository` and the message types in `OpenTodoWatchBridge` are shared contracts between lanes. Changes to them go through a pull request labelled `contract-change` and need the owner's review (docs/workflow.md).

Fields that mirror server data follow [docs/server-contract.md](../../docs/server-contract.md) (upstream OpenTodo v1.16.0) and name their wire field in the documentation comment. The API layer maps the wire format (snake_case keys, Unix-millisecond timestamps, `description` for notes, `labels` for label IDs).
