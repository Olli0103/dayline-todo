# Development

Start a branch from main and open a pull request. Read [Contributing](../CONTRIBUTING.md) and follow the [build instructions](../README.md#build-from-source). Use fictional data in test cases and screenshots.

## CI

GitHub-hosted Linux checks the Swift package, release tools, dependency pins and lint. Changes limited to website/, docs/ or README.md use only the scope, changelog and roadmap checks. Mixed changes run the complete suite. The GitHub-hosted Mac uses Xcode 27.2 for the Mac, iPhone and Watch builds, unit and UI tests and snapshot comparisons. The roadmap and changelog checks also run on every pull request. Maintainers approve workflow runs for outside contributors and review changes before merging.

## Performance

The performance tests measure; they assert no budget. They are skipped unless the test runner's environment has `OPENTODO_PERFORMANCE=1`, because a number taken on a busy machine says nothing and each test launches the app several times. They run on the app's fictional `large` data set with 2,750 tasks: 250 in the Inbox and in each of ten projects.

| What | Test | Metric |
|---|---|---|
| Launch to the first list | `PerformanceTests/testLaunchToToday`, `MacPerformanceTests/testLaunchToToday` | `XCTApplicationLaunchMetric` and the app's `LaunchToFirstList` signpost |
| Scrolling Today, the Inbox and a project with 250 tasks | `PerformanceTests/testScrollToday`, `testScrollInbox`, `testScrollProject` | Scroll deceleration signposts. A device reports hitches; a Simulator reports durations only. |
| Quick Add from the tap until text can be typed | `PerformanceTests/testOpenQuickAdd` | The app's `QuickAddToEditor` signpost |
| The Mac while idle | `MacPerformanceTests/testIdleWithWindow` | `XCTCPUMetric` over 30 s |

On an iPhone Simulator, with a destination of your own:

```bash
TEST_RUNNER_OPENTODO_PERFORMANCE=1 scripts/ci/xcodebuild.sh test -scheme OpenTodo -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:OpenTodoUITests/PerformanceTests
```

On the Mac, after `scripts/ci/mac-ui-tests.sh build`. The run takes over the keyboard and the mouse.

```bash
TEST_RUNNER_OPENTODO_PERFORMANCE=1 ONLY_TESTING=OpenTodoUITests/MacPerformanceTests scripts/ci/mac-ui-tests.sh test
```

These runs use a Debug build, because fixture data is compiled out of Release builds. They compare one revision with another on the same machine. They are not the app's speed on a device.

**Release builds on a device** are measured with Instruments and your own account or a local set of fictional tasks. The app's signposts are in the subsystem `OpenTodo`, category `Performance` (`App/Shared/LaunchSignpost.swift`, `App/Shared/QuickAdd/QuickAddSignpost.swift`):

- `LaunchToFirstList`, with `LaunchAccounts`, `LaunchConnect` and its parts inside it, and the event `LaunchFirstWindow`. Use the App Launch template for a cold launch, after a restart of the device, and for what happens before the app's own code runs. For a warm launch, terminate the app and open it again.
- `QuickAddToEditor`, from asking for Quick Add until its title field has the keyboard focus. On the Mac the popover does not always report its focus. Discard a run whose interval ends only when Quick Add closes.
- Scrolling hitches: the Animation Hitches template, in Today, the Inbox and a project with 250 tasks.
- Idle wake-ups on the Mac: Instruments, for example the System Trace template, with the window open and nothing happening. Sync work is started by `SyncScheduler` and `LiveUpdates`. Compare a run with the network off to tell it apart from UI updates.

No budgets are set yet. They follow the first measurements on real hardware. A report names the hardware class, the OS version, the build configuration, the size of the data set, the number of runs and the summary timings. Share the summary and keep raw traces private, because a trace can hold task titles.

## Development and releases

Development happens directly here. Start feature branches from the current main branch and use pull requests. The maintainer merges reviewed changes after the required checks pass.

TestFlight builds are prepared locally from a reviewed revision of main. The public checks require neither a signing team nor release credentials. Keep local signing configuration, keys, signed packages and raw diagnostic logs out of pull requests. The [release notes guide](release.md) explains the changelog format.
