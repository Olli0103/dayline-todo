import Foundation
import OpenTodoModel
import Testing

/// The manual order (upstream docs/sync.md v1.15.0, "Manual order") and the structure
/// planner's rules that do not need a store (issue #320).
@Suite("Manual order and structure planning")
struct StructureTests {
    private func items(_ positions: [Double], readOnly: Set<String> = []) -> [ManualOrder.Item] {
        positions.enumerated().map { index, position in
            let id = "i\(index)"
            return ManualOrder.Item(id: id, position: position, isWritable: !readOnly.contains(id))
        }
    }

    @Test("A step writes the midpoint between the new neighbours, or 1,000 beyond the last one")
    func midpointAndEdges() {
        let list = items([1_000, 2_000, 3_000])
        #expect(ManualOrder.plan(list, moving: "i0", .down) == [.init(id: "i0", position: 2_500)])
        #expect(ManualOrder.plan(list, moving: "i0", .bottom) == [.init(id: "i0", position: 4_000)])
        #expect(ManualOrder.plan(list, moving: "i2", .top) == [.init(id: "i2", position: 0)])
        #expect(ManualOrder.plan(list, moving: "i2", .index(1)) == [.init(id: "i2", position: 1_500)])
        #expect(ManualOrder.plan(list, moving: "i0", .up) == nil, "Already first")
        #expect(ManualOrder.plan(list, moving: "x", .up) == nil, "Not in the list")
    }

    @Test("A drop next to a neighbour: before or after it, whatever the hidden items between")
    func beforeAndAfter() {
        let list = items([1_000, 2_000, 3_000, 4_000])
        #expect(ManualOrder.plan(list, moving: "i3", .before("i1")) == [.init(id: "i3", position: 1_500)])
        #expect(ManualOrder.plan(list, moving: "i0", .after("i2")) == [.init(id: "i0", position: 3_500)])
        #expect(ManualOrder.plan(list, moving: "i0", .after("i3")) == [.init(id: "i0", position: 5_000)])
        #expect(ManualOrder.plan(list, moving: "i1", .before("i2")) == nil, "Already there")
        #expect(ManualOrder.plan(list, moving: "i1", .before("gone")) == nil)
    }

    @Test("Ties sort by ID; without a distinct midpoint the window grows and the moved item comes first")
    func renumbersWindow() throws {
        let list = items([5, 5, 5])
        let plan = try #require(ManualOrder.plan(list, moving: "i2", .index(1)))
        #expect(plan.first?.id == "i2", "The moved item's change comes first")
        let positions = Dictionary(uniqueKeysWithValues: (list.map { ($0.id, $0.position) }))
            .merging(plan.map { ($0.id, $0.position) }) { $1 }
        let order = ManualOrder.sorted(positions.map { ManualOrder.Item(id: $0.key, position: $0.value) }).map(\.id)
        #expect(order == ["i0", "i2", "i1"])
    }

    @Test("Read-only items bound the window; when both sides are read-only nothing fits")
    func readOnlyBounds() {
        let blocked = items([5, 5, 5], readOnly: ["i0", "i1"])
        #expect(ManualOrder.plan(blocked, moving: "i2", .index(1)) == nil)
    }

    @Test("Undo writes the previous values back in reverse order; a created entity goes to the trash")
    func inverse() {
        let now = Date(timeIntervalSince1970: 1_000)
        let writes = [
            FieldWrite(.label, "l", "name", .string("a"), previous: nil),
            FieldWrite(.label, "l", "deleted_at", .null, previous: nil),
            FieldWrite(.task, "t", "labels", .strings([]), previous: .strings(["l"])),
        ]
        #expect(StructurePlanner.inverse(of: writes, now: now) == [
            FieldWrite(.task, "t", "labels", .strings(["l"]), previous: .strings([])),
            FieldWrite(.label, "l", "deleted_at", .milliseconds(1_000_000), previous: .null),
        ])
    }

    @Test("Roles: owners and admins edit a project, editors its sections, viewers nothing; unknown shared roles read as viewer")
    func rights() {
        #expect(ProjectRights.personal.canEditProject && ProjectRights.personal.canDeleteProject)
        let admin = ProjectRights(role: "admin", isShared: true)
        #expect(admin.canEditProject && admin.canEditSections && !admin.canDeleteProject)
        let editor = ProjectRights(role: "editor", isShared: true)
        #expect(!editor.canEditProject && editor.canEditSections)
        let viewer = ProjectRights(role: "viewer", isShared: true)
        #expect(!viewer.canEditProject && !viewer.canEditSections)
        #expect(!ProjectRights(role: nil, isShared: true).canEditSections)
    }

    @Test("A new label takes the first unused hue, else the hue of the clock")
    func labelColour() {
        #expect(StructurePalette.newLabelColor(used: [], now: .now) == "#ef4444")
        #expect(StructurePalette.newLabelColor(used: ["#ef4444"], now: .now) == "#f97316")
        let all = Set(StructurePalette.labelColors)
        #expect(StructurePalette.newLabelColor(used: all, now: Date(timeIntervalSince1970: 0.005)) == "#14b8a6")
    }

    @Test("Append IDs and text follow the append route's rules")
    func appendRules() throws {
        #expect(NoteAppend.isValidID("a-1_B"))
        #expect(!NoteAppend.isValidID(""))
        #expect(!NoteAppend.isValidID("a b"))
        #expect(!NoteAppend.isValidID(String(repeating: "a", count: 65)))
        #expect(NoteAppend.isValidID(NoteAppend.generateID()))
        #expect(throws: NoteAppendError.emptyText) { try NoteAppend.validated(" \n") }
        #expect(throws: NoteAppendError.tooLong) { try NoteAppend.validated(String(repeating: "x", count: 20_001)) }
        #expect(try NoteAppend.validated("Hi") == "Hi")
    }
}
