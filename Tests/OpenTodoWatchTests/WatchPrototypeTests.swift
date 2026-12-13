#if DEBUG
import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoWatchBridge
import Testing
@testable import OpenTodoWatch

// The Debug-only fixture prototype (WP-14): its launch options, the fixture feed and the
// pretend iPhone. The prototype is what the owner and the UI checks run without an iPhone.

@Suite("Watch prototype launch options")
struct WatchPrototypeConfigurationTests {
    @Test("Without a prototype argument the app talks to the real iPhone app")
    func notRequestedByDefault() {
        #expect(!WatchPrototypeConfiguration.isRequested(in: ["OpenTodoWatch"]))
        // Arguments Xcode and the iPhone's UI tests pass are not prototype options.
        #expect(
            !WatchPrototypeConfiguration.isRequested(in: [
                "OpenTodoWatch", "-AppleLanguages", "(de)", "--fixtures", "-OpenTodoResetNavigation", "YES",
            ]))
    }

    @Test(
        "Each prototype argument starts the prototype",
        arguments: ["--prototype", "--simulate-phone-unreachable", "--simulate-empty-today", "--simulate-instant-sync"])
    func eachArgumentRequestsThePrototype(argument: String) {
        #expect(WatchPrototypeConfiguration.isRequested(in: ["OpenTodoWatch", argument]))
    }

    @Test("--prototype alone: iPhone reachable, a full Today, readable delays")
    func defaults() {
        let configuration = WatchPrototypeConfiguration(arguments: ["OpenTodoWatch", "--prototype"])
        #expect(configuration == WatchPrototypeConfiguration())
        #expect(configuration.isPhoneReachable)
        #expect(!configuration.isTodayEmpty)
        #expect(configuration.timing == .prototype)
    }

    @Test("The simulate arguments switch their option, each on its own")
    func simulateArguments() {
        let unreachable = WatchPrototypeConfiguration(arguments: ["app", "--simulate-phone-unreachable"])
        #expect(!unreachable.isPhoneReachable && !unreachable.isTodayEmpty && unreachable.timing == .prototype)
        let empty = WatchPrototypeConfiguration(arguments: ["app", "--simulate-empty-today"])
        #expect(empty.isPhoneReachable && empty.isTodayEmpty && empty.timing == .prototype)
        let instant = WatchPrototypeConfiguration(arguments: ["app", "--simulate-instant-sync"])
        #expect(instant.isPhoneReachable && !instant.isTodayEmpty && instant.timing == .instant)
        let all = WatchPrototypeConfiguration(arguments: [
            "app", "--simulate-phone-unreachable", "--simulate-empty-today", "--simulate-instant-sync",
        ])
        #expect(!all.isPhoneReachable && all.isTodayEmpty && all.timing == .instant)
    }

    @Test("The prototype's delays leave time to read each state; instant has none")
    func timing() {
        #expect(SimulatedSyncTiming.instant.receive == .zero && SimulatedSyncTiming.instant.sync == .zero)
        #expect(SimulatedSyncTiming.prototype.receive >= .seconds(1))
        #expect(SimulatedSyncTiming.prototype.sync >= .seconds(1))
    }
}

@Suite("Watch fixture feed")
struct WatchFixtureFeedTests {
    @Test("German fixtures for German, English for every other language")
    func languageForLocale() {
        #expect(WatchFixtureFeed.language(for: Locale(identifier: "de_DE")) == .german)
        #expect(WatchFixtureFeed.language(for: Locale(identifier: "de_CH")) == .german)
        #expect(WatchFixtureFeed.language(for: Locale(identifier: "de")) == .german)
        #expect(WatchFixtureFeed.language(for: Locale(identifier: "en_GB")) == .english)
        #expect(WatchFixtureFeed.language(for: Locale(identifier: "fr_FR")) == .english)
    }

