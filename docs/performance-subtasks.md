# Subtask rows per commit (audit R6)

Measurement log for the change that stops every commit from reading all subtask rows again. The code is in `Packages/OpenTodoKit/Sources/OpenTodoPersistence/SubtaskRowsCache.swift`. The regression tests are `SubtaskRowsCacheTests` (statement count and scope, parity with the in-memory store and with a full read) and `LargeAccountPerformanceTests.completedHistoryPerCommit`.

## What changed

Before, `observeSubtaskRows()` read and decoded every subtask row in the account after each commit that touched `tasks`, `projects`, `pending_ops` or `reminders`. With `DatabasePool` that read runs on the writer connection, inside the commit, so `store.write` returned only after it. All windows share one observation through `SharedObservation`, so the cost was paid once per commit and not once per window.

Now the rows are kept on the writer connection while an observation runs. Temporary triggers name the parents whose rows a transaction may have changed. After the commit only those parents' children are read again, through `tasks_by_parent`, and merged in list order. A commit that names no parent reads no subtask row. A read on a reader connection, a read inside a transaction that named a parent, and the first read after a commit by another connection use the full query. A rollback only forgets the parents it named.

The triggers make every new prepare of an `INSERT` or `UPDATE` on `tasks`, `projects`, `pending_ops` or `reminders` compile them. That slowed bulk writes (the 35,000-task seed went from 12.4 s to 14.0 s). The task upsert and the outbox statements are therefore prepared once per connection (`cachedStatement`); the seed now takes 8.4 s.

## How to measure

```sh
DAYLINE_LARGE_ACCOUNT=1 swift test --package-path Packages/OpenTodoKit -j 2 \
  --filter "LargeAccountPerformanceTests/completedHistoryPerCommit"
```

- Run this one function on its own. Swift Testing runs a suite's tests in parallel, so a whole-suite run measures overlapping tests.
- Run nothing else on the host while measuring: no build, test, simulator or Xcode. Check with `uptime` and `pgrep -fl "swift-build|swift-test|xcodebuild|simctl"` before and after.
- The measurements used a local branch based on `5223eeb1`. To repeat the comparison on the integrated branch, run the command on `bc2bc53f` (benchmark only) and `d12681bd` (cache and prepared statements). Both integrated revisions also include the intervening background and sign-in changes. The original measurements below predate those integrations.
- Debug build, the default of `swift test`. No release numbers were taken.

Workload: one SQLite store (`DatabasePool`) with 35,000 completed tasks, 1,000 open tasks and 3,000 subtasks (three for every open task) in 200 projects, all synthetic. One `LiveRepository` has two subscribers to `subtaskRows()`, as two windows would have, plus two to `completedTaskCounts()` and one Completed › All page.

Scenarios, 100 single commits each (one `upsertTask` per `store.write`, one after the other):

| Scenario | Change |
|---|---|
| title edit | title of an open task that has subtasks |
| completion | completes an open task that has subtasks |
| independent title edit | title of a completed task without subtasks |
| subtask title edit | title of a subtask |
| subtask completion | completes a subtask |

Per commit the test records:

- **SQL**: SQLite's profile trace on every connection of the pool, reset before the commit and read after `store.write` returns. Statements are grouped by kind. The trace reports durations in whole milliseconds, so a sub-millisecond statement shows as 0 in p50/p95. The per-kind mean is summed over all commits and is precise enough.
- **commit**: wall-clock time of `store.write` (`ContinuousClock`). It includes the observations' reads on the writer after the commit.
- **both windows show it** (subtask scenarios only): from the start of the commit until both subscribers' latest value shows the change. It is measured by waiting on the value, without sleeps.

p50 and p95 are nearest-rank over the 100 commits of one run.

## Host

Apple M1 Max (10 cores), 64 GB, macOS 27.3 (26C62), Swift 6.4.2, Debug, `-j 2`. All runs used the same build cache.

## Results

Before: `cdb1d300`, 2 runs. Load average 2.5 to 3.7, no other build or test running.
After: `7ad6e143`, 3 runs. Load average 2.8 to 3.0, no other build or test running.

Ranges are over the runs, and each run had 100 commits per scenario.

### Subtask query

| Scenario | Before: queries, mean | After: queries, mean |
|---|---|---|
| title edit | 1 full, 19.4–19.6 ms | 0 |
| completion | 1 full, 19.6 ms | 0 |
| independent title edit | 1 full, 19.3–19.6 ms | 0 |
| subtask title edit | 1 full, 19.6–20.1 ms | 1 for the touched parent, 0.03–0.08 ms |
| subtask completion | 1 full, 19.6–19.7 ms | 1 for the touched parent, 0.04–0.09 ms |

