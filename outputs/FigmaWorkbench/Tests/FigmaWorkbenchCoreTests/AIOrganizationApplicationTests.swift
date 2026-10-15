import XCTest
@testable import FigmaWorkbenchCore

final class AIOrganizationApplicationTests: XCTestCase {
    private func item(_ record: ModuleProgress = ModuleProgress(), source: String = "Login supports retry") -> AIOrganizationItem {
        AIOrganizationItem(id: "a", sourceTitle: "Login", localTitle: record.localTitle, summary: record.materialSummary,
                           platformTags: record.platformTags, notes: record.notes, sourceText: source)
    }
    private func change(_ dimension: AIOrganizationDimension = .title, before: String = "", after: String = "Login and retry") -> AIOrganizationSuggestion {
        AIOrganizationSuggestion(itemID: "a", dimension: dimension, before: before, after: after, reason: "Clarify", evidence: "Login")
    }

    func testOldDataMigratesWithoutInventingMetadata() throws {
        let decoded = try JSONDecoder().decode(ModuleProgress.self, from: Data(#"{"notes":"Keep","starred":true,"platformTags":["iOS"]}"#.utf8))
        XCTAssertEqual(decoded.localTitle, ""); XCTAssertEqual(decoded.materialSummary, "")
        XCTAssertEqual(decoded.notes, "Keep"); XCTAssertEqual(decoded.platformTags, ["ios"])
        XCTAssertEqual(try JSONDecoder().decode(ModuleProgress.self, from: JSONEncoder().encode(decoded)), decoded)
    }

    func testSelectedEditsPreserveStatusNotesStarAndSource() throws {
        var record = ModuleProgress(notes: "Manually written", starred: true, platformTags: ["ios"])
        record.platforms["general"] = PlatformProgress(status: .done)
        let snapshot = item(record)
        let result = try AIOrganizationApplication.patches(suggestions: [change(),change(.summary,after:"Retry is supported")],
            baseline: [snapshot], current: [snapshot], progress: ["a":record,"unselected":ModuleProgress(notes:"untouched")])
        let changed = try XCTUnwrap(result["a"])
        XCTAssertEqual(result.count, 1); XCTAssertNil(result["unselected"])
        XCTAssertEqual(changed.localTitle,"Login and retry"); XCTAssertEqual(changed.materialSummary,"Retry is supported")
        XCTAssertEqual(changed.platforms, record.platforms); XCTAssertEqual(changed.notes, record.notes)
        XCTAssertTrue(changed.starred); XCTAssertEqual(changed.platformTags,record.platformTags)
        XCTAssertEqual(snapshot.sourceTitle,"Login"); XCTAssertEqual(record.localTitle, "")
    }

    func testStaleSourceLocalFieldAndRepeatedApplyAreRejected() throws {
        let original = item()
        XCTAssertThrowsError(try AIOrganizationApplication.patches(suggestions:[change()],baseline:[original],current:[item(source:"Source changed")],progress:[:]))
        let manual = ModuleProgress(localTitle:"User title")
        XCTAssertThrowsError(try AIOrganizationApplication.patches(suggestions:[change()],baseline:[original],current:[item(manual)],progress:["a":manual]))
        let applied = try AIOrganizationApplication.patches(suggestions:[change()],baseline:[original],current:[original],progress:[:])
        XCTAssertThrowsError(try AIOrganizationApplication.patches(suggestions:[change()],baseline:[original],current:[item(applied["a"]!)],progress:applied))
    }

    func testInvalidBatchDoesNotMutateInputAndDuplicatesMissingItemsAreRejected() throws {
        let record = ModuleProgress()
        let snapshot = item(record)
        let invalid = change(.platformTags,after:#"["invented"]"#)
        XCTAssertThrowsError(try AIOrganizationApplication.patches(suggestions:[change(),invalid],baseline:[snapshot],current:[snapshot],progress:["a":record]))
        XCTAssertEqual(record.localTitle, "")
        XCTAssertThrowsError(try AIOrganizationApplication.patches(suggestions:[change(),change()],baseline:[snapshot],current:[snapshot],progress:[:]))
        XCTAssertThrowsError(try AIOrganizationApplication.patches(suggestions:[change()],baseline:[snapshot],current:[],progress:[:]))
        XCTAssertThrowsError(try AIOrganizationApplication.patches(suggestions:[change()],baseline:[snapshot,snapshot],current:[snapshot],progress:[:]))
    }

    func testUndoRestoresOnlyTouchedFieldsAndRejectsLaterEdits() throws {
        let changes = [change(),change(.summary,after:"New summary"),change(.platformTags,before:"[]",after:#"[ "ios" ]"#)]
        var applied = try AIOrganizationApplication.patches(suggestions:changes,baseline:[item()],current:[item()],progress:[:])
        applied["a"]?.notes = "Written after AI"
        applied["a"]?.starred = true
        applied["a"]?.platforms["general"] = PlatformProgress(status: .done)
        let undone = try XCTUnwrap(AIOrganizationApplication.undo(suggestions:changes,progress:applied)["a"])
        XCTAssertEqual(undone.localTitle,""); XCTAssertEqual(undone.materialSummary,""); XCTAssertEqual(undone.platformTags,[])
        XCTAssertEqual(undone.notes,"Written after AI"); XCTAssertTrue(undone.starred)
        XCTAssertEqual(undone.platforms["general"]?.status,.done)
        applied["a"]?.localTitle = "A newer manual title"
        XCTAssertThrowsError(try AIOrganizationApplication.undo(suggestions:changes,progress:applied))
    }

    func testSaveReloadKeepsAIMetadataAndExistingNotes() throws {
        let source = ModuleProgress(notes:"Acceptance steps", platformTags:["web"], localTitle:"Local title", materialSummary:"Source-based summary")
        XCTAssertEqual(try JSONDecoder().decode(ModuleProgress.self,from:JSONEncoder().encode(source)),source)
    }

    func testNewDesignSnapshotPreservesAIOrganizationAndCompletionButRequiresReview() throws {
        let fileKey = "organization-sync-fixture", sectionID = "1:1", moduleID = fileKey + ":" + sectionID
        var snapshot = FileSnapshot(fileKey: fileKey, name: "Synthetic design", version: "1",
            pages: [.init(id: "0:1", name: "Page")], nodes: [
                SourceNode(id: "0:1", name: "Page", type: "CANVAS", pageID: "0:1", children: [sectionID]),
                SourceNode(id: sectionID, name: "Login", type: "SECTION", pageID: "0:1", parentID: "0:1", children: ["2:1"]),
                SourceNode(id: "2:1", name: "Retry text", type: "TEXT", pageID: "0:1", parentID: sectionID,
                           properties: ["characters": #""Retry""#])
            ], isComplete: true, origin: "Synthetic test")
        var state = WorkspaceState()
        try state.apply(snapshot: snapshot)
        state.setStatus(moduleID: moduleID, platform: .general, status: .done)
        let completed = try XCTUnwrap(state.progress[moduleID]?.platforms["general"])
        XCTAssertNotNil(completed.baselineHash)
        XCTAssertFalse(completed.needsReview)
        let baseline = AIOrganizationItem(id: moduleID, sourceTitle: "Login", localTitle: "", summary: "",
            platformTags: [], notes: "", sourceText: "Login supports retry")
        let edits: [(AIOrganizationDimension, String)] = [
            (.title, "Login and retry"), (.summary, "The login flow supports retry"), (.handoffNotes, "Verify retry before handoff")
        ]
        let suggestions = edits.map { dimension, after in
            AIOrganizationSuggestion(itemID: moduleID, dimension: dimension, before: "", after: after,
                                     reason: "Clarify the reviewed design", evidence: "Login")
        }
        let patches = try AIOrganizationApplication.patches(suggestions: suggestions, baseline: [baseline],
            current: [baseline], progress: state.progress)
        state.progress[moduleID] = try XCTUnwrap(patches[moduleID])
        // Exercise the persisted representation before a later sync replaces the source snapshot.
        state = try JSONDecoder().decode(WorkspaceState.self, from: JSONEncoder().encode(state))
        snapshot.version = "2"
        snapshot.nodes[2].properties["characters"] = #""Retry after a network error""#
        try state.apply(snapshot: snapshot)

        let result = try XCTUnwrap(state.progress[moduleID])
        XCTAssertEqual(result.localTitle, "Login and retry")
        XCTAssertEqual(result.materialSummary, "The login flow supports retry")
        XCTAssertEqual(result.notes, "Verify retry before handoff")
        XCTAssertEqual(result.platforms["general"]?.status, .done)
        XCTAssertEqual(result.platforms["general"]?.needsReview, true)
        XCTAssertEqual(result.platforms["general"]?.baselineHash, completed.baselineHash)
        XCTAssertEqual(result.platforms["general"]?.baselineVersion, "1")
        XCTAssertEqual(state.snapshots[fileKey]?.version, "2")
        XCTAssertEqual(state.snapshots[fileKey]?.nodes.first { $0.id == sectionID }?.name, "Login")
        XCTAssertTrue(state.changes.contains { $0.fileKey == fileKey && $0.nodeID == sectionID && $0.kind == .modified })
    }
}
