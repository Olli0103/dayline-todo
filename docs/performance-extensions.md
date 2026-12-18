# Today widget and Watch updates

These are synthetic SwiftPM Debug measurements on a Mac. They cover the data read
and projection only. WidgetKit rendering, real device memory limits and watchOS
energy use need separate measurements.

## Workloads

The widget builds two timeline entries for 50 tasks and three queued completions,
with zero or 500 pending shares of roughly 64 KB each. The Watch projects 50 tasks
for Today and 42 ahead, 20 completions and 500 queued dictations. A resend changes
delivery metadata while leaving the projected tasks unchanged.

Each row reports the range of three process medians. Each process runs one
scenario, with five widget samples, ten forecast or list samples, or three batches
of ten resends. Measurements were taken on the R7 branch from `7cbda6fa` before
integration. System load varied during the runs.

| Workload | Before | After |
| --- | ---: | ---: |
| Widget, no shares | 0.87–0.89 ms | 0.97–0.99 ms |
| Widget, 500 shares | 62.9–65.9 ms | 0.99–1.12 ms |
| Widget, 500 shares before migration | 62.9–65.9 ms | 3.1–3.5 ms |
| Watch forecast | 1,092–1,126 ms | 5.1–5.5 ms |
| Watch Today list | 149–151 ms | 2.4–2.6 ms |
| Watch, ten resends | 11.0–11.4 s | 11.3–12.1 ms |

With 500 shares the first widget projection increased peak physical footprint by
about 33.3 MB before separation, 0.4–0.5 MB after separation and 0.9–1.0 MB while
migration was pending. Running the old read path in the new build still cost
33.2–33.3 MB. With no shares the increase was about 0.7 MB before and 0.6–0.7 MB
after. Values below 1 MB are noisy. There was no clear Watch peak memory saving.

## Repeating a comparison

Run each filter separately on an idle Mac. The checked-in benchmark uses
`getrusage` on Darwin to report the increase in the process's maximum resident
set size since setup. An earlier peak can hide an allocation. This metric differs
from the interval footprint probe used for the table's original runs. Compare
only like metrics from the same setup.

```sh
DAYLINE_R7_BENCH=1 swift test --package-path Packages/OpenTodoKit -j 2 \
  --filter 'WidgetFootprintBenchmarks/timelineBeforeLargeShares\b'
DAYLINE_R7_BENCH=1 swift test --package-path Packages/OpenTodoKit -j 2 \
  --filter 'WidgetFootprintBenchmarks/timelineLargeShares\b'
DAYLINE_R7_BENCH=1 swift test --package-path Packages/OpenTodoKit -j 2 \
  --filter 'WatchForecastBenchmarks/forecast'
```

For upgrade testing, request the first widget timeline before opening the app,
then repeat after intake has migrated the queue. Check a locked restart, first
unlock, account change and the next account day. Measure the extension with
Instruments and check the actual time of the retry requested after 15 minutes.
On the Watch, repeat with pending dictations and an unchanged phone snapshot.