    @Test("The snapshot is the fixture account's Today, built the way the iPhone builds it")
    func snapshotMatchesTodayBuckets() {
        let snapshot = WatchFixtureFeed.todaySnapshot(
            language: fixtureLanguage, now: referenceNow, calendar: referenceCalendar)
        #expect(snapshot == fixtureSnapshot())
        #expect(snapshot.generatedAt == referenceNow)
        #expect(!snapshot.isPlaceholder)

        let content = WatchTodayContent(
            snapshot: snapshot, queue: .init(), now: referenceNow, calendar: referenceCalendar)
        // The order within each list is tested in OpenTodoWatchBridgeTests.
        #expect(content.overdue.first?.id == Fixtures.SampleTask.electricityBill.id(fixtureLanguage))
        #expect(content.overdue.contains { $0.id == Fixtures.SampleTask.expenseReport.id(fixtureLanguage) })
        #expect(content.today.first?.id == plumberID)
        #expect(!content.allRows.contains { $0.id == Fixtures.SampleTask.prepareSlides.id(fixtureLanguage) })
    }

    @Test("German fixtures have German titles")
    func germanSnapshot() {
        let english = WatchFixtureFeed.todaySnapshot(
            language: .english, now: referenceNow, calendar: referenceCalendar)
        let german = WatchFixtureFeed.todaySnapshot(
            language: .german, now: referenceNow, calendar: referenceCalendar)
        #expect(german.items.count == english.items.count)
        #expect(german.items.map(\.title) != english.items.map(\.title))
    }

    @Test("--simulate-empty-today: an empty Today, not Waiting for iPhone")
    func emptySnapshot() {
        let snapshot = WatchFixtureFeed.todaySnapshot(
            language: fixtureLanguage, now: referenceNow, calendar: referenceCalendar, empty: true)
        #expect(snapshot.items.isEmpty)
        #expect(!snapshot.isPlaceholder)
        let content = WatchTodayContent(
            snapshot: snapshot, queue: .init(), now: referenceNow, calendar: referenceCalendar)
        #expect(content.isTodayEmpty)
        #expect(!content.isWaitingForPhone)
    }
}

@Suite("Pretend iPhone (prototype)")
@MainActor
struct SimulatedPhoneLinkTests {
    func makeModel(reachable: Bool) -> (WatchTodayModel, SimulatedPhoneLink) {
        let link = SimulatedPhoneLink(isPhoneReachable: reachable, timing: .instant)
        let store = WatchTodayStore.inMemory(
            snapshot: fixtureSnapshot(), calendar: referenceCalendar, now: { referenceNow })
        return (WatchTodayModel(store: store, link: link), link)
    }

    @Test("In range: a completion goes Saved on Watch, then Synced")
    func completeReachesSynced() async {
        let (model, _) = makeModel(reachable: true)
        model.complete(plumberID)
        #expect(model.content.row(for: plumberID)?.change == .savedOnWatch)
        #expect(model.content.row(for: plumberID)?.isCompleted == true)
        await waitUntil { model.content.row(for: plumberID)?.change == .synced }
        #expect(model.content.row(for: plumberID)?.change == .synced)
    }

    @Test("Out of range: the change stays Saved on Watch until the iPhone is back")
    func unreachableUntilReachable() async {
        let (model, link) = makeModel(reachable: false)
        #expect(!model.isPhoneReachable)
        model.complete(plumberID)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(model.content.row(for: plumberID)?.change == .savedOnWatch)
        link.setPhoneReachable(true)
        #expect(model.isPhoneReachable)
        await waitUntil { model.content.row(for: plumberID)?.change == .synced }
        #expect(model.content.row(for: plumberID)?.change == .synced)
    }

    @Test("A dictated task is synced too, and listed under Added to Inbox")
    func dictationReachesSynced() async {
        let (model, _) = makeModel(reachable: true)
        #expect(model.addFromDictation("Buy stamps"))
        let row = model.content.addedToInbox.first
        #expect(row?.item.title == "Buy stamps")
        await waitUntil { model.content.addedToInbox.first?.change == .synced }
        #expect(model.content.addedToInbox.first?.change == .synced)
    }
}
#endif
