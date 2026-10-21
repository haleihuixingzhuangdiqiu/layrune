import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class SectionBatchOrganizationTests: XCTestCase {
    private let ids = ["file:a", "file:b", "file:c", "file:d"]
    private func fixture() throws -> WorkspaceState {
        let sections = ["a", "b", "c", "d"]
        let nodes = [SourceNode(id: "page", name: "Canvas", type: "CANVAS", pageID: "page", children: sections)] +
            sections.map { SourceNode(id: $0, name: $0, type: "SECTION", pageID: "page", parentID: "page") }
        var snapshot = FileSnapshot(fileKey: "file", name: "Synthetic", version: "1", pages: [.init(id: "page", name: "Canvas")], nodes: nodes, isComplete: true, origin: "Figma REST /v1/files")
        try Importer.prepare(&snapshot)
        var result = WorkspaceState(); try result.apply(snapshot: snapshot)
        return result
    }

    func testReviewOnlyOwnsPendingRequestedVisibleRecordsAndUndoIsPrecise() throws {
        var state = try fixture()
        let pending = ModuleProgress(platforms: [
            "general": PlatformProgress(status: .done, baselineHash: "old", needsReview: true, baselineVersion: "prior", reviewedHash: "previous"),
            "ios": PlatformProgress(status: .blocked, baselineHash: "ios-proof", needsReview: true)
        ], notes: "Keep note", starred: true, platformTags: ["web"], localTitle: "Alias", materialSummary: "Summary")
        state.progress[ids[0]] = pending
        state.progress[ids[1]] = ModuleProgress(platforms: ["general": PlatformProgress(status: .blocked)])
        state.progress[ids[2]] = pending // filtered out
        state.progress[ids[3]] = pending // unselected
        state.progress["missing"] = pending
        let before = state.progress
        let undo = try XCTUnwrap(SectionBatchOrganization.apply(.acknowledge(needsWork: false),
            ids: [ids[0], ids[0], ids[1], ids[2], "missing"], visibleIDs: [ids[0], ids[1], ids[3], "missing"], fallbackOrder: ids, to: &state))
        var expected = pending
        let record = try XCTUnwrap(state.modules.first { $0.id == ids[0] })
        expected.platforms["general"]?.needsReview = false
        expected.platforms["general"]?.reviewedHash = record.contentHash
        expected.platforms["general"]?.reviewedFingerprintFormat = state.snapshots["file"]?.fingerprintFormat
        expected.platforms["general"]?.baselineHash = record.contentHash
        expected.platforms["general"]?.baselineFingerprintFormat = state.snapshots["file"]?.fingerprintFormat
        expected.platforms["general"]?.baselineVersion = state.snapshots["file"]?.version
        XCTAssertEqual(state.progress[ids[0]], expected)
        for id in [ids[1], ids[2], ids[3], "missing"] { XCTAssertEqual(state.progress[id], before[id]) }
        XCTAssertNil(state.sectionOrganization)
        // A nonpending selected record never belongs to this undo transaction.
        state.setNotes(moduleID: ids[1], notes: "Later unrelated edit")
        try SectionBatchOrganization.undo(undo, in: &state)
        XCTAssertEqual(state.progress[ids[0]], pending)
        XCTAssertEqual(state.progress[ids[1]]?.notes, "Later unrelated edit")
    }

    func testReviewDecisionsPreserveStatusOrSetInProgressAndUndoRestoresEvidence() throws {
        for status in WorkStatus.allCases {
            for needsWork in [false, true] {
                var state = try fixture()
                state.progress[ids[0]] = ModuleProgress(platforms: ["general": PlatformProgress(status: status, baselineHash: "completed-proof", needsReview: true)])
                let before = state.progress
                let undo = try XCTUnwrap(SectionBatchOrganization.apply(.acknowledge(needsWork: needsWork), ids: [ids[0]], visibleIDs: ids, fallbackOrder: ids, to: &state))
                XCTAssertEqual(state.progress[ids[0]]?.platforms["general"]?.status, needsWork ? .inProgress : status)
                XCTAssertEqual(state.progress[ids[0]]?.platforms["general"]?.needsReview, false)
                if needsWork { XCTAssertEqual(state.progress[ids[0]]?.platforms["general"]?.baselineHash, "completed-proof") }
                try SectionBatchOrganization.undo(undo, in: &state)
                XCTAssertEqual(state.progress, before)
            }
        }
    }

    func testReviewUndoRejectsNewerSourceAndNoPendingReviewIsNoOp() throws {
        var state = try fixture()
        XCTAssertNil(try SectionBatchOrganization.apply(.acknowledge(needsWork: true), ids: ids, visibleIDs: ids, fallbackOrder: ids, to: &state))
        XCTAssertTrue(state.progress.isEmpty)
        state.progress[ids[0]] = ModuleProgress(platforms: ["general": PlatformProgress(status: .done, needsReview: true)])
        let undo = try XCTUnwrap(SectionBatchOrganization.apply(.acknowledge(needsWork: false), ids: [ids[0]], visibleIDs: ids, fallbackOrder: ids, to: &state))
        let index = try XCTUnwrap(state.snapshots["file"]?.nodes.firstIndex { $0.id == "a" })
        state.snapshots["file"]?.nodes[index].subtreeHash = "newer-source"
        let after = state.progress
        XCTAssertThrowsError(try SectionBatchOrganization.undo(undo, in: &state))
        XCTAssertEqual(state.progress, after)
    }

    func testBatchStatusIsScopedAndUndoRestoresAbsentRecords() throws {
        var state = try fixture()
        state.progress[ids[2]] = ModuleProgress(notes: "Do not touch", starred: true, platformTags: ["web"])
        let original = state.progress, sources = state.snapshots
        let undo = try XCTUnwrap(SectionBatchOrganization.apply(.status(.inProgress), ids: [ids[1], ids[0], ids[2], "other:unknown"], visibleIDs: Array(ids.prefix(2)), fallbackOrder: ids, to: &state))
        XCTAssertEqual(state.progress[ids[0]]?.platforms["general"]?.status, .inProgress)
        XCTAssertEqual(state.progress[ids[1]]?.platforms["general"]?.status, .inProgress)
        XCTAssertEqual(state.progress[ids[2]], original[ids[2]])
        XCTAssertEqual(state.snapshots, sources)
        try SectionBatchOrganization.undo(undo, in: &state)
        XCTAssertEqual(state.progress, original)
        XCTAssertNil(state.progress[ids[0]])
        XCTAssertNil(state.sectionOrganization)
    }

    func testReorderKeepsFilteredAndUnknownRelativeOrderAndDisplayedSelectionOrder() throws {
        var state = try fixture()
        state.sectionOrganization = SectionOrganizationState(manualOrder: [ids[0], "file:history", ids[1], ids[2], ids[3]])
        let before = state.sectionOrganization
        let undo = try XCTUnwrap(SectionBatchOrganization.apply(.reorder(beforeID: ids[0]), ids: [ids[3], ids[2]], visibleIDs: [ids[0], ids[2], ids[3]], fallbackOrder: ids, to: &state))
        XCTAssertEqual(state.sectionOrganization?.manualOrder, [ids[2], ids[3], ids[0], "file:history", ids[1]])
        XCTAssertTrue(state.progress.isEmpty)
        try SectionBatchOrganization.undo(undo, in: &state)
        XCTAssertEqual(state.sectionOrganization, before)
    }

    func testFirstManualOrderUndoRestoresNilAndLegacyBoardRemains() throws {
        var state = try fixture()
        let legacy = BoardLayout(orders: ["notStarted": Array(ids.reversed())])
        let undo = try XCTUnwrap(SectionBatchOrganization.apply(.reorder(beforeID: ids[0]), ids: [ids[2]], visibleIDs: ids, fallbackOrder: ids, legacyBoard: legacy, to: &state))
        XCTAssertEqual(state.sectionOrganization?.boardLayout, legacy)
        try SectionBatchOrganization.undo(undo, in: &state)
        XCTAssertNil(state.sectionOrganization)
    }

    func testFirstDragFromAnotherSortKeepsUnselectedCardsInDisplayedOrder() throws {
        var state = try fixture()
        _ = try SectionBatchOrganization.apply(.reorder(beforeID: ids[3]), ids: [ids[0]], visibleIDs: [ids[3], ids[1], ids[0], ids[2]], fallbackOrder: ids, to: &state)
        XCTAssertEqual(state.sectionOrganization?.manualOrder, [ids[0], ids[3], ids[1], ids[2]])
    }

    func testMoveAcrossColumnsIsOneStateAndKeepsSelectedOrder() throws {
        var state = try fixture()
        state.setStatus(moduleID: ids[3], platform: .general, status: .done)
        let before = state.progress
        let undo = try XCTUnwrap(SectionBatchOrganization.apply(.move(.done, beforeID: ids[3]), ids: [ids[1], ids[0]], visibleIDs: ids, fallbackOrder: ids, to: &state))
        XCTAssertEqual(state.sectionOrganization?.boardLayout.orderedIDs(for: .done), [ids[0], ids[1], ids[3]])
        XCTAssertEqual(state.sectionOrganization?.boardLayout.orderedIDs(for: .notStarted), [ids[2]])
        XCTAssertEqual(state.progress[ids[0]]?.platforms["general"]?.status, .done)
        XCTAssertNotNil(state.progress[ids[0]]?.platforms["general"]?.baselineHash)
        try SectionBatchOrganization.undo(undo, in: &state)
        XCTAssertEqual(state.progress, before)
        XCTAssertNil(state.sectionOrganization)
    }

    func testReorderingCompletedItemsDoesNotAcknowledgeChangedDesign() throws {
        var state = try fixture()
        state.progress[ids[0]] = ModuleProgress(platforms: ["general": PlatformProgress(status: .done, baselineHash: "old", needsReview: true)])
        state.progress[ids[1]] = ModuleProgress(platforms: ["general": PlatformProgress(status: .done)])
        let before = state.progress
        _ = try SectionBatchOrganization.apply(.move(.done, beforeID: ids[0]), ids: [ids[1]], visibleIDs: ids, fallbackOrder: ids, to: &state)
        XCTAssertEqual(state.progress, before)
        XCTAssertEqual(state.sectionOrganization?.boardLayout.orderedIDs(for: .done), [ids[1], ids[0]])
    }

    func testInvalidDropTargetAndSelfDropDoNotModifyAnything() throws {
        var state = try fixture()
        XCTAssertThrowsError(try SectionBatchOrganization.apply(.move(.done, beforeID: ids[2]), ids: [ids[0]], visibleIDs: ids, fallbackOrder: ids, to: &state))
        XCTAssertThrowsError(try SectionBatchOrganization.apply(.reorder(beforeID: ids[2]), ids: [ids[0]], visibleIDs: [ids[0], ids[1]], fallbackOrder: ids, to: &state))
        XCTAssertNil(try SectionBatchOrganization.apply(.reorder(beforeID: ids[0]), ids: [ids[0], ids[1]], visibleIDs: ids, fallbackOrder: ids, to: &state))
        XCTAssertTrue(state.progress.isEmpty)
        XCTAssertNil(state.sectionOrganization)
    }

    func testPlatformBatchAndStarPreserveAllOtherFields() throws {
        var state = try fixture()
        state.progress[ids[0]] = ModuleProgress(platforms: ["general": PlatformProgress(status: .done, baselineHash: "proof", needsReview: true)], notes: "note", starred: true, platformTags: ["web"], localTitle: "alias", materialSummary: "summary")
        let original = state.progress
        let undo = try XCTUnwrap(SectionBatchOrganization.apply(.platformTag("ios", true), ids: Array(ids.prefix(2)), visibleIDs: ids, fallbackOrder: ids, to: &state))
        XCTAssertEqual(state.progress[ids[0]]?.platformTags, ["web", "ios"])
        XCTAssertEqual(state.progress[ids[0]]?.platforms, original[ids[0]]?.platforms)
        XCTAssertEqual(state.progress[ids[0]]?.notes, "note")
        try SectionBatchOrganization.undo(undo, in: &state)
        XCTAssertEqual(state.progress, original)
        let starUndo = try XCTUnwrap(SectionBatchOrganization.apply(.starred(true), ids: [ids[1]], visibleIDs: ids, fallbackOrder: ids, to: &state))
        try SectionBatchOrganization.undo(starUndo, in: &state)
        XCTAssertEqual(state.progress, original)
    }

    func testUndoPreservesOtherChangesAndRejectsChangedSelectedRecord() throws {
        var state = try fixture()
        let undo = try XCTUnwrap(SectionBatchOrganization.apply(.starred(true), ids: [ids[0]], visibleIDs: ids, fallbackOrder: ids, to: &state))
        state.setNotes(moduleID: ids[1], notes: "new unrelated note")
        var conflict = state
        conflict.setNotes(moduleID: ids[0], notes: "new selected note")
        XCTAssertThrowsError(try SectionBatchOrganization.undo(undo, in: &conflict))
        XCTAssertEqual(conflict.progress[ids[0]]?.notes, "new selected note")
        try SectionBatchOrganization.undo(undo, in: &state)
        XCTAssertNil(state.progress[ids[0]])
        XCTAssertEqual(state.progress[ids[1]]?.notes, "new unrelated note")
    }

    func testUndoRejectsChangedSourceEvenWhenProgressDidNotChange() throws {
        var state = try fixture()
        let undo = try XCTUnwrap(SectionBatchOrganization.apply(.starred(true), ids: [ids[0]], visibleIDs: ids, fallbackOrder: ids, to: &state))
        let index = try XCTUnwrap(state.snapshots["file"]?.nodes.firstIndex(where: { $0.id == "a" }))
        state.snapshots["file"]?.nodes[index].subtreeHash = "updated-source"
        XCTAssertThrowsError(try SectionBatchOrganization.undo(undo, in: &state))
        XCTAssertEqual(state.progress[ids[0]]?.starred, true)
    }

    func testNoOpDoesNotCreateDefaultRecords() throws {
        var state = try fixture()
        XCTAssertNil(try SectionBatchOrganization.apply(.starred(false), ids: ids, visibleIDs: ids, fallbackOrder: ids, to: &state))
        XCTAssertNil(try SectionBatchOrganization.apply(.platformTag("web", false), ids: ids, visibleIDs: ids, fallbackOrder: ids, to: &state))
        XCTAssertNil(try SectionBatchOrganization.apply(.status(.notStarted), ids: ids, visibleIDs: ids, fallbackOrder: ids, to: &state))
        XCTAssertTrue(state.progress.isEmpty)
    }

    func testUserEditFilterExcludesStatusStarAndOrderButIncludesDraftNotes() {
        let plain = ModuleProgress(platforms: ["general": PlatformProgress(status: .done)], starred: true)
        XCTAssertTrue(SectionUserEditFilter.unedited.includes(plain))
        XCTAssertFalse(SectionUserEditFilter.edited.includes(plain))
        XCTAssertTrue(SectionUserEditFilter.edited.includes(plain, pendingNotes: "Draft"))
        XCTAssertTrue(SectionUserEditFilter.edited.includes(ModuleProgress(platformTags: ["web"])))
        XCTAssertTrue(SectionUserEditFilter.edited.includes(ModuleProgress(localTitle: "Alias")))
        XCTAssertTrue(SectionUserEditFilter.edited.includes(ModuleProgress(materialSummary: "Summary")))
        XCTAssertTrue(SectionUserEditFilter.unedited.includes(ModuleProgress(notes: "   \n")))
        XCTAssertTrue(SectionUserEditFilter.unedited.includes(ModuleProgress(notes: "old"), pendingNotes: ""))
    }

    func testOrganizationAndProgressPersistTogetherAndLegacyBackupDecodes() throws {
        var state = try fixture()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(directory: directory)
        try store.save(state)
        let originalIndex = try Data(contentsOf: store.fileURL)
        _ = try SectionBatchOrganization.apply(.move(.inProgress, beforeID: nil), ids: Array(ids.prefix(2)), visibleIDs: ids, fallbackOrder: ids, to: &state)
        try store.save(state)
        let reloaded = try WorkspaceStore(directory: directory).load()
        XCTAssertEqual(reloaded.sectionOrganization, state.sectionOrganization)
        XCTAssertEqual(reloaded.progress, state.progress)
        try originalIndex.write(to: store.fileURL, options: .atomic)
        XCTAssertNil(try WorkspaceStore(directory: directory).load().sectionOrganization)
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(state)) as? [String: Any])
        legacy.removeValue(forKey: "sectionOrganization")
        XCTAssertNil(try decoder.decode(WorkspaceState.self, from: JSONSerialization.data(withJSONObject: legacy)).sectionOrganization)
    }
}
