<div align="center">

<img src="docs/assets/dayline-icon.png" width="128" height="128" alt="Dayline app icon">

# Dayline

**A thought becomes a task.**<br>
A native task app for iPhone, Mac and Apple&nbsp;Watch, made for your own [OpenTodo](https://open-todo.app/) server.

[![TestFlight public beta](https://img.shields.io/badge/TestFlight-public%20beta-0D96F6?logo=apple&logoColor=white)](https://testflight.apple.com/join/XfPDGUBB)
[![Website](https://img.shields.io/badge/website-dayline--todo.app-4A4BD8)](https://dayline-todo.app)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)
[![Platforms](https://img.shields.io/badge/platforms-iOS%20%7C%20macOS%20%7C%20watchOS%2026-lightgrey?logo=apple)](#requirements)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)](https://www.swift.org)
[![GitHub Sponsors](https://img.shields.io/badge/sponsor-GitHub%20Sponsors-EA4AAA?logo=githubsponsors&logoColor=white)](https://github.com/sponsors/Olli0103)
[![Buy Me a Coffee](https://img.shields.io/badge/Buy%20Me%20a%20Coffee-dayline-FFDD00?logo=buymeacoffee&logoColor=black)](https://buymeacoffee.com/dayline)

**[Website](https://dayline-todo.app)** · **[Join the public beta on TestFlight](https://testflight.apple.com/join/XfPDGUBB)** · **[What's new](https://dayline-todo.app/changelog)** · **[Support](https://dayline-todo.app/support)** · **[Sponsor](#support-the-project)**

</div>

Dayline is free and open source. It talks only to the OpenTodo server you sign in to: no account with us, no analytics, no ads. There is no WebView inside; every screen is native SwiftUI with Liquid Glass.

**Status: public beta.** Dayline is in an open beta on TestFlight for iPhone, Mac and Apple Watch. Install Apple's TestFlight app, then [open the invitation](https://testflight.apple.com/join/XfPDGUBB) and tap Accept. The [changelog](https://dayline-todo.app/changelog) lists what each build brings. It is not on the App Store yet.

## Screens

Real screens from the app. The tasks shown are invented demo data.

<p align="center">
  <img src="docs/assets/screens/iphone-today-light.webp" width="200" alt="Today on iPhone, light appearance: overdue tasks first, then today's tasks">
  <img src="docs/assets/screens/iphone-today-dark.webp" width="200" alt="Today on iPhone, dark appearance">
  <img src="docs/assets/screens/iphone-upcoming-light.webp" width="200" alt="Upcoming on iPhone with the week strip">
  <img src="docs/assets/screens/iphone-quickadd-dark.webp" width="200" alt="Quick Add on iPhone recognising a date, a priority and a project">
</p>
<p align="center">
  <img src="docs/assets/screens/mac-today-light.webp" width="560" alt="Dayline on the Mac: sidebar, Today list and task inspector, light appearance">
  <img src="docs/assets/screens/watch-today.webp" width="190" alt="Today on Apple Watch with overdue tasks">
</p>
<p align="center">
  <img src="docs/assets/screens/mac-upcoming-dark.webp" width="560" alt="Upcoming on the Mac, dark appearance">
</p>

## Features

What works in the current beta:

- **Today, Inbox, Upcoming, Projects, Search and Completed.** Overdue tasks come first and say in words how late they are. Upcoming shows the coming week with a week strip, plus the tasks you planned for This Week or Next Week. Projects show sections, colours, labels and counts.
- **Quick Add** that reads "Call the plumber tomorrow at 9 p1 #Home" with your server's own rules and highlights what it recognised before you save. Offline, it keeps the title as you typed it.
- **Task details:** notes, subtasks, priority, deadline, labels, and one "When" control for dates, times, parts of the day, This Evening and Someday.
- **Repeating tasks:** complete or skip the current occurrence; the server moves the series on, as in the web app.
- **Undo** after you change, complete or delete a task, with the detail saying what Undo will undo; swipe actions and context menus on iPhone.
- **Works offline.** Read, add, edit and complete tasks without a connection; Dayline syncs when you are back.
- **Reminders** from your server as local notifications, with Complete and Open actions. Location reminders (arrive and leave) that are set in OpenTodo alert you on iPhone.
- **Mac:** sidebar, list and inspector, a menu command and a key for everything, and a Quick Entry panel that floats over any app.
- **Apple Watch:** Today on your wrist, tick tasks off, dictate a new task into the Inbox. Changes wait on the Watch and sync later.
- **Shortcuts, Siri and Spotlight:** add, complete and open tasks from App Shortcuts; your tasks appear in Spotlight.
- **Cloudflare Tunnel and Access:** servers behind a tunnel work like any other; with Access, the login opens inside the app.
- **A first-run welcome** that lets you connect your server or try demo data first.
- **For every eye and hand:** Dynamic Type up to the largest sizes, VoiceOver labels and Reduce Motion. English and German.

Coming later:

- Widgets, a Control Center control, a Share extension and a Watch complication.
- Adding and changing location reminders in Dayline itself (today they are set in OpenTodo).
- Push notifications. Until then, reminders are scheduled on the device from synced data and refreshed in the background.
- Ramble: say a paragraph, get a list of tasks, on the device with Apple Intelligence.

## Requirements

- An [OpenTodo](https://open-todo.app/) server, your own or one you have access to. Dayline is tested against **OpenTodo v1.15**. You sign in with the server's address and an API token (OpenTodo › Settings › Integrations › API tokens).
- Servers behind a **Cloudflare Tunnel**, with or without **Cloudflare Access**, are supported.
- iPhone with **iOS 26**, Mac with **macOS 26**, Apple Watch with **watchOS 26** (paired with an iPhone running Dayline).

## How it works

- **Native, no WebView.** SwiftUI on iPhone, Mac and Apple Watch, with the system's Liquid Glass.
- **Your server is the source of truth.** Dayline runs no server of its own. It speaks OpenTodo's official [sync protocol](https://open-todo.app/developers/docs/sync/) and REST API.
- **Local-first.** The app keeps a local working copy (SQLite) and a durable queue of your changes, so every screen opens instantly and works offline. Changes are sent when a connection is back; the server's answer wins.
- **Watch through the iPhone.** The Watch gets a snapshot of Today from the iPhone and sends its changes back; they are kept until the iPhone confirms them.

## Privacy

Dayline collects no data. There are no analytics, no crash reporter, no advertising and no tracking. Your tasks stay on your devices and on the OpenTodo server you sign in to; your credentials stay in the Keychain. Full policy: [dayline-todo.app/privacy](https://dayline-todo.app/privacy).

## Build from source

You need a Mac with **Xcode 27.2** (at least 27.1) and Swift 6.

1. Clone this repository.
2. `cp Config/Example.xcconfig Config/Local.xcconfig`. For simulator builds you can leave it as it is; for a device, fill in your own bundle ID prefix and team. `Local.xcconfig` is untracked; never commit it.
3. Open `OpenTodo.xcodeproj` and run the `OpenTodo` scheme on an iPhone simulator or "My Mac", and `OpenTodoWatch` on a Watch simulator. Or from the command line:

   ```bash
   xcodebuild -project OpenTodo.xcodeproj -scheme OpenTodo -destination 'generic/platform=iOS Simulator' build
   ```

4. Run the package tests (works on Linux too, with a Swift 6 toolchain):

   ```bash
   cd Packages/OpenTodoKit && swift test
   ```

The app is called Dayline, but the Xcode project, targets and Swift modules keep the name **OpenTodo** (`OpenTodo` scheme, `OpenTodoKit` package). `OpenTodo.xcodeproj` is generated by [XcodeGen](https://github.com/yonaskolb/XcodeGen) from `project.yml` and committed, so a clean clone builds without extra tools. Only when targets, build settings or package products change, edit `project.yml`, run `xcodegen generate`, and commit both.

## Architecture

One Xcode project with a multiplatform app (iOS and macOS) and a companion watchOS app. All logic that isn't UI lives in the local Swift package [`Packages/OpenTodoKit`](Packages/OpenTodoKit), which builds and tests on Linux:

| Module | What it does |
|---|---|
| `OpenTodoModel` | Value types and the pure list rules (Today, Upcoming, counts, day start) |
| `OpenTodoAPI` | REST client for the OpenTodo API, with the error taxonomy |
| `OpenTodoCredentials` | Keychain storage for tokens and accounts |
| `OpenTodoPersistence` | Local SQLite store, migrations, observable queries |
| `OpenTodoSync` | The OpenTodo sync protocol: pull, push, outbox |
| `OpenTodoRepository` | The single interface the UI talks to |
| `OpenTodoFeatures` | View models shared by iPhone, Mac and Watch |
| `OpenTodoDesignSystem` | Colours, rows, chips and status surfaces |
| `OpenTodoWatchBridge` | Messages between iPhone and Watch |

More in [`docs/`](docs):

- [Architecture](docs/architecture.md): targets, modules, data flow, sync, Watch, notifications, error handling
- [Design brief](docs/design.md) and [UX concept](docs/ux-concept.md): what the app does and how it should feel on each device
- [Server contract](docs/server-contract.md): what the app relies on from the OpenTodo server, with sources
- [Cloudflare Tunnel and Access](docs/cloudflare.md): how the app reaches a server behind a tunnel
- [Roadmap](docs/roadmap.md): what is planned for users, also shown on the website
- [How we work](docs/workflow.md): branches, pull requests, CI
- [Releases](docs/release.md): changelog and export compliance
- [Website](website/README.md): dayline-todo.app, with the support page and privacy policy

## Contributing

Contributions are welcome: bug reports, ideas, fixes and translations. Please read [CONTRIBUTING.md](CONTRIBUTING.md) first; it explains how to build and test, how pull requests are named and checked, and the ground rules (no secrets, no real tasks, no server addresses; every UI string in English and German). Everyone taking part follows the [Code of Conduct](CODE_OF_CONDUCT.md). Found a security problem? Please report it privately, as described in [SECURITY.md](SECURITY.md).

## Contributors

<a href="https://github.com/Olli0103/dayline-todo/graphs/contributors">
  <img src="https://contrib.rocks/image?repo=Olli0103/dayline-todo" alt="Contributors">
</a>

## Star history

<a href="https://star-history.com/#Olli0103/dayline-todo&Date">
  <img src="https://api.star-history.com/svg?repos=Olli0103/dayline-todo&type=Date" alt="Star history chart" width="600">
</a>

## Support the project

Dayline is free: no price, no subscription, no ads. It's made in spare time, so if Dayline saves you time, you can support it:

- [GitHub Sponsors](https://github.com/sponsors/Olli0103)
- [Buy Me a Coffee](https://buymeacoffee.com/dayline)

Not in a position to give? Tell a friend who runs OpenTodo, or [tell us](https://dayline-todo.app/support) what you'd make better. That helps just as much.

## Built on OpenTodo

Dayline wouldn't exist without [OpenTodo](https://open-todo.app/), the free, open-source task manager you host yourself, made by the OpenTodo contributors ([OpenTodo on GitHub](https://github.com/OpenTodoApp/OpenTodo)). Its server keeps your tasks, its sync protocol keeps your devices in step, and its documentation is what Dayline is built from. Thank you to everyone who builds OpenTodo.

Dayline is an independent project and is not affiliated with OpenTodo. It is not made or reviewed by the OpenTodo project and contains no code from it. Apple, iPhone, Mac and Apple Watch are trademarks of Apple Inc.

## License

MIT. See [LICENSE](LICENSE).
