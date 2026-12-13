import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoAPI

/// Wire mapping and list reads of sections and labels (WP-27). The JSON items are the
/// examples of the pinned schema (v1.15.0) for `GET /api/v1/sections` and
/// `GET /api/v1/labels`, plus synthetic edge cases.
@Suite("Sections and labels: wire mapping")
struct SectionLabelWireTests {
    /// The pinned schema's `getSections` example item.
    private static let schemaSection = """
        {"aisle":null,"color":null,"created_at":1794906000015,"flow_mode":"","icon":null,\
        "id":"00000000-0000-4000-8000-000000000003","name":"Next week","position":1794906000015,\
        "project_id":"00000000-0000-4000-8000-000000000002"}
        """

    /// The pinned schema's `getLabels` example item.
    private static let schemaLabel = """
        {"color":"#f59e0b","created_at":1794906000024,"id":"00000000-0000-4000-8000-000000000004",\
        "name":"outside","position":1794906000024}
        """

    @Test("The schema's section example maps to the model; unknown fields are ignored")
    func sectionExample() throws {
        let wire = try JSONDecoder().decode(WireSection.self, from: Data(Self.schemaSection.utf8))
        #expect(
            wire.model
                == ProjectSection(
                    id: "00000000-0000-4000-8000-000000000003", name: "Next week",
                    projectID: "00000000-0000-4000-8000-000000000002", position: 1_794_906_000_015))
    }

    @Test("The schema's label example maps to the model; the colour is kept as sent")
    func labelExample() throws {
        let wire = try JSONDecoder().decode(WireLabel.self, from: Data(Self.schemaLabel.utf8))
        #expect(
            wire.model
                == TaskLabel(
                    id: "00000000-0000-4000-8000-000000000004", name: "outside", color: "#f59e0b",
                    position: 1_794_906_000_024))
    }

    @Test("Tombstones, missing positions and odd colours")
    func edgeCases() throws {
        let section = try JSONDecoder().decode(
            WireSection.self,
            from: Data(#"{"id":"s","project_id":"p","created_at":5,"deleted_at":1765000000123,"color":7}"#.utf8))
        #expect(section.model.position == 5)
        #expect(section.model.name == "")
        #expect(section.model.color == nil)
        #expect(section.model.deletedAt == Date(timeIntervalSince1970: 1_765_000_000.123))
        #expect(section.model.isDeleted)

        let label = try JSONDecoder().decode(WireLabel.self, from: Data(#"{"id":"l","color":"berry_red"}"#.utf8))
        #expect(label.model == TaskLabel(id: "l", name: "", color: "berry_red", position: 0))
    }

    @Test("A section without project_id does not decode (it cannot be placed)")
    func sectionWithoutProject() {
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(WireSection.self, from: Data(#"{"id":"s","name":"Loose"}"#.utf8))
        }
    }

    @Test("Model → wire → model round trip")
    func roundTrip() throws {
        let section = ProjectSection(
            id: "s1", name: "Doing", projectID: "p1", position: 2_000, color: "#2f9e44",
            deletedAt: Date(timeIntervalSince1970: 1_765_000_000))
        let label = TaskLabel(id: "l1", name: "Errands", color: "#f59e0b", position: 1_000)
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        #expect(try decoder.decode(WireSection.self, from: encoder.encode(WireSection(section))).model == section)
        #expect(try decoder.decode(WireLabel.self, from: encoder.encode(WireLabel(label))).model == label)
    }

    @Test("Section list: GET /api/v1/sections, one malformed item skipped and reported")
    func sectionList() async throws {
        let body = #"{"sections":[\#(Self.schemaSection),{"id":"orphan","name":"No project"},"#
            + #"{"id":"s2","project_id":"p","name":"Later","position":3}]}"#
        let transport = StubTransport([Reply.json(200, body)])
        let list = try await makeClient(transport).sectionList()
        let request = try #require(transport.requests.first)
        #expect(request.method == .get)
        #expect(request.url.path == "/api/v1/sections")
        #expect(request.url.query == nil)
        #expect(list.items.map(\.id) == ["00000000-0000-4000-8000-000000000003", "s2"])
        #expect(list.skipped == [SkippedListItem(index: 1, id: "orphan", field: "project_id")])
    }

    @Test("Label list: GET /api/v1/labels")
    func labelList() async throws {
        let body = #"{"labels":[\#(Self.schemaLabel),{"name":"no id"}]}"#
        let transport = StubTransport([Reply.json(200, body)])
        let list = try await makeClient(transport).labelList()
        let request = try #require(transport.requests.first)
        #expect(request.url.path == "/api/v1/labels")
        #expect(request.url.query == nil)
        #expect(list.items.map(\.model.name) == ["outside"])
        #expect(list.skipped.map(\.id) == [nil])
    }

    @Test("A list body of the wrong shape is a contract error")
    func wrongShape() async throws {
        let transport = StubTransport([Reply.json(200, #"{"labels":{}}"#)])
        let error = await caught { _ = try await makeClient(transport).labelList() }
        #expect(error as? AppError == .contract())
    }
}
