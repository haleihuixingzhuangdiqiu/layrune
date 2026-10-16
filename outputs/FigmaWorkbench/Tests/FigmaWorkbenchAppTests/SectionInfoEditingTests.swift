import Foundation
import XCTest
@testable import FigmaWorkbench
import FigmaWorkbenchCore

final class SectionInfoEditingTests: XCTestCase {
    private var directory: URL!
    private let fileKey = "synthetic-info-editor"
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("layrune-section-info-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }
    override func tearDownWithError() throws { if let directory { try FileManager.default.removeItem(at: directory) } }
    private func id(_ node: String) -> String { fileKey + ":" + node }
    @MainActor private func makeModel() async throws -> (AppModel, ModuleRecord) {
        let projects = ProjectStore(root: directory), catalog = try projects.bootstrap()
        let project = try projects.directory(for: catalog.selectedProjectID)
        let snapshot = FileSnapshot(fileKey: fileKey, name: "Synthetic editor project", version: "1",
            pages: [.init(id: "0:1", name: "Canvas")], nodes: [
                SourceNode(id: "0:1", name: "Canvas", type: "CANVAS", pageID: "0:1", children: ["1:1", "2:1"]),
                SourceNode(id: "1:1", name: "Original Figma name", type: "SECTION", pageID: "0:1", parentID: "0:1", children: ["1:2"]),
                SourceNode(id: "1:2", name: "Nested section", type: "SECTION", pageID: "0:1", parentID: "1:1"),
                SourceNode(id: "2:1", name: "Unrelated section", type: "SECTION", pageID: "0:1", parentID: "0:1")
            ], isComplete: true, origin: "local synthetic test")
        var state = WorkspaceState(); try state.apply(snapshot: snapshot)
        state.progress[id("1:1")] = ModuleProgress(
            platforms: [DevPlatform.general.rawValue: PlatformProgress(status: .inProgress, needsReview: true)],
            notes: "Keep developer notes", starred: false, platformTags: ["ios", "web"], localTitle: "Existing title", materialSummary: "Existing summary")
        try WorkspaceStore(directory: project).save(state)
        let model = AppModel(arguments: ["LayruneTests", "--offline-test", "--workspace", directory.path])
        await model.start(); XCTAssertNil(model.errorMessage)
        return (model, try XCTUnwrap(model.allModules.first { $0.id == id("1:1") }))
    }
    @MainActor func testSaveWaitsForLocalWriteAndPreservesOtherProgressFields() async throws {
        let (model, module) = try await makeModel()
        let request = try XCTUnwrap(model.makeSectionInfoEditRequest(for: module))
        let original = model.progress(for: module)
        model.toggleStar(module)
        let saved = await model.saveSectionInfo(request, title: "  Updated title  ", summary: "  Updated summary\nSecond line  ")
        XCTAssertTrue(saved)
        let loaded = try WorkspaceStore(directory: model.projectDirectory).load()
        let value = try XCTUnwrap(loaded.progress[module.id])
        XCTAssertEqual(value.localTitle, "Updated title"); XCTAssertEqual(value.materialSummary, "Updated summary\nSecond line")
        XCTAssertEqual(value.notes, original.notes); XCTAssertEqual(value.platforms, original.platforms)
        XCTAssertEqual(value.platformTags, original.platformTags); XCTAssertTrue(value.starred)
        XCTAssertEqual(loaded.snapshots[fileKey]?.nodes.first { $0.id == module.nodeID }?.name, module.name)
    }
    @MainActor func testEmptyTitleRestoresFigmaDisplayNameWithoutRemovingSummary() async throws {
        let (model, module) = try await makeModel()
        model.presentSectionInfoEditor(module)
        let request = try XCTUnwrap(model.sectionInfoEditor)
        let saved = await model.saveSectionInfo(request, title: " \n ", summary: request.materialSummary)
        XCTAssertTrue(saved); XCTAssertEqual(model.displayTitle(for: module), module.name); XCTAssertNil(model.sectionInfoEditor)
        let loaded = try WorkspaceStore(directory: model.projectDirectory).load()
        XCTAssertEqual(loaded.progress[module.id]?.localTitle, "")
        XCTAssertEqual(loaded.progress[module.id]?.materialSummary, request.materialSummary)
    }
    @MainActor func testStaleTitleOrSummaryDraftCannotOverwriteNewValues() async throws {
        let (model, module) = try await makeModel()
        let stale = try XCTUnwrap(model.makeSectionInfoEditRequest(for: module))
        let firstSaved = await model.saveSectionInfo(stale, title: stale.localTitle, summary: "Newer summary")
        XCTAssertTrue(firstSaved)
        let before = try JSONEncoder().encode(WorkspaceStore(directory: model.projectDirectory).load().progress)
        let staleSaved = await model.saveSectionInfo(stale, title: "Stale title", summary: "Stale summary")
        XCTAssertFalse(staleSaved)
        let after = try WorkspaceStore(directory: model.projectDirectory).load()
        XCTAssertEqual(after.progress[module.id]?.materialSummary, "Newer summary")
        XCTAssertEqual(after.progress[module.id]?.localTitle, stale.localTitle)
        XCTAssertEqual(try JSONDecoder().decode([String: ModuleProgress].self, from: before), after.progress)
    }
    @MainActor func testInvalidLengthsOrTitleLinesDoNotWriteAnything() async throws {
        let (model, module) = try await makeModel()
        let request = try XCTUnwrap(model.makeSectionInfoEditRequest(for: module))
        let original = try WorkspaceStore(directory: model.projectDirectory).load().progress
        for (title, summary) in [(String(repeating: "a", count: 161), "ok"), ("ok", String(repeating: "b", count: 4001)), ("first\nsecond", "ok")] {
            let saved = await model.saveSectionInfo(request, title: title, summary: summary)
            XCTAssertFalse(saved)
        }
        XCTAssertEqual(try WorkspaceStore(directory: model.projectDirectory).load().progress, original)
    }
    @MainActor func testChangedProjectAndRemovedModuleRejectOldEditor() async throws {
        let (model, module) = try await makeModel()
        model.presentSectionInfoEditor(module)
        let request = try XCTUnwrap(model.sectionInfoEditor), originalProject = model.selectedProjectID, originalDirectory = model.projectDirectory
        let before = try WorkspaceStore(directory: originalDirectory).load().progress
        let created = await model.createProject(name: "Other synthetic project"); XCTAssertTrue(created)
        XCTAssertNil(model.sectionInfoEditor)
        let changedProjectSave = await model.saveSectionInfo(request, title: "Wrong project", summary: "Wrong")
        XCTAssertFalse(changedProjectSave)
        XCTAssertTrue(try WorkspaceStore(directory: model.projectDirectory).load().progress.isEmpty)
        await model.switchProject(id: originalProject)
        model.state.snapshots[fileKey]?.nodes.removeAll { $0.id == module.nodeID }
        XCTAssertNil(model.makeSectionInfoEditRequest(for: module))
        let removedSave = await model.saveSectionInfo(request, title: "Removed section", summary: "Wrong")
        XCTAssertFalse(removedSave)
        XCTAssertEqual(try WorkspaceStore(directory: originalDirectory).load().progress, before)
    }
    @MainActor func testRemoveFromFolderRejectsInheritedOwnershipAndAllowsExplicitParentSelection() async throws {
        let (model, parent) = try await makeModel()
        let child = try XCTUnwrap(model.allModules.first { $0.nodeID == "1:2" })
        let folders = SectionFolderStore(directory: model.projectDirectory)
        _ = try folders.create(title: "Parent folder", sectionIDs: [parent.id])
        await model.refreshSectionFolders()
        let initial = try folders.list()
        XCTAssertFalse(model.moveToFolder(ids: [child.id], folderID: nil))
        XCTAssertEqual(try folders.list(), initial)
        _ = try folders.create(title: "Child folder", sectionIDs: [child.id])
        await model.refreshSectionFolders()
        let before = try folders.list()
        XCTAssertFalse(model.moveToFolder(ids: [child.id, id("2:1")], folderID: nil))
        XCTAssertEqual(try folders.list(), before, "A failed batch must not remove any explicit membership")
        XCTAssertTrue(model.moveToFolder(ids: [parent.id, child.id], folderID: nil))
        XCTAssertNil(model.folderOwnership[parent.id]); XCTAssertNil(model.folderOwnership[child.id])
    }
    @MainActor func testEnteringParentClearsResidualCriteriaButPreservesSourceAndFolderScope() async throws {
        let (model, parent) = try await makeModel()
        let folder = try SectionFolderStore(directory: model.projectDirectory).create(title: "Parent scope", sectionIDs: [parent.id])
        await model.refreshSectionFolders()
        model.selectFolder(folder.id)
        model.selectedFileKey = fileKey; model.selectedPageID = "0:1"
        model.query = "no child matches"; model.platformFilter = "android"; model.statusFilter = .done
        model.visibilityFilter = .hidden; model.prdAssociationFilter = .linked; model.userEditFilter = .edited; model.filter = .starred
        model.enterSection(parent)
        XCTAssertEqual(model.query, ""); XCTAssertNil(model.platformFilter); XCTAssertNil(model.statusFilter)
        XCTAssertEqual(model.visibilityFilter, .all); XCTAssertEqual(model.prdAssociationFilter, .all)
        XCTAssertEqual(model.userEditFilter, .all); XCTAssertEqual(model.filter, .all)
        XCTAssertEqual(model.selectedFileKey, fileKey); XCTAssertEqual(model.selectedPageID, "0:1"); XCTAssertEqual(model.selectedFolderID, folder.id)
        XCTAssertEqual(model.modules.map(\.nodeID), ["1:2"])
    }
}
