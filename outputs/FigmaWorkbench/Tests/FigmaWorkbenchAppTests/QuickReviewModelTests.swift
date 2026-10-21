import Foundation
import XCTest
@testable import FigmaWorkbench
@testable import FigmaWorkbenchCore

/// Fresh offline fixtures only. Never opens or modifies the user's workspace.
final class QuickReviewModelTests: XCTestCase {
    private var directory: URL!
    private func id(_ node: String) -> String { "review:" + node }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("layrune-quick-review-" + UUID().uuidString)
    }
    override func tearDownWithError() throws {
        if let directory { try FileManager.default.removeItem(at: directory) }
    }

    @MainActor private func fixture() async throws -> AppModel {
        let projects = ProjectStore(root: directory)
        let catalog = try projects.bootstrap()
        let project = try projects.directory(for: catalog.selectedProjectID)
        var snapshot = FileSnapshot(fileKey: "review", name: "Offline review", version: "1",
            pages: [.init(id: "page", name: "Canvas")], nodes: [
                SourceNode(id: "page", name: "Canvas", type: "CANVAS", pageID: "page", children: ["a", "b", "c", "parent", "other"]),
                SourceNode(id: "a", name: "Target A", type: "SECTION", pageID: "page", parentID: "page"),
                SourceNode(id: "b", name: "Target B", type: "SECTION", pageID: "page", parentID: "page"),
                SourceNode(id: "c", name: "Filtered C", type: "SECTION", pageID: "page", parentID: "page"),
                SourceNode(id: "parent", name: "Parent", type: "SECTION", pageID: "page", parentID: "page", children: ["child", "hidden"]),
                SourceNode(id: "child", name: "Nested pending", type: "SECTION", pageID: "page", parentID: "parent"),
                SourceNode(id: "hidden", name: "Excluded pending", type: "SECTION", pageID: "page", parentID: "parent"),
                SourceNode(id: "other", name: "Other folder", type: "SECTION", pageID: "page", parentID: "page")
            ], isComplete: true, origin: "synthetic test")
        try Importer.prepare(&snapshot)
        var state = WorkspaceState(); try state.apply(snapshot: snapshot)
        for node in ["a", "c", "child", "hidden", "other"] {
            state.progress[id(node)] = ModuleProgress(platforms: ["general": PlatformProgress(status: .done, baselineHash: "old", needsReview: true)], notes: "Preserve " + node)
        }
        state.progress[id("b")] = ModuleProgress(platforms: ["general": PlatformProgress(status: .blocked)])
        state.progress["unknown"] = ModuleProgress(platforms: ["general": PlatformProgress(needsReview: true)])
        try WorkspaceStore(directory: project).save(state)
        let folders = SectionFolderStore(directory: project)
        _ = try folders.create(title: "Primary", sectionIDs: [id("parent")])
        _ = try folders.create(title: "Other", sectionIDs: [id("other")])
        let model = AppModel(arguments: ["LayruneTests", "--offline-test", "--workspace", directory.path])
        await model.start()
        XCTAssertTrue(model.isTestWorkspace); XCTAssertNil(model.errorMessage)
        return model
    }

    @MainActor func testBatchReviewHonorsSelectionVisibilityAndPendingOnlyThenUndo() async throws {
        let model = try await fixture()
        let before = model.state.progress
        model.query = "Target"
        XCTAssertEqual(Set(model.modules.map(\.id)), [id("a"), id("b")])
        model.batchAcknowledge(ids: [id("a"), id("b"), id("c"), "unknown"], needsWork: false)
        await model.waitForLocalWrites()
        XCTAssertNil(model.errorMessage); XCTAssertTrue(model.sectionBatchUndoAvailable)
        XCTAssertEqual(model.state.progress[id("a")]?.platforms["general"]?.needsReview, false)
        XCTAssertEqual(model.state.progress[id("a")]?.platforms["general"]?.status, .done)
        for key in before.keys where key != id("a") { XCTAssertEqual(model.state.progress[key], before[key]) }
        model.undoSectionBatch(); await model.waitForLocalWrites()
        XCTAssertEqual(model.state.progress, before)
        XCTAssertFalse(model.sectionBatchUndoAvailable)
    }

    @MainActor func testExplicitSingleReviewWorksOutsideVisibleListAndBusyGuardRetainsUndo() async throws {
        let model = try await fixture()
        let before = model.state.progress
        let child = try XCTUnwrap(model.allModules.first { $0.id == id("child") })
        XCTAssertFalse(model.modules.contains { $0.id == child.id })
        model.acknowledge(child, needsWork: true)
        await model.waitForLocalWrites()
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.state.progress[child.id]?.platforms["general"]?.status, .inProgress)
        XCTAssertEqual(model.state.progress[child.id]?.platforms["general"]?.needsReview, false)
        model.isBusy = true
        model.batchAcknowledge(ids: [id("a")], needsWork: false)
        XCTAssertEqual(model.state.progress[id("a")], before[id("a")])
        model.isBusy = false
        model.undoSectionBatch(); await model.waitForLocalWrites()
        XCTAssertEqual(model.state.progress, before)
    }

    @MainActor func testFolderReviewIncludesLoadedDescendantsOnlyAndHonorsBrowseScope() async throws {
        let model = try await fixture()
        let folder = try XCTUnwrap(model.sectionFolders.first { $0.title == "Primary" })
        model.excludedModuleIDs = [id("hidden")]
        let before = model.state.progress
        XCTAssertEqual(model.folderPendingReviewIDs(folder), [id("child")])
        XCTAssertEqual(model.folderReviewCount(folder), 1)
        model.query = "Filtered C"
        XCTAssertEqual(model.folderReviewCount(folder), 0)
        model.acknowledgeFolder(folder, needsWork: false)
        await model.waitForLocalWrites()
        XCTAssertEqual(model.state.progress, before)
        model.query = "Nested"
        XCTAssertEqual(model.folderReviewCount(folder), 1)
        model.acknowledgeFolder(folder, needsWork: false)
        await model.waitForLocalWrites()
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.state.progress[id("child")]?.platforms["general"]?.needsReview, false)
        for key in before.keys where key != id("child") { XCTAssertEqual(model.state.progress[key], before[key]) }
        model.undoSectionBatch(); await model.waitForLocalWrites()
        XCTAssertEqual(model.state.progress, before)
        model.query = ""
        model.statusFilter = .done // Folder status, not its members' work status.
        XCTAssertFalse(model.visibleFolders.contains { $0.id == folder.id })
        model.acknowledgeFolder(folder, needsWork: true)
        await model.waitForLocalWrites()
        XCTAssertEqual(model.state.progress, before)
        model.statusFilter = nil
        model.selectFolder(folder.id)
        let other = try XCTUnwrap(model.sectionFolders.first { $0.title == "Other" })
        model.acknowledgeFolder(other, needsWork: true)
        await model.waitForLocalWrites()
        XCTAssertEqual(model.state.progress, before, "Explicit folder review cannot escape the active folder scope")
    }

    @MainActor func testUndoCannotCrossProjectAndNoPendingBatchIsNoOp() async throws {
        let model = try await fixture()
        let originalProject = model.selectedProjectID
        let before = model.state.progress
        model.batchAcknowledge(ids: [id("b"), "unknown"], needsWork: true)
        await model.waitForLocalWrites()
        XCTAssertEqual(model.state.progress, before)
        XCTAssertFalse(model.sectionBatchUndoAvailable)
        model.batchAcknowledge(ids: [id("a")], needsWork: false)
        await model.waitForLocalWrites()
        let created = await model.createProject(name: "Empty review project")
        XCTAssertTrue(created)
        let empty = model.state.progress
        model.undoSectionBatch(); await model.waitForLocalWrites()
        XCTAssertEqual(model.state.progress, empty)
        await model.switchProject(id: originalProject)
        XCTAssertEqual(model.state.progress[id("a")]?.platforms["general"]?.needsReview, false)
    }
}