Before, the profile showed p50 19–20 ms and p95 20–21 ms for the full query in every scenario. The audit had measured 22.00 and 21.05 ms. After, the touched-parents query shows 0 ms at p50 and 0–1 ms at p95, which is the trace's resolution.

### Commit and delivery

| Scenario | Before: commit p50 / p95 | After: commit p50 / p95 |
|---|---|---|
| title edit | 36.4–36.6 / 38.4–39.4 ms | 1.68–1.72 / 1.95–4.10 ms |
| completion | 36.2–36.4 / 38.7 ms | 1.63–1.67 / 1.70–1.96 ms |
| independent title edit | 36.3–36.5 / 37.5–38.8 ms | 1.75–1.84 / 1.95–2.23 ms |
| subtask title edit | 36.5–37.9 / 39.0–39.5 ms | 4.84–4.86 / 5.21–5.40 ms |
| subtask completion | 36.5–37.4 / 38.4–39.5 ms | 4.53–4.59 / 4.99–5.05 ms |

| Scenario | Before: both windows p50 / p95 | After: both windows p50 / p95 |
|---|---|---|
| subtask title edit | 38.5–40.1 / 41.7 ms | 6.63–6.72 / 7.35–7.49 ms |
| subtask completion | 38.0–39.0 / 40.0–41.3 ms | 5.84–5.93 / 6.47–6.66 ms |

### Statements per commit

| Scenario | Before | After |
|---|---|---|
| title edit | 38.51 | 37.51 |
| completion | 25.00 | 24.00 |
| independent title edit | 38.27 | 37.27 |
| subtask title edit | 38.28 | 39.28 |
| subtask completion | 25.00 | 26.00 |

A subtask read that finds rows also asks whether the outbox has ops (`SELECT EXISTS(SELECT 1 FROM pending_ops)`). Before, every commit ran the full query and that check, which is 2 statements. After, a commit without a named parent runs only `PRAGMA data_version`, 1 statement. A commit with a named parent runs `PRAGMA data_version`, the touched-parents query and the check, 3 statements.

### Rest of the large-account suite

`LargeAccountPerformanceTests/largeAccountReadsAndSync` was run on its own, with 2 runs per state on the quiet host. `TaskLists` does not observe subtask rows, so this test shows only the cost of the triggers and the cached statements on the write side.

| Measurement | Before (`cdb1d300`) | After (`7ad6e143`) |
|---|---|---|
| first sync, 85,250 ops | 8.61–8.69 s | 8.28–8.32 s |
| one-field sync | 16.7–18.8 ms | 16.7–18.7 ms |
| write to project stream delivery (full rows) | 26.9–27.5 ms | 27.5–27.9 ms |
| 1 / 2 windows, first | 63–67 / 65–67 ms | 64–65 / 65–67 ms |
| 1 / 2 windows, title delivery | 99.5–113 / 102–113 ms | 114–115 / 104–118 ms |
| offline outbox flush, 10,000 ops | 4.54–4.73 s | 3.91–3.93 s |
| seed of `completedHistoryPerCommit` | 12.4–12.6 s | 8.4–8.6 s |

The title delivery varies by more than 10 ms between runs of the same state, and two runs per state cannot separate a few milliseconds from that noise.

## Caveats

- Debug build only.
- SQL durations have a resolution of 1 ms. Commit and delivery times are wall clock.
- The first "subtask title edit" commit of every run takes 160–200 ms until both windows show it. Its commit time is normal, about 6 ms. It happens only in round 0, so it looks like a one-time warm-up in the test process, but that is not proven.
- Earlier runs with another build running on the host (load around 5) gave the same picture with more spread. They are not in the tables.

## Limits

- The first value of each observation still reads every subtask row, on a reader. Then a warm-up reads them all once on the writer, so that the first commit afterwards reads only what it touched.
- While observed, all subtask rows are kept in memory, as the observation's last value already was.
- After a commit that touches a subtask, the commit is about 3 ms slower than one that does not (Debug). Most of it is likely the filter and merge over all kept rows, which is O(n) in the number of subtask rows.
- A commit by another connection (another process on the same file) makes the next read a full read.
- `TaskTree` still rebuilds its index of all rows on the main actor for every value that changed. Loading child details only when a parent is expanded would need app changes and is not part of this work.
