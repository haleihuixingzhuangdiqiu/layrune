import Foundation
import XCTest
@testable import FigmaWorkbench
import FigmaWorkbenchCore

/// Uses only a fresh, offline workspace. No credentials, live Figma data,
/// network requests, native windows, or installed application state are used.
final class FolderBatchModelTests: XCTestCase {
    private var directory: URL!
    private let fileKey = "synthetic-folder-batch"

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("layrune-folder-batch-model-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        if let directory { try FileManager.default.removeItem(at: directory) }
    }

    @MainActor private func makeModel() async throws -> AppModel {
        let projects = ProjectStore(root: directory)
        let catalog = try projects.bootstrap()
        let project = try projects.directory(for: catalog.selectedProjectID)
        let snapshot = FileSnapshot(fileKey: fileKey, name: "Offline batch fixture", version: "1",
            pages: [.init(id: "0:1", name: "Canvas")], nodes: [
                SourceNode(id: "0:1", name: "Canvas", type: "CANVAS", pageID: "0:1", children: ["1:1", "2:1", "3:1"]),
                SourceNode(id: "1:1", name: "Zebra section", type: "SECTION", pageID: "0:1", parentID: "0:1"),
                SourceNode(id: "2:1", name: "Alpha section", type: "SECTION", pageID: "0:1", parentID: "0:1"),
                SourceNode(id: "3:1", name: "Middle section", type: "SECTION", pageID: "0:1", parentID: "0:1")
            ], isComplete: true, origin: "local synthetic test")
        var state = WorkspaceState()
        try state.apply(snapshot: snapshot)
        state.progress[fileKey + ":1:1"] = ModuleProgress(
            platforms: [DevPlatform.general.rawValue: PlatformProgress(status: .inProgress, needsReview: true)], starred: true)
        state.progress[fileKey + ":2:1"] = ModuleProgress(
            platforms: [DevPlatform.general.rawValue: PlatformProgress(status: .done)])
        try WorkspaceStore(directory: project).save(state)
        let folders = SectionFolderStore(directory: project)
        _ = try folders.create(title: "Zebra package", sectionIDs: [fileKey + ":1:1"])
        _ = try folders.create(title: "Alpha package", sectionIDs: [fileKey + ":2:1"])
        _ = try folders.create(title: "Middle archive", sectionIDs: [fileKey + ":3:1"])
        let model = AppModel(arguments: ["LayruneTests", "--offline-test", "--workspace", directory.path])
        await model.start()
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.isTestWorkspace)
        XCTAssertFalse(model.automaticSync)
        XCTAssertEqual(model.allModules.count, 3)
        XCTAssertEqual(model.sectionFolders.count, 3)
        return model
    }

    @MainActor func testBatchFolderStatusAndUndoNeverCascadeIntoMemberProgress() async throws {
        let model = try await makeModel()
        let originalFolders = model.sectionFolders
        let memberProgress = model.state.progress
        let workspace = model.projectDirectory.appendingPathComponent("workspace.json")
        let originalBytes = try Data(contentsOf: workspace)
        let selected = originalFolders.prefix(2).map(\.id)
        model.batchSetFolderStatus(ids: selected, status: .planned)
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.folderBatchUndoAvailable)
        XCTAssertEqual(model.sectionFolders.map(\.status), [.planned, .planned, .notStarted])
        XCTAssertEqual(model.sectionFolders.map(\.sectionIDs), originalFolders.map(\.sectionIDs))
        XCTAssertEqual(model.state.progress, memberProgress)
        XCTAssertEqual(try Data(contentsOf: workspace), originalBytes)
        XCTAssertEqual(try SectionFolderStore(directory: model.projectDirectory).list(), model.sectionFolders)
        model.undoFolderBatch()
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.folderBatchUndoAvailable)
        XCTAssertEqual(model.sectionFolders.map(\.status), originalFolders.map(\.status))
        XCTAssertEqual(model.state.progress, memberProgress)
        XCTAssertEqual(try Data(contentsOf: workspace), originalBytes)
    }

    @MainActor func testBatchStatusCanLeaveFilterAndUndoReturnsTheFolderCards() async throws {
        let model = try await makeModel()
        let allIDs = model.sectionFolders.map(\.id)
        model.statusFilter = .notStarted
        XCTAssertEqual(model.visibleFolders.map(\.id), allIDs)
        model.batchSetFolderStatus(ids: Array(allIDs.prefix(2)), status: .done)
        XCTAssertEqual(model.visibleFolders.map(\.id), [allIDs[2]])
        XCTAssertTrue(model.modules.isEmpty, "Filed members must not spill into the overview after their folder stops matching")
        XCTAssertTrue(model.folderBatchUndoAvailable)
        model.undoFolderBatch()
        XCTAssertEqual(model.statusFilter, .notStarted)
        XCTAssertEqual(model.visibleFolders.map(\.id), allIDs)
        XCTAssertTrue(model.modules.isEmpty)
    }

    @MainActor func testFolderManualOrderSurvivesEverySectionSortFilterAndDiskRefresh() async throws {
        let model = try await makeModel()
        let original = model.sectionFolders.map(\.id)
        model.reorderFolders(ids: [original[2]], beforeID: original[0])
        XCTAssertNil(model.errorMessage)
        let expected = [original[2], original[0], original[1]]
        XCTAssertEqual(model.visibleFolders.map(\.id), expected)
        XCTAssertTrue(model.folderBatchUndoAvailable)
        for sort in SectionSort.allCases {
            model.sectionSort = sort
            XCTAssertEqual(model.visibleFolders.map(\.id), expected, "Section sort \(sort.rawValue) must not replace the folder's own order")
        }
        model.query = "package"
        XCTAssertEqual(model.visibleFolders.map(\.id), [original[0], original[1]], "Filtering returns a subsequence of the saved folder order")
        model.query = ""
        await model.refreshSectionFolders()
        XCTAssertEqual(model.visibleFolders.map(\.id), expected)
        XCTAssertEqual(try SectionFolderStore(directory: model.projectDirectory).list().map(\.id), expected)
        let currentSectionSort = model.sectionSort
        model.undoFolderBatch()
        XCTAssertEqual(model.visibleFolders.map(\.id), original)
        XCTAssertEqual(model.sectionSort, currentSectionSort, "Folder undo does not restore unrelated section sort settings")
    }

    @MainActor func testProjectSwitchClearsStatusAndReorderUndoWithoutChangingEitherProject() async throws {
        let model = try await makeModel()
        let originalProject = model.selectedProjectID
        let originalDirectory = model.projectDirectory
        let selected = model.sectionFolders.map(\.id)
        model.batchSetFolderStatus(ids: [selected[0]], status: .planned)
        XCTAssertTrue(model.folderBatchUndoAvailable)
        let statusBytes = try Data(contentsOf: originalDirectory.appendingPathComponent("organization/folders.json"))
        let created = await model.createProject(name: "Other offline batch project")
        XCTAssertTrue(created)
        let otherProject = model.selectedProjectID, otherDirectory = model.projectDirectory
        XCTAssertNotEqual(otherProject, originalProject)
        XCTAssertFalse(model.folderBatchUndoAvailable)
        model.undoFolderBatch()
        XCTAssertTrue(model.sectionFolders.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: otherDirectory.appendingPathComponent("organization/folders.json").path))
        XCTAssertEqual(try Data(contentsOf: originalDirectory.appendingPathComponent("organization/folders.json")), statusBytes)

        await model.switchProject(id: originalProject)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.folderBatchUndoAvailable)
        XCTAssertEqual(model.sectionFolders.first?.status, .planned)
        model.reorderFolders(ids: [selected[0]], beforeID: nil)
        XCTAssertTrue(model.folderBatchUndoAvailable)
        let orderedBytes = try Data(contentsOf: originalDirectory.appendingPathComponent("organization/folders.json"))
        await model.switchProject(id: otherProject)
        XCTAssertFalse(model.folderBatchUndoAvailable)
        model.undoFolderBatch()
        await model.switchProject(id: originalProject)
        XCTAssertFalse(model.folderBatchUndoAvailable)
        model.undoFolderBatch()
        XCTAssertEqual(try Data(contentsOf: originalDirectory.appendingPathComponent("organization/folders.json")), orderedBytes)
        XCTAssertEqual(model.sectionFolders.map(\.id), [selected[1], selected[2], selected[0]])
        XCTAssertEqual(try WorkspaceStore(directory: originalDirectory).load().progress, model.state.progress)
        XCTAssertTrue(try WorkspaceStore(directory: otherDirectory).load().progress.isEmpty)
    }

    @MainActor func testLaterStatusConflictRejectsBatchUndoAndPreservesLatestRecords() async throws {
        let model = try await makeModel()
        let selected = Array(model.sectionFolders.prefix(2).map(\.id))
        model.batchSetFolderStatus(ids: selected, status: .done)
        model.setFolderStatus(.inProgress, folderID: selected[1])
        let latest = model.sectionFolders
        let index = model.projectDirectory.appendingPathComponent("organization/folders.json")
        let bytes = try Data(contentsOf: index)
        model.undoFolderBatch()
        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(model.sectionFolders, latest)
        XCTAssertEqual(try Data(contentsOf: index), bytes)
        XCTAssertEqual(model.sectionFolders.map(\.status), [.done, .inProgress, .notStarted])
    }
}
