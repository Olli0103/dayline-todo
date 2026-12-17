import Foundation
import Observation
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// The one clock of a window's rows: a step per minute, and none within a minute.
@Suite("Minute clock")
@MainActor
struct MinuteClockTests {
    /// A wall clock that a sleep moves on, and how long each sleep was.
    private final class Time: Sendable {
        private let state: Mutex<(date: Date, sleeps: [Duration])>

        init(_ date: Date) { state = Mutex((date, [])) }

        var date: Date {
            get { state.withLock { $0.date } }
            set { state.withLock { $0.date = newValue } }
        }
        var sleeps: [Duration] { state.withLock { $0.sleeps } }

        /// Sleeps at once `limit` times, then ends the clock's run.
        func sleep(_ duration: Duration, limit: Int) throws {
            try state.withLock { state in
                guard state.sleeps.count < limit else { throw CancellationError() }
                state.sleeps.append(duration)
                state.date += Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
            }
        }
    }

    /// 11:00:00 on some day: a full minute.
    private let minute = Date(timeIntervalSinceReferenceDate: 795_000_000 - 795_000_000.0.truncatingRemainder(dividingBy: 60))

    @Test("It steps at each full minute, however far into a minute it starts")
    func steps() async {
        let time = Time(minute + 42.5)
        let clock = MinuteClock(time: { time.date }, sleep: { try time.sleep($0, limit: 3) })
        #expect(clock.now == minute + 42.5)
        await clock.run()
        #expect(time.sleeps == [.seconds(17.5), .seconds(60), .seconds(60)])
        #expect(clock.now == minute + 180)
    }

    @Test("Within a minute nothing changes, so no row is drawn again")
    func withinMinute() async {
        let time = Time(minute + 10)
        let clock = MinuteClock(time: { time.date }, sleep: { _ in throw CancellationError() })
        let changes = Mutex(0)
        withObservationTracking {
            _ = clock.now
        } onChange: {
            changes.withLock { $0 += 1 }
        }
        time.date = minute + 59
        await clock.run()
        #expect(clock.now == minute + 10)
        #expect(changes.withLock { $0 } == 0)

        time.date = minute + 60
        await clock.run()
        #expect(clock.now == minute + 60)
        #expect(changes.withLock { $0 } == 1)
    }

    @Test("A window back in front after hours, and a clock set back, step at once")
    func catchesUp() async {
        let time = Time(minute)
        let clock = MinuteClock(time: { time.date }, sleep: { _ in throw CancellationError() })
        time.date = minute + 9 * 3_600 + 5
        await clock.run()
        #expect(clock.now == minute + 9 * 3_600 + 5)
        time.date = minute - 3_600
        await clock.run()
        #expect(clock.now == minute - 3_600)
    }

    @Test("The wait is never zero, also on the minute itself")
    func wait() {
        #expect(MinuteClock.untilNextMinute(after: minute) == .seconds(60))
        #expect(MinuteClock.untilNextMinute(after: minute + 59.999) == .seconds(0.01))
    }
}
