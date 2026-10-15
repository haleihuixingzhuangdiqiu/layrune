import Foundation
import XCTest
@testable import FigmaWorkbenchCore

/// Exercise the actual REST importer: ownHash intentionally excludes children,
/// and a selected subtree is complete without making the whole file complete.
final class ImportedWatchRegressionTests: XCTestCase {
    private let fileKey = "SyntheticWatchImport"
    private let scope = FileFocusScope.selected(pageIDs: [], rootIDs: ["section"])

    private func snapshot(_ version: String, children: [String] = ["a", "b"],
                          pageOrder: [String] = ["section", "other"],
                          focused: Bool = true) throws -> FileSnapshot {
        let section: [String: Any] = ["id": "section", "name": "Section", "type": "SECTION",
            "children": children.map { ["id": $0, "name": $0, "type": "FRAME", "children": []] as [String: Any] }]
        let other: [String: Any] = ["id": "other", "name": "Other", "type": "SECTION", "children": []]
        let roots = focused ? [section] : pageOrder.map { $0 == "section" ? section : other }
        var file: [String: Any] = ["name": "Synthetic design", "version": version,
            "document": ["id": "document", "name": "Document", "type": "DOCUMENT", "children": [
                ["id": "page", "name": "Page", "type": "CANVAS", "children": roots]]]]
        if focused {
            file["figmanFocusScope"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(scope))
            file["figmanScopeComplete"] = true
        }
        return try Importer.importData(JSONSerialization.data(withJSONObject: file),
            sourceURL: URL(string: "https://www.figma.com/design/\(fileKey)/"))
    }

    private func watch(_ nodeID: String = "section", kind: WatchTargetKind = .section) -> WatchState {
        var state = WatchState()
        state.subscribe(.init(projectID: "project", projectName: "Synthetic project", fileKey: fileKey,
                              nodeID: nodeID, title: nodeID, kind: kind))
        return state
    }

    private func ingest(_ snapshot: FileSnapshot, into state: inout WatchState) throws {
        var workspace = WorkspaceState(); workspace.snapshots[fileKey] = snapshot
        try state.ingest(workspace: workspace, projectID: "project", projectName: "Synthetic project")
    }

    func testImportedSelectedSectionDetectsOrderWithoutOwnPropertyChanges() throws {
        let first = try snapshot("v1"), reordered = try snapshot("v2", children: ["b", "a"])
        XCTAssertTrue(first.isCompleteForScope); XCTAssertFalse(first.isComplete)
        XCTAssertEqual(first.nodes.first { $0.id == "section" }?.ownHash,
                       reordered.nodes.first { $0.id == "section" }?.ownHash)
        var state = watch(); try ingest(first, into: &state); try ingest(reordered, into: &state)
        XCTAssertEqual(state.notices.count, 1)
        XCTAssertTrue(state.notices.first?.changedNodeIDs.contains("section") == true)
        let count = state.notices.first?.eventKeys.count
        try ingest(reordered, into: &state)
        try ingest(snapshot("v3", children: ["b", "a"]), into: &state)
        XCTAssertEqual(state.notices.count, 1)
        XCTAssertEqual(state.notices.first?.eventKeys.count, count)
    }

    func testImportedSelectedSectionDeletionThenSameIDRestoration() throws {
        var state = watch(); try ingest(snapshot("v1"), into: &state)
        try ingest(snapshot("v2", children: ["b"]), into: &state)
        XCTAssertTrue(state.notices.last?.changedNodeIDs.contains("a") == true)
        state.markAllRead()
        try ingest(snapshot("v3"), into: &state)
        XCTAssertEqual(state.notices.count, 2)
        XCTAssertTrue(state.notices.last?.changedNodeIDs.contains("a") == true,
                      "Restoration must compare against a baseline with the proven deletion removed")
        let count = state.notices.last?.eventKeys.count
        try ingest(snapshot("v4"), into: &state)
        XCTAssertEqual(state.notices.last?.eventKeys.count, count)
    }

    func testImportedPageOrderEvidenceSurvivesPartialScopeShell() throws {
        var state = watch("page", kind: .canvas)
        try ingest(snapshot("v1", focused: false), into: &state)
        try ingest(snapshot("v2"), into: &state)
        try ingest(snapshot("v3", focused: false), into: &state)
        XCTAssertTrue(state.notices.isEmpty, "Selected-root page shells cannot fabricate order or deletion changes")
        try ingest(snapshot("v4", pageOrder: ["other", "section"], focused: false), into: &state)
        XCTAssertTrue(state.notices.last?.changedNodeIDs.contains("page") == true,
                      "Complete page evidence must detect changes in ordered direct children")
        let count = state.notices.last?.eventKeys.count
        try ingest(snapshot("v5"), into: &state)
        try ingest(snapshot("v6", pageOrder: ["other", "section"], focused: false), into: &state)
        XCTAssertEqual(state.notices.last?.eventKeys.count, count)
    }
}
