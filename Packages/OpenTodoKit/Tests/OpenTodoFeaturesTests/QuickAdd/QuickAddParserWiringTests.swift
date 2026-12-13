import Foundation
import OpenTodoAPI
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoRepository
import Testing

@Suite("Quick Add parser wiring (issue #350)")
@MainActor
struct QuickAddParserWiringTests {
    @Test("The Settings switch disables both parsers")
    func recognitionOff() async throws {
        let transport = ParseTransport()
        let repository = try liveRepository(transport: transport)
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: QuickAddRecognitionPreference.key)
        let model = QuickAddModel(
            repository: repository,
            projects: ProjectsModel(repository: repository, status: StatusModel(repository: repository)),
            store: InMemoryQuickAddDraftStore(), parsing: QuickAddRecognition.parser(for: repository),
            recognitionEnabled: { QuickAddRecognitionPreference.isEnabled(in: defaults) })

        model.title = "Review tomorrow p2"
        await model.parseNow()

        #expect(await transport.calls == 0)
        #expect(model.tokens.isEmpty && model.due == nil && model.priority == TaskItem.defaultPriority)
        #expect(model.savedTitle == model.title)
    }

    @Test("A live repository reads on the device offline; the next server answer wins for the words it read")
    func primaryFailureAndRecovery() async throws {
        let transport = ParseTransport()
        let repository = try liveRepository(transport: transport)
        let model = QuickAddModel(
            repository: repository,
            projects: ProjectsModel(repository: repository, status: StatusModel(repository: repository)),
            store: InMemoryQuickAddDraftStore(), parsing: QuickAddRecognition.parser(for: repository),
            parseDelay: .seconds(60))
        model.title = "Review tomorrow p2"
        await model.parseNow()

        #expect(await transport.calls == 1)
        #expect(model.tokens.map(\.text) == ["tomorrow", "p2"])
        #expect(model.due != nil && model.priority == 2 && model.savedTitle == "Review")

        await transport.reconnect()
        await model.parseNow()

        // The server reads "tomorrow" its own way; "p2", which it left alone, is the device's
        // (issue #427: merge, do not replace).
        #expect(await transport.calls == 2)
        #expect(model.tokens.map(\.text) == ["tomorrow", "p2"])
        #expect(model.due == .allDay(year: 2030, month: 1, day: 2) && model.priority == 2)
        #expect(model.savedTitle == "Review")
    }

    @Test("On this device only: the server is never asked")
    func onDeviceOnly() async throws {
        let transport = ParseTransport()
        await transport.reconnect()
        let repository = try liveRepository(transport: transport)
        let model = QuickAddModel(
            repository: repository,
            projects: ProjectsModel(repository: repository, status: StatusModel(repository: repository)),
            store: InMemoryQuickAddDraftStore(),
            parsing: QuickAddRecognition.parser(for: repository, mode: { .onDevice }), parseDelay: .seconds(60))
        model.title = "Review tomorrow p2"
        await model.parseNow()

        #expect(await transport.calls == 0)
        #expect(model.tokens.map(\.text) == ["tomorrow", "p2"])
        #expect(model.due != .allDay(year: 2030, month: 1, day: 2) && model.priority == 2)
    }

    @Test("The device's choice of where to recognise is stored and defaults to Automatic")
    func recognitionMode() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(QuickAddRecognitionMode.current(in: defaults) == .automatic)
        defaults.set(QuickAddRecognitionMode.onDevice.rawValue, forKey: QuickAddRecognitionMode.key)
        #expect(QuickAddRecognitionMode.current(in: defaults) == .onDevice)
        defaults.set("something else", forKey: QuickAddRecognitionMode.key)
        #expect(QuickAddRecognitionMode.current(in: defaults) == .automatic)
    }

    @Test("Fixture and demo repositories use only the local parser", arguments: [false, true])
    func fixtureOnly(workspaceScoped: Bool) async throws {
        let fixture = FixtureRepository(projects: [], tasks: [])
        let repository: any Repository = workspaceScoped ? scoped(fixture) : fixture
        let parser = QuickAddRecognition.parser(for: repository)

        #expect(parser is LocalQuickAddParser)
        let result = try #require(await parser.parse("Review p2"))
        #expect(result.tokens.map(\.value) == [.priority(2)])
    }

    private func liveRepository(transport: ParseTransport) throws -> WorkspaceScopedRepository {
        let url = try #require(URL(string: "https://example.invalid"))
        let server = try #require(ServerConfiguration(baseURL: url))
        let client = OpenTodoClient(server: server, transport: transport, auth: NoAuth())
        return scoped(LiveRepository(store: InMemoryLocalStore(), client: client))
    }

    private func scoped(_ repository: any Repository) -> WorkspaceScopedRepository {
        WorkspaceScopedRepository(
            base: repository, selection: WorkspaceSelection(account: "test", store: InMemoryWorkspaceChoiceStore()))
    }

    private actor ParseTransport: HTTPTransport {
        private(set) var calls = 0
        private var isOffline = true

        func reconnect() { isOffline = false }

        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            #expect(request.url.path == "/api/v1/quick-add/parse")
            calls += 1
            if isOffline { throw URLError(.notConnectedToInternet) }
            return HTTPResponse(
                statusCode: 200, headers: ["Content-Type": "application/json"],
                body: Data(
                    (#"{"title":"Review p2","fields":{"due":{"date":"2030-01-02"}},"#
                        + #""chips":[{"kind":"due","text":"x","start":7,"end":15}]}"#).utf8),
                url: request.url)
        }
    }
}
