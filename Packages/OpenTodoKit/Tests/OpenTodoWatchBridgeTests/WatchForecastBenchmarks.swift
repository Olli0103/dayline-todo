import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoWatchBridge

#if canImport(Darwin)
import Darwin
#endif

// Audit R7: what the Watch spends on its complication forecast and its Today list while many
// dictated tasks wait for the iPhone. In the normal suite a few dictations check that the
// measured paths agree; with DAYLINE_R7_BENCH=1 the workload runs and prints its numbers
// ("R7 watch …"). One scenario per process (`--filter`):
//
//     DAYLINE_R7_BENCH=1 swift test --package-path Packages/OpenTodoKit -j 2 \
//         --filter "WatchForecastBenchmarks/forecast"
//
// "forecast" and "list" measure the same calls before and after R7; "sendsWithoutInputs" is what
// the Watch's writer did before R7 (a forecast per change of the queue), "sends" what it does now.
//
// Synthetic data only. SwiftPM Debug on a Mac, not a Watch: compare runs of the same machine.

/// The resident footprint of this process and its peak since ``reset()`` (Darwin only).
private struct FootprintProbe {
    private(set) var start: UInt64 = 0

    #if canImport(Darwin)
    private typealias Reset = @convention(c) (pid_t) -> Int32
    private static let resetFunction: Reset? = {
        guard let symbol = dlsym(dlopen(nil, RTLD_NOW), "proc_reset_footprint_interval") else { return nil }
        return unsafeBitCast(symbol, to: Reset.self)
    }()

    private static func usage() -> rusage_info_v6 {
        var info = rusage_info_v6()
        withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                _ = proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0)
            }
        }
        return info
    }
    #endif

    mutating func reset() {
        #if canImport(Darwin)
        _ = Self.resetFunction?(getpid())
        start = Self.usage().ri_phys_footprint
        #endif
    }

    var peakIncrease: UInt64 {
        #if canImport(Darwin)
        let peak = Self.usage().ri_interval_max_phys_footprint
        return peak > start ? peak - start : 0
        #else
        0
        #endif
    }
}

private func milliseconds(_ duration: Duration) -> String {
    let (seconds, attoseconds) = duration.components
    return String(format: "%.2f ms", Double(seconds) * 1_000 + Double(attoseconds) / 1e15)
}

private func megabytes(_ bytes: UInt64) -> String {
    String(format: "%.2f MB", Double(bytes) / 1_048_576)
}

/// A Today of 50 tasks and a week ahead for ``account``, and a queue of `dictations` dictated
/// tasks still "Saved on Watch" plus 20 completions of Today's tasks.
struct ForecastWorkload {
    static let isBenchmark = ProcessInfo.processInfo.environment["DAYLINE_R7_BENCH"] == "1"
    static let account = "bench-account"
    static let dictationCount = isBenchmark ? 500 : 12
    static let repetitions = isBenchmark ? 10 : 2
    /// Resends, each changing nothing but send counts and retry times.
    static let sendRounds = isBenchmark ? 10 : 3
    static let sendRepetitions = isBenchmark ? 3 : 1

    let snapshot: TodaySnapshot
    var queue = WatchCommandQueue()

    init(dictations: Int) {
        var tasks: [TaskItem] = []
        for index in 0..<50 {
            let due: Due =
                switch index % 5 {
                case 0: .allDay(Times.today.adding(days: -1 - index % 3))
                case 1: .floating(Times.today, hour: 8 + index % 12)
                default: .allDay(Times.today)
                }
            tasks.append(
                TaskItem(
                    id: TaskID("bench-today-\(index)"), title: "Synthetic task \(index)", due: due,
                    completedAt: nil, createdAt: Times.at(-86_400)))
        }
        for day in 1...TodayAhead.sharedDays {
            for index in 0..<7 {
                tasks.append(
                    TaskItem(
                        id: TaskID("bench-ahead-\(day)-\(index)"), title: "Synthetic later task \(day).\(index)",
                        due: index.isMultiple(of: 2)
                            ? .floating(Times.today.adding(days: day), hour: 9 + index)
                            : .allDay(Times.today.adding(days: day)),
                        completedAt: nil, createdAt: Times.at(-86_400)))
            }
        }
        var snapshot = TodaySnapshot(
            at: Times.now, ahead: TodayAhead(tasks: tasks, through: Times.today.adding(days: TodayAhead.sharedDays)),
            calendar: Times.calendar, accountKey: Self.account)
        snapshot.order = TodaySnapshot.Order(series: "bench", number: 1)
        self.snapshot = snapshot
        for index in 0..<20 {
            queue.enqueue(
                .complete(
                    TaskID("bench-today-\(index * 2)"), id: CommandID("bench-complete-\(index)"),
                    issuedAt: Times.at(Double(index)), accountKey: Self.account),
                now: Times.now)
        }
        for index in 0..<dictations {
            queue.enqueue(
                .createFromDictation(
                    title: "Synthetic dictated task \(index)", taskID: TaskID("bench-dictated-\(index)"),
                    id: CommandID("bench-dictation-\(index)"), issuedAt: Times.at(Double(100 + index)),
                    accountKey: Self.account),
                now: Times.now)
        }
    }
}

