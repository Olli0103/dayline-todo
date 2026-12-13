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

    @Test("A live repository falls back offline and uses the next successful server answer")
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

        #expect(await transport.calls == 2)
        #expect(model.tokens.isEmpty && model.due == nil && model.priority == TaskItem.defaultPriority)
        #expect(model.savedTitle == model.title)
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
                body: Data(#"{"title":"Review tomorrow p2","fields":{},"chips":[]}"#.utf8), url: request.url)
        }
    }
}
