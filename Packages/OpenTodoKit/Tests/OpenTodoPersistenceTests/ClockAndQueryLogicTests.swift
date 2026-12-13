import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence

@Suite("Hybrid clock, winner rule and query rules")
struct ClockAndQueryLogicTests {
    @Test("The clock never goes backwards and stays ahead of received timestamps")
    func hybridClock() {
        var clock = HybridClock()
        let t0 = Date(unixMilliseconds: 1_000_000)
        #expect(clock.tick(now: t0) == 1_000_000)
        #expect(clock.tick(now: t0) == 1_000_001)  // same millisecond
        #expect(clock.tick(now: Date(unixMilliseconds: 10)) == 1_000_002)  // device clock went back
        clock.observe(2_000_000)
        #expect(clock.tick(now: t0) == 2_000_001)
        clock.observe(5)  // older timestamps change nothing
        #expect(clock.last == 2_000_001)
        clock.offset = 5_000_000
        #expect(clock.tick(now: t0) == 6_000_000)
    }

    @Test("Winner rule: higher ts wins; on a tie the bytewise greater device wins")
    func winnerRule() {
        func register(_ ts: Int64, _ device: String) -> FieldRegister {
            FieldRegister(entity: .task("t"), field: "title", value: Data(), ts: ts, device: device)
        }
        #expect(register(2, "a").wins(over: register(1, "z")))
        #expect(!register(1, "z").wins(over: register(2, "a")))
        #expect(register(1, "b").wins(over: register(1, "a")))
        #expect(!register(1, "a").wins(over: register(1, "b")))
        #expect(!register(1, "a").wins(over: register(1, "a")))
        #expect(register(1, "a").wins(over: register(1, "B")))  // bytewise: "a" (0x61) > "B" (0x42)
    }

    @Test("Device IDs are well-formed and unique")
    func deviceID() {
        let a = SyncCheckpoint.makeDeviceID()
        let b = SyncCheckpoint.makeDeviceID()
        #expect(a != b)
        #expect(Identifier<OpTag>(a).isWellFormed)
        #expect(a.utf8.count <= 64)
    }

    @Test("Sync state: failure beats refusal beats pending")
    func syncState() {
        #expect(QueryLogic.syncState(from: []) == .synced)
        #expect(QueryLogic.syncState(from: [.pending]) == .notSynced)
        #expect(QueryLogic.syncState(from: [.pending, .rejected(reason: "forbidden")]) == .rejected(reason: "forbidden"))
        #expect(QueryLogic.syncState(from: [.failed(.offline), .rejected(reason: "x"), .pending]) == .failed(.offline))
    }

    @Test("FTS queries quote every word as a prefix term")
    func ftsQuery() {
        #expect(QueryLogic.ftsQuery("oat milk") == "\"oat\"* \"milk\"*")
        #expect(QueryLogic.ftsQuery("  Küche, (bad) \"quote\" OR NOT ") == "\"Küche\"* \"bad\"* \"quote\"* \"OR\"* \"NOT\"*")
        #expect(QueryLogic.ftsQuery(" -*- ") == nil)
        #expect(QueryLogic.searchTerms("Über-Weisung") == ["uber", "weisung"])
    }

    @Test("Dates are kept at millisecond precision")
    func millisecondPrecision() {
        let date = Date(timeIntervalSince1970: 1_773_223_200.123_456)
        #expect(date.millisecondPrecision.unixMilliseconds == 1_773_223_200_123)
        #expect(date.millisecondPrecision == Date(unixMilliseconds: 1_773_223_200_123))
        let task = TaskItem(id: "t", title: "x", completedAt: date, createdAt: date, syncState: .notSynced)
        #expect(task.normalizedForStorage.createdAt == date.millisecondPrecision)
        #expect(task.normalizedForStorage.syncState == .synced)
    }
}