@Suite("Watch forecast cost (audit R7)", .serialized)
@MainActor
struct WatchForecastBenchmarks {
    private func report(_ label: String, _ samples: [Duration], peak: UInt64, extra: String = "") {
        guard ForecastWorkload.isBenchmark else { return }
        let median = samples.sorted()[samples.count / 2]
        print(
            "R7 watch \(label): dictations \(ForecastWorkload.dictationCount), first \(milliseconds(samples[0])), "
                + "median \(milliseconds(median)) of \(samples.count), peak +\(megabytes(peak))\(extra)")
    }

    private func measure(_ label: String, repetitions: Int = ForecastWorkload.repetitions, _ body: () -> Void) {
        var probe = FootprintProbe()
        var samples: [Duration] = []
        var peak: UInt64 = 0
        for run in 0..<repetitions {
            if run == 0 { probe.reset() }
            let started = ContinuousClock.now
            body()
            samples.append(ContinuousClock.now - started)
            if run == 0 { peak = probe.peakIncrease }
        }
        report(label, samples, peak: peak)
    }

    @Test("One complication forecast from changed inputs")
    func forecast() {
        let workload = ForecastWorkload(dictations: ForecastWorkload.dictationCount)
        var made: WatchComplicationSnapshot?
        measure("forecast") {
            made = WatchComplicationSnapshot(
                snapshot: workload.snapshot, queue: workload.queue, now: Times.now, calendar: Times.calendar)
        }
        #expect(made?.days.count == TodayAhead.sharedDays + 1)
    }

    @Test("The Today list with many dictations")
    func list() {
        let workload = ForecastWorkload(dictations: ForecastWorkload.dictationCount)
        var content: WatchTodayContent?
        measure("list") {
            content = WatchTodayContent(
                snapshot: workload.snapshot.rebucketed(now: Times.now, calendar: Times.calendar), queue: workload.queue,
                now: Times.now, calendar: Times.calendar)
        }
        #expect(content?.addedToInbox.count == ForecastWorkload.dictationCount)
    }

    @Test("Resends change only send counts; the writer before R7 built the forecast for each")
    func sendsWithoutInputs() {
        var workload = ForecastWorkload(dictations: ForecastWorkload.dictationCount)
        let publisher = WatchComplicationPublisher(file: WatchComplicationFile(storage: InMemoryWatchBridgeStorage())) {}
        var outcomes: [WatchComplicationWrite] = []
        measure(
            "sends without inputs check (\(ForecastWorkload.sendRounds) rounds)",
            repetitions: ForecastWorkload.sendRepetitions
        ) {
            outcomes.removeAll()
            for round in 0..<ForecastWorkload.sendRounds {
                let now = Times.at(Double(round))
                _ = workload.queue.delivery(now: now, isPhoneReachable: true, force: true)
                outcomes.append(
                    publisher.publish(
                        WatchComplicationSnapshot(
                            snapshot: workload.snapshot, queue: workload.queue, now: now, calendar: Times.calendar),
                        now: now))
            }
        }
        #expect(outcomes.dropFirst().allSatisfy { $0 == .unchanged })
    }

    @Test("Resends change only send counts: since R7 the inputs say so before a forecast is made")
    func sends() {
        var workload = ForecastWorkload(dictations: ForecastWorkload.dictationCount)
        let publisher = WatchComplicationPublisher(file: WatchComplicationFile(storage: InMemoryWatchBridgeStorage())) {}
        var outcomes: [WatchComplicationWrite] = []
        var made = 0
        measure("sends (\(ForecastWorkload.sendRounds) rounds)", repetitions: ForecastWorkload.sendRepetitions) {
            outcomes.removeAll()
            for round in 0..<ForecastWorkload.sendRounds {
                let now = Times.at(Double(round))
                _ = workload.queue.delivery(now: now, isPhoneReachable: true, force: true)
                let inputs = WatchComplicationSnapshot.Inputs(
                    snapshot: workload.snapshot, queue: workload.queue, now: now, calendar: Times.calendar)
                outcomes.append(
                    publisher.publish(inputs, now: now) {
                        made += 1
                        return WatchComplicationSnapshot(inputs: inputs, now: now, calendar: Times.calendar)
                    })
            }
        }
        #expect(outcomes.dropFirst().allSatisfy { $0 == .unchanged })
        #expect(made == 1, "Only the first round made a forecast")
    }
}
