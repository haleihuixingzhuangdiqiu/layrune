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

    @MainActor private func fixture(scope: FileFocusScope? = nil, withRemoval: Bool = false) async throws -> AppModel {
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
        if let scope { snapshot = try snapshot.restricted(to: scope) }
        var state = WorkspaceState(); try state.apply(snapshot: snapshot)
        for node in ["a", "c", "child", "hidden", "other"] {
            state.progress[id(node)] = ModuleProgress(platforms: ["general": PlatformProgress(status: .done, baselineHash: "old", needsReview: true)], notes: "Preserve " + node)
        }
        state.progress[id("b")] = ModuleProgress(platforms: ["general": PlatformProgress(status: .blocked)])
        state.progress["unknown"] = ModuleProgress(platforms: ["general": PlatformProgress(needsReview: true)])
        if withRemoval {
            state.progress[id("removed")] = ModuleProgress(platforms: ["general": PlatformProgress(needsReview: true)])
            state.changes = [
                .init(fileKey: "review", nodeID: "removed", moduleName: "Removed fixture", kind: .removed, summary: "Removed"),
                .init(fileKey: "unloaded", nodeID: "missing", moduleName: "Unloaded fixture", kind: .removed, summary: "Outside active sources")
            ]
            state.progress["unloaded:missing"] = ModuleProgress(platforms: ["general": PlatformProgress(needsReview: true)])
        }
        try WorkspaceStore(directory: project).save(state)
        let folders = SectionFolderStore(directory: project)
        _ = try folders.create(title: "Primary", sectionIDs: [id("parent")])
        _ = try folders.create(title: "Other", sectionIDs: [id("other")])
        let model = AppModel(arguments: ["LayruneTests", "--offline-test", "--workspace", directory.path])
        await model.start()
        XCTAssertTrue(model.isTestWorkspace); XCTAssertNil(model.errorMessage)
        return model
    }

    @MainActor func testReviewEntryIncludesHiddenNestedAndFiledPendingWithoutChangingSavedState() async throws {
        let model = try await fixture()
        model.excludedModuleIDs = [id("parent"), id("hidden"), id("a"), id("c"), id("other")]
        let progress = model.state.progress, hidden = model.excludedModuleIDs, folders = model.sectionFolders
        let saved = try Data(contentsOf: model.projectDirectory.appendingPathComponent("workspace.json"))
        model.selectedFolderID = folders.first?.id
        model.showsUnfiledSections = true
        model.selectedFileKey = "another-file"; model.selectedPageID = "another-page"
        model.selectedSectionParentID = id("parent"); model.selectedModuleID = id("child")
        model.query = "no match"; model.platformFilter = "ios"; model.statusFilter = .blocked
        model.visibilityFilter = .visible; model.prdAssociationFilter = .linked; model.userEditFilter = .unedited
        model.showChanges = true
        XCTAssertEqual(model.reviewPendingCount, 5)
        model.showReviewQueue()
        XCTAssertEqual(Set(model.modules.map(\.id)), Set(["a", "c", "child", "hidden", "other"].map(id)))
        XCTAssertEqual(model.modules.count, model.reviewPendingCount)
        XCTAssertTrue(model.visibleFolders.isEmpty); XCTAssertFalse(model.showChanges)
        XCTAssertFalse(model.hasSectionCriteria); XCTAssertFalse(model.hasFolderScope)
        XCTAssertNil(model.selectedFileKey); XCTAssertNil(model.selectedPageID)
        XCTAssertNil(model.selectedSectionParentID); XCTAssertNil(model.selectedModuleID)
        XCTAssertEqual(model.state.progress, progress); XCTAssertEqual(model.excludedModuleIDs, hidden)
        XCTAssertEqual(model.sectionFolders, folders)
        XCTAssertEqual(try Data(contentsOf: model.projectDirectory.appendingPathComponent("workspace.json")), saved)
        model.query = "Nested"
        XCTAssertEqual(model.modules.map(\.id), [id("child")], "Later user filters may narrow the queue, including inherited-hidden matches")
        model.query = ""
        model.filter = .all
        XCTAssertEqual(model.modules.map(\.id), [id("b")], "Review navigation must not unhide sections for normal browsing")
    }

    @MainActor func testReviewEntryCountsOnlyLoadedScopeAndActiveRemovals() async throws {
        let model = try await fixture(scope: .selected(pageIDs: [], rootIDs: ["a"]), withRemoval: true)
        model.excludedModuleIDs = [id("a")]
        XCTAssertEqual(model.reviewPendingCount, 1, "Unloaded progress and unproven removals outside full-file coverage are retained but not counted")
        XCTAssertEqual(model.removedReviewCount, 0)
        model.showReviewQueue()
        XCTAssertEqual(model.modules.map(\.id), [id("a")])
        XCTAssertFalse(model.showChanges)
        XCTAssertTrue(model.state.progress[id("child")]?.platforms["general"]?.needsReview == true)
        XCTAssertTrue(model.state.progress["unloaded:missing"]?.platforms["general"]?.needsReview == true)
    }

    @MainActor func testRemovalOnlyReviewEntryOpensActionableChangesInsteadOfEmptyCards() async throws {
        let model = try await fixture(withRemoval: true)
        model.showReviewQueue()
        XCTAssertFalse(model.showChanges)
        XCTAssertEqual(model.reviewPendingCount, model.modules.count + model.removedReviewCount)
        for module in model.allModules { model.state.progress[module.id]?.platforms["general"]?.needsReview = false }
        model.query = "no match"; model.selectedFileKey = "another-file"
        XCTAssertEqual(model.reviewPendingCount, 1)
        model.showReviewQueue()
        XCTAssertTrue(model.showChanges); XCTAssertTrue(model.modules.isEmpty)
        XCTAssertEqual(model.removedReviewChanges.map(\.nodeID), ["removed"])
        XCTAssertTrue(model.changes.contains { $0.id == model.removedReviewChanges.first?.id })
        XCTAssertEqual(model.query, ""); XCTAssertNil(model.selectedFileKey)
    }

    @MainActor func testFileSelectionResetsPageParentAndFolderScopeWithoutEditingProgress() async throws {
        let model = try await fixture()
        let before = model.state.progress
        model.selectedFolderID = model.sectionFolders.first?.id; model.showsUnfiledSections = true
        model.selectedPageID = "other-page"; model.selectedSectionParentID = id("parent")
        model.selectedModuleID = id("child"); model.showChanges = true
        model.selectFile("review")
        XCTAssertEqual(model.selectedFileKey, "review"); XCTAssertNil(model.selectedPageID)
        XCTAssertNil(model.selectedSectionParentID); XCTAssertNil(model.selectedModuleID)
        XCTAssertFalse(model.hasFolderScope); XCTAssertFalse(model.showChanges)
        XCTAssertEqual(Set(model.modules.map(\.nodeID)), ["a", "b", "c", "parent", "other"])
        model.selectPage("page", fileKey: "review")
        XCTAssertEqual(model.selectedPageID, "page"); XCTAssertEqual(model.selectedFileKey, "review")
        XCTAssertEqual(model.state.progress, before)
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
