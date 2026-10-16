import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class PlannedStatusTests: XCTestCase {
    private let ids = ["file:a", "file:b", "file:c"]

    private func fixture() throws -> WorkspaceState {
        let sections = ["a", "b", "c"]
        let nodes = [SourceNode(id: "page", name: "Canvas", type: "CANVAS", pageID: "page", children: sections)] +
            sections.map { SourceNode(id: $0, name: $0, type: "SECTION", pageID: "page", parentID: "page") }
        let snapshot = FileSnapshot(fileKey: "file", name: "Synthetic", version: "1",
                                    pages: [.init(id: "page", name: "Canvas")], nodes: nodes,
                                    isComplete: true, origin: "Figma REST /v1/files")
        var state = WorkspaceState()
        try state.apply(snapshot: snapshot)
        return state
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("layrune-planned-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory
    }

    func testWorkflowOrderAndExistingRawValuesRemainCompatible() throws {
        XCTAssertEqual(WorkStatus.allCases, [.notStarted, .planned, .inProgress, .blocked, .done])
        XCTAssertEqual(WorkStatus.planned.rawValue, "planned")
        for raw in ["notStarted", "inProgress", "blocked", "done", "planned"] {
            let encoded = Data("\"\(raw)\"".utf8)
            let status = try JSONDecoder().decode(WorkStatus.self, from: encoded)
            XCTAssertEqual(status.rawValue, raw)
            XCTAssertEqual(try JSONEncoder().encode(status), encoded)
        }
        // Legacy progress omits the later optional reference/metadata fields.
        let legacy = Data(#"{"platforms":{"general":{"status":"notStarted","needsReview":false}},"notes":"keep","starred":true}"#.utf8)
        let restored = try JSONDecoder().decode(ModuleProgress.self, from: legacy)
        XCTAssertEqual(restored.platforms["general"]?.status, .notStarted)
        XCTAssertEqual(restored.notes, "keep")
        XCTAssertTrue(restored.starred)
    }

    func testBatchPlanningTouchesOnlySelectedVisibleSectionsAndUndoPreservesOthers() throws {
        var state = try fixture()
        state.progress[ids[0]] = ModuleProgress(notes: "scope", starred: true, platformTags: ["web"],
                                              localTitle: "Local title", materialSummary: "Summary")
        state.setStatus(moduleID: ids[2], platform: .general, status: .done)
        let original = state.progress
        let sources = state.snapshots
        let undo = try XCTUnwrap(SectionBatchOrganization.apply(.status(.planned),
            ids: [ids[0], ids[1], ids[2], "unknown"], visibleIDs: Array(ids.prefix(2)), fallbackOrder: ids, to: &state))
        for id in ids.prefix(2) {
            XCTAssertEqual(state.progress[id]?.platforms["general"]?.status, .planned)
            XCTAssertNil(state.progress[id]?.platforms["general"]?.baselineHash)
        }
        XCTAssertEqual(state.progress[ids[0]]?.notes, "scope")
        XCTAssertEqual(state.progress[ids[0]]?.platformTags, ["web"])
        XCTAssertEqual(state.progress[ids[0]]?.localTitle, "Local title")
        XCTAssertEqual(state.progress[ids[0]]?.materialSummary, "Summary")
        XCTAssertEqual(state.progress[ids[0]]?.starred, true)
        XCTAssertEqual(state.progress[ids[2]], original[ids[2]])
        XCTAssertEqual(state.snapshots, sources)
        state.setNotes(moduleID: ids[2], notes: "Unrelated new note")
        try SectionBatchOrganization.undo(undo, in: &state)
        XCTAssertEqual(state.progress[ids[0]], original[ids[0]])
        XCTAssertNil(state.progress[ids[1]])
        XCTAssertEqual(state.progress[ids[2]]?.notes, "Unrelated new note")
        XCTAssertEqual(state.progress[ids[2]]?.platforms["general"]?.status, .done)
    }

    func testDragIntoPlanningColumnPersistsOrderingAndCanUndoAfterReload() throws {
        var state = try fixture()
        state.setStatus(moduleID: ids[2], platform: .general, status: .planned)
        let original = state.progress
        let undo = try XCTUnwrap(SectionBatchOrganization.apply(.move(.planned, beforeID: ids[2]),
            ids: [ids[1], ids[0]], visibleIDs: ids, fallbackOrder: ids, to: &state))
        let store = WorkspaceStore(directory: try temporaryDirectory())
        try store.save(state)
        var restored = try store.load()
        XCTAssertEqual(restored.sectionOrganization?.boardLayout.orderedIDs(for: .planned), ids)
        XCTAssertEqual(restored.sectionOrganization?.boardLayout.orderedIDs(for: .notStarted), [])
        XCTAssertEqual(restored.progress, state.progress)
        XCTAssertEqual(Set(restored.progress.values.compactMap { $0.platforms["general"]?.status }), [.planned])
        try SectionBatchOrganization.undo(undo, in: &restored)
        XCTAssertEqual(restored.progress, original)
        XCTAssertNil(restored.sectionOrganization)
    }

    func testLegacyBoardAcquiresPlanningColumnWithoutLosingOtherOrHistoricalCards() throws {
        let encoded = Data(#"{"orders":{"notStarted":["a","b"],"inProgress":["c"],"blocked":["d"],"done":["e"],"legacy":["history"]}}"#.utf8)
        var board = try JSONDecoder().decode(BoardLayout.self, from: encoded)
        board.reconcile(statusByID: ["a": .planned, "b": .notStarted, "c": .inProgress, "d": .blocked, "e": .done],
                        preferredOrder: ["a", "b", "c", "d", "e"])
        XCTAssertEqual(board.orderedIDs(for: .planned), ["a"])
        XCTAssertEqual(board.orderedIDs(for: .notStarted), ["b"])
        XCTAssertEqual(board.orderedIDs(for: .inProgress), ["c"])
        XCTAssertEqual(board.orderedIDs(for: .blocked), ["d"])
        XCTAssertEqual(board.orderedIDs(for: .done), ["e"])
        XCTAssertEqual(board.orders["legacy"], ["history"])
        XCTAssertEqual(try JSONDecoder().decode(BoardLayout.self, from: JSONEncoder().encode(board)), board)
    }

    func testPlannedDesignUpdateRequiresReviewWithoutClaimingCompletion() throws {
        var state = try fixture()
        state.setStatus(moduleID: ids[0], platform: .general, status: .planned)
        let reference = try XCTUnwrap(state.progress[ids[0]]?.platforms["general"]?.reviewedHash)
        XCTAssertNil(state.progress[ids[0]]?.platforms["general"]?.baselineHash)
        var revision = try XCTUnwrap(state.snapshots["file"])
        revision.version = "2"
        let position = try XCTUnwrap(revision.nodes.firstIndex { $0.id == "a" })
        revision.nodes[position].name = "Updated design"
        // A real REST revision arrives unhashed; do not reuse cached fingerprints.
        for index in revision.nodes.indices { revision.nodes[index].ownHash = ""; revision.nodes[index].subtreeHash = "" }
        try state.apply(snapshot: revision)
        XCTAssertEqual(state.progress[ids[0]]?.platforms["general"]?.status, .planned)
        XCTAssertEqual(state.progress[ids[0]]?.platforms["general"]?.needsReview, true)
        XCTAssertEqual(state.progress[ids[0]]?.platforms["general"]?.reviewedHash, reference)
        XCTAssertNil(state.progress[ids[0]]?.platforms["general"]?.baselineHash)
        state.setStatus(moduleID: ids[0], platform: .general, status: .inProgress)
        state.setStatus(moduleID: ids[0], platform: .general, status: .planned)
        XCTAssertEqual(state.progress[ids[0]]?.platforms["general"]?.needsReview, true,
                       "Changing scheduling status must not acknowledge a design update")
    }

    func testRequirementPlanningPersistsAndExportsWithoutChangingLinkedDesign() throws {
        let directory = try temporaryDirectory()
        let workspaceStore = WorkspaceStore(directory: directory)
        var workspace = try fixture()
        workspace.setStatus(moduleID: ids[0], platform: .general, status: .inProgress)
        try workspaceStore.save(workspace)
        let originalWorkspace = try Data(contentsOf: workspaceStore.fileURL)
        let prd = try PRDStore(directory: directory).addLink(URL(string: "https://example.com/spec")!, title: "Spec")
        let store = RequirementStore(directory: directory)
        let record = try store.create(title: "Planning task", sourcePRDID: prd.id, sectionID: ids[0])
        let updated = try store.setStatus(id: record.id, status: .planned)
        XCTAssertEqual(updated.status, .planned)
        XCTAssertEqual(updated.sourcePRDID, record.sourcePRDID)
        XCTAssertEqual(updated.sectionIDs, record.sectionIDs)
        XCTAssertEqual(updated.createdAt, record.createdAt)
        XCTAssertEqual(try RequirementStore(directory: directory).list(), [updated])
        let output = try temporaryDirectory()
        let export = try store.export(to: output, sectionID: ids[0])
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: export)) as? [String: Any])
        let rows = try XCTUnwrap(manifest["records"] as? [[String: Any]])
        XCTAssertEqual(rows.first?["status"] as? String, "planned")
        XCTAssertEqual(try Data(contentsOf: workspaceStore.fileURL), originalWorkspace)
        XCTAssertEqual(try workspaceStore.load().progress[ids[0]]?.platforms["general"]?.status, .inProgress)
    }
}
