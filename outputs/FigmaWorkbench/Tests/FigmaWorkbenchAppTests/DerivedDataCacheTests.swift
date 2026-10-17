import AppKit
import Foundation
import XCTest
@testable import FigmaWorkbench
import FigmaWorkbenchCore

/// Cache behavior is verified with work counters, not timing thresholds. Fixtures
/// are local and synthetic; no account, network or installed workspace is used.
final class DerivedDataCacheTests: XCTestCase {
    private var directory: URL!
    private let file = "cache-fixture"
    private func id(_ node: String) -> String { file + ":" + node }
    private func ids(_ modules: [ModuleRecord]) -> Set<String> { Set(modules.map(\.nodeID)) }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("layrune-derived-cache-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }
    override func tearDownWithError() throws { if let directory { try FileManager.default.removeItem(at: directory) } }

    private struct Settings: Encodable { let focusScopes: [String: FileFocusScope] }
    @MainActor private func makeModel() async throws -> AppModel {
        let projects = ProjectStore(root: directory), catalog = try projects.bootstrap()
        let project = try projects.directory(for: catalog.selectedProjectID)
        let snapshot = FileSnapshot(fileKey: file, name: "Cache fixture", version: "1", pages: [.init(id: "0:1", name: "Canvas")], nodes: [
            .init(id: "0:1", name: "Canvas", type: "CANVAS", pageID: "0:1", children: ["1:1", "2:1", "3:1"]),
            .init(id: "1:1", name: "Alpha", type: "SECTION", pageID: "0:1", parentID: "0:1", children: ["1:2"]),
            .init(id: "1:2", name: "Alpha child", type: "SECTION", pageID: "0:1", parentID: "1:1"),
            .init(id: "2:1", name: "Beta", type: "SECTION", pageID: "0:1", parentID: "0:1"),
            .init(id: "3:1", name: "Gamma", type: "SECTION", pageID: "0:1", parentID: "0:1", properties: ["visible": "false"])
        ], isComplete: true, origin: "isolated cache test")
        var state = WorkspaceState(); try state.apply(snapshot: snapshot)
        try WorkspaceStore(directory: project).save(state)
        try JSONEncoder().encode(Settings(focusScopes: [file: .selected(pageIDs: ["0:1"], rootIDs: [])]))
            .write(to: project.appendingPathComponent("settings.json"), options: .atomic)
        let model = AppModel(arguments: ["LayruneTests", "--offline-test", "--workspace", directory.path])
        await model.start()
        XCTAssertNil(model.errorMessage)
        return model
    }

    @MainActor private func warm(_ model: AppModel) {
        _ = model.modules; _ = model.matchingModules; _ = model.visibleFolders
        _ = model.folderMatchingModules; _ = model.folderOwnership; _ = model.folderReviewCounts
        _ = model.incompleteSyncFileCount; _ = model.syncStatusRecord; _ = model.designSyncPresentation
        _ = model.unreadChangeCount; _ = model.removedReviewChanges; _ = model.reviewPendingCount
    }

    @MainActor private func installChangeFixture(_ model: AppModel) {
        model.state.progress[id("2:1")] = ModuleProgress(platforms: ["general": .init(needsReview: true)], platformTags: ["ios"])
        model.state.progress[id("9:1")] = ModuleProgress(platforms: ["general": .init(needsReview: true)])
        model.state.changes = [
            .init(id: "removed-old", fileKey: file, nodeID: "9:1", moduleName: "Removed", kind: .removed, date: Date(timeIntervalSince1970: 1), summary: "Older removal"),
            .init(id: "removed-new", fileKey: file, nodeID: "9:1", moduleName: "Removed", kind: .removed, date: Date(timeIntervalSince1970: 2), summary: "Latest removal"),
            .init(id: "modified", fileKey: file, nodeID: "2:1", moduleName: "Beta", kind: .modified, date: Date(timeIntervalSince1970: 3), summary: "Modified"),
            .init(id: "out-of-scope", fileKey: "unloaded-file", nodeID: "9:1", moduleName: "Unloaded", kind: .removed, summary: "Outside active sources")
        ]
    }

    @MainActor func testChangeStatisticsRemainGlobalAcrossPlatformAndListFilters() async throws {
        let model = try await makeModel()
        installChangeFixture(model)
        XCTAssertEqual(model.unreadChangeCount, 3)
        XCTAssertEqual(model.removedReviewChanges.map(\.id), ["removed-new"], "Only the newest active removal per source belongs in the review queue")
        XCTAssertEqual(model.reviewPendingCount, 2)
        let before = model.derivedDataCacheStatistics
        for tag in ["ios", "android", "web"] {
            model.platformFilter = tag
            model.platform = DevPlatform(rawValue: tag)!
            model.selectedFileKey = "not-current-file"
            model.filter = .starred
            model.previewMessages["synthetic"] = tag
            XCTAssertEqual(model.unreadChangeCount, 3)
            XCTAssertEqual(model.removedReviewChanges.map(\.id), ["removed-new"])
            XCTAssertEqual(model.reviewPendingCount, 2, "Sidebar totals use general progress and ignore displayed-list filters")
        }
        XCTAssertEqual(model.derivedDataCacheStatistics.unreadChangeCountBuilds, before.unreadChangeCountBuilds)
        XCTAssertEqual(model.derivedDataCacheStatistics.removedReviewChangesBuilds, before.removedReviewChangesBuilds)
        XCTAssertEqual(model.derivedDataCacheStatistics.reviewPendingCountBuilds, before.reviewPendingCountBuilds)
    }

    @MainActor func testMarkReadInvalidatesUnreadOnlyAndNewChangeAppears() async throws {
        let model = try await makeModel()
        installChangeFixture(model)
        warm(model)
        let before = model.derivedDataCacheStatistics
        model.markChangesRead()
        XCTAssertEqual(model.unreadChangeCount, 0)
        XCTAssertEqual(model.reviewPendingCount, 2, "Marking an event read does not acknowledge the design")
        XCTAssertEqual(model.removedReviewChanges.map(\.id), ["removed-new"])
        XCTAssertEqual(model.derivedDataCacheStatistics.unreadChangeCountBuilds, before.unreadChangeCountBuilds + 1)
        XCTAssertEqual(model.derivedDataCacheStatistics.removedReviewChangesBuilds, before.removedReviewChangesBuilds)
        XCTAssertEqual(model.derivedDataCacheStatistics.reviewPendingCountBuilds, before.reviewPendingCountBuilds)
        model.state.changes.append(.init(id: "fresh", fileKey: file, nodeID: "1:1", moduleName: "Alpha", kind: .modified, summary: "New after read"))
        XCTAssertEqual(model.unreadChangeCount, 1)
        model.state.changes.removeAll { $0.id == "fresh" }
        XCTAssertEqual(model.unreadChangeCount, 0)
    }

    @MainActor func testRemovedReviewAndProgressInvalidateAfterDeletionAndCoverageChanges() async throws {
        let model = try await makeModel()
        installChangeFixture(model)
        warm(model)
        model.state.changes.removeAll { $0.id == "removed-new" }
        XCTAssertEqual(model.removedReviewChanges.map(\.id), ["removed-old"])
        XCTAssertEqual(model.unreadChangeCount, 2)
        model.state.progress[id("9:1")]?.platforms["general"]?.needsReview = false
        XCTAssertTrue(model.removedReviewChanges.isEmpty)
        XCTAssertEqual(model.reviewPendingCount, 1)
        model.state.progress[id("9:1")]?.platforms["general"]?.needsReview = true
        XCTAssertEqual(model.reviewPendingCount, 2)
        model.state.snapshots[file]?.focusScope = .selected(pageIDs: [], rootIDs: ["2:1"])
        XCTAssertTrue(model.removedReviewChanges.isEmpty, "An absent node is not an active removal outside complete-file coverage")
        XCTAssertEqual(model.unreadChangeCount, 1)
        XCTAssertEqual(model.reviewPendingCount, 1)
        model.state.snapshots[file]?.focusScope = .all
        XCTAssertEqual(model.removedReviewChanges.map(\.id), ["removed-old"])
        model.state.changes.removeAll()
        model.state.progress[id("2:1")]?.platforms["general"]?.needsReview = false
        XCTAssertEqual(model.unreadChangeCount, 0)
        XCTAssertTrue(model.removedReviewChanges.isEmpty)
        XCTAssertEqual(model.reviewPendingCount, 0)
    }

    @MainActor func testThumbnailAndTransientUIUpdatesReuseWarmSourceFacts() async throws {
        let model = try await makeModel()
        warm(model)
        let before = model.derivedDataCacheStatistics
        for index in 0..<40 {
            model.previewImages[id("1:1")] = NSImage(size: NSSize(width: 1, height: 1))
            model.previewLoading.insert(id("1:1"))
            model.previewMessages[id("1:1")] = "Preview \(index)"
            model.activityText = "Progress \(index)"; model.infoMessage = "Notice \(index)"
            model.selectedModuleID = index.isMultiple(of: 2) ? id("1:1") : nil
            warm(model)
        }
        XCTAssertEqual(model.derivedDataCacheStatistics, before, "Unrelated rendering must not rescan source nodes or section ownership")
    }

    @MainActor func testFilterIdentityCoversEveryBrowsingDimension() async throws {
        let model = try await makeModel()
        let changes: [(AppModel) -> Void] = [
            { $0.query = "Alpha" }, { $0.query = ""; $0.filter = .starred },
            { $0.filter = .all; $0.platformFilter = "ios" }, { $0.platformFilter = nil; $0.statusFilter = .done },
            { $0.statusFilter = nil; $0.prdAssociationFilter = .linked },
            { $0.prdAssociationFilter = .all; $0.visibilityFilter = .hidden },
            { $0.visibilityFilter = .all; $0.userEditFilter = .edited },
            { $0.userEditFilter = .all; $0.selectedFileKey = "missing" },
            { $0.selectedFileKey = nil; $0.selectedPageID = "missing" },
            { $0.selectedPageID = nil; $0.selectedSectionParentID = self.id("1:1") },
            { $0.selectedSectionParentID = nil; $0.selectedFolderID = "missing" },
            { $0.selectedFolderID = nil; $0.showsUnfiledSections = true },
            { $0.showsUnfiledSections = false; $0.showChanges = true },
            { $0.showChanges = false; $0.sectionSort = .name }
        ]
        let expected: [Set<String>] = [["1:1", "1:2"], [], [], [], [], ["3:1"], [], [], [], ["1:2"], [], ["1:1", "2:1", "3:1"], ["1:1", "2:1", "3:1"], ["1:1", "2:1", "3:1"]]
        for (index, change) in changes.enumerated() {
            _ = model.modules
            let before = model.derivedDataCacheStatistics.filteredModulesBuilds
            change(model)
            XCTAssertEqual(ids(model.modules), expected[index], "Filter transition \(index)")
            XCTAssertEqual(model.derivedDataCacheStatistics.filteredModulesBuilds, before + 1)
            _ = model.modules
            XCTAssertEqual(model.derivedDataCacheStatistics.filteredModulesBuilds, before + 1)
        }
    }

    @MainActor func testProgressTitleChangesAndRecentOrderInvalidateWarmLists() async throws {
        let model = try await makeModel()
        model.statusFilter = .done
        XCTAssertTrue(model.modules.isEmpty)
        model.state.progress[id("2:1")] = ModuleProgress(platforms: ["general": .init(status: .done, needsReview: true)], localTitle: "Custom beta")
        XCTAssertEqual(ids(model.modules), ["2:1"])
        model.statusFilter = nil; model.query = "Custom beta"
        XCTAssertEqual(ids(model.modules), ["2:1"])
        model.state.progress[id("2:1")]?.localTitle = "Renamed beta"
        XCTAssertTrue(model.modules.isEmpty)
        model.query = ""; model.sectionSort = .recentChanges
        _ = model.modules
        model.state.changes.append(.init(fileKey: file, nodeID: "3:1", moduleName: "Gamma", kind: .modified, summary: "Synthetic change"))
        XCTAssertEqual(model.modules.first?.nodeID, "3:1")
    }

    @MainActor func testFolderMutationAndHiddenAncestorsInvalidateOwnershipAndReview() async throws {
        let model = try await makeModel()
        let parent = try XCTUnwrap(model.allModules.first { $0.nodeID == "1:1" })
        let before = model.derivedDataCacheStatistics.folderOwnershipBuilds
        XCTAssertEqual(ids(model.browsableChildSections(for: parent)), ["1:2"])
        XCTAssertEqual(model.derivedDataCacheStatistics.folderOwnershipBuilds, before, "Unscoped child counts need no folder index")
        warm(model)
        model.sectionFolders.append(.init(id: "folder-a", title: "Folder", sectionIDs: [id("1:1")]))
        XCTAssertEqual(model.folderOwnership[id("1:2")], "folder-a")
        XCTAssertEqual(ids(model.modules), ["2:1", "3:1"])
        model.state.progress[id("1:2")] = ModuleProgress(platforms: ["general": .init(needsReview: true)])
        XCTAssertEqual(model.folderReviewCounts["folder-a"], 1)
        model.excludedModuleIDs.insert(id("1:1"))
        XCTAssertNil(model.folderReviewCounts["folder-a"])
        XCTAssertTrue(model.browsableChildSections(for: parent).isEmpty)
        model.excludedModuleIDs.removeAll()
        model.sectionFolders[0].sectionIDs = [id("2:1")]
        XCTAssertNil(model.folderOwnership[id("1:2")])
        XCTAssertEqual(ids(model.modules), ["1:1", "3:1"])
        model.sectionFolders.removeAll()
        XCTAssertEqual(ids(model.modules), ["1:1", "2:1", "3:1"])
    }

    @MainActor func testPRDRefreshAndPendingNotesInvalidateWarmCriteria() async throws {
        let model = try await makeModel()
        model.prdAssociationFilter = .linked
        XCTAssertTrue(model.modules.isEmpty)
        _ = try PRDStore(directory: model.projectDirectory).addLink(URL(string: "https://example.com/fixture")!, title: "Fixture", sectionID: id("2:1"))
        await model.refreshPRDAssociations()
        XCTAssertEqual(ids(model.modules), ["2:1"])
        model.prdAssociationFilter = .all; model.userEditFilter = .edited
        XCTAssertTrue(model.modules.isEmpty)
        let beta = try XCTUnwrap(model.allModules.first { $0.nodeID == "2:1" })
        model.isBusy = true
        XCTAssertTrue(model.setNotes("Pending fixture note", for: beta))
        XCTAssertEqual(ids(model.modules), ["2:1"], "Pending draft changes criteria before its workspace merge")
        model.isBusy = false; await model.waitForLocalWrites()
        XCTAssertEqual(ids(model.modules), ["2:1"])
    }

    @MainActor func testCompletenessCachePreservesCanRestrictValidationAfterSourceChanges() async throws {
        let model = try await makeModel()
        XCTAssertEqual(model.incompleteSyncFileCount, 0)
        let snapshot = try XCTUnwrap(model.state.snapshots[file])
        model.state.snapshots[file]?.pages.removeAll()
        XCTAssertEqual(model.incompleteSyncFileCount, 1, "An unchanged scope label cannot replace actual coverage validation")
        model.state.snapshots[file] = snapshot
        XCTAssertEqual(model.incompleteSyncFileCount, 0)
        model.state.incompleteSnapshots[file] = snapshot
        XCTAssertEqual(model.incompleteSyncFileCount, 1)
        model.state.incompleteSnapshots.removeAll()
        XCTAssertEqual(model.incompleteSyncFileCount, 0)
    }

    @MainActor func testLoadingScopeAndProjectSwitchDoNotReuseOtherWorkspaceCaches() async throws {
        let model = try await makeModel()
        let firstProject = model.selectedProjectID
        warm(model)
        await model.applyFocusScopes([file: .selected(pageIDs: [], rootIDs: ["2:1"])], groupID: UUID().uuidString, groupName: "Only beta")
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(ids(model.modules), ["2:1"])
        XCTAssertEqual(model.incompleteSyncFileCount, 0)
        warm(model)
        let created = await model.createProject(name: "Other cache fixture")
        XCTAssertTrue(created)
        XCTAssertTrue(model.modules.isEmpty)
        XCTAssertTrue(model.folderOwnership.isEmpty)
        XCTAssertEqual(model.incompleteSyncFileCount, 0)
        await model.switchProject(id: firstProject)
        XCTAssertEqual(ids(model.modules), ["2:1"])
        XCTAssertEqual(model.incompleteSyncFileCount, 0)
    }
}
