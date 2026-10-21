import Foundation
import Combine
import XCTest
@testable import FigmaWorkbench
import FigmaWorkbenchCore

/// Exercises production AppModel filtering against a tiny persisted, offline
/// project. The workspace and all source data are created under a fresh temp root.
final class FolderBrowsingModelTests: XCTestCase {
    private var directory: URL!
    private let fileKey = "synthetic-folder-browsing"

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("layrune-folder-model-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        if let directory { try FileManager.default.removeItem(at: directory) }
    }

    private func id(_ node: String) -> String { fileKey + ":" + node }
    private func ids(_ modules: [ModuleRecord]) -> Set<String> { Set(modules.map(\.nodeID)) }

    @MainActor private func makeModel(allGrouped: Bool = false) async throws -> AppModel {
        let projects = ProjectStore(root: directory)
        let catalog = try projects.bootstrap()
        let project = try projects.directory(for: catalog.selectedProjectID)
        func node(_ id: String, _ name: String, parent: String = "0:1", children: [String] = [], hidden: Bool = false) -> SourceNode {
            SourceNode(id: id, name: name, type: "SECTION", pageID: "0:1", parentID: parent, children: children,
                       properties: hidden ? ["visible": "false"] : [:])
        }
        let snapshot = FileSnapshot(fileKey: fileKey, name: "Synthetic folder browsing", version: "1",
            pages: [.init(id: "0:1", name: "Synthetic canvas")], nodes: [
                SourceNode(id: "0:1", name: "Synthetic canvas", type: "CANVAS", pageID: "0:1", children: ["1:1", "2:1", "3:1", "4:1"]),
                node("1:1", "Checkout overview", children: ["1:2", "1:4"]),
                node("1:2", "Address details", parent: "1:1", children: ["1:3"]),
                node("1:3", "Address verification", parent: "1:2"),
                node("1:4", "Billing special", parent: "1:1", children: ["1:5"]),
                node("1:5", "Billing nested", parent: "1:4"),
                node("2:1", "Profile settings"),
                node("3:1", "Loose checkout"),
                node("4:1", "Source hidden", hidden: true)
            ], isComplete: true, origin: "local synthetic test")
        var state = WorkspaceState()
        try state.apply(snapshot: snapshot)
        state.progress[id("1:2")] = ModuleProgress(
            platforms: [DevPlatform.general.rawValue: PlatformProgress(status: .inProgress, needsReview: true)],
            starred: true, platformTags: ["ios"], localTitle: "Address details edited")
        state.progress[id("2:1")] = ModuleProgress(platforms: [DevPlatform.general.rawValue: PlatformProgress(status: .done)])
        try WorkspaceStore(directory: project).save(state)
        let folders = SectionFolderStore(directory: project)
        _ = try folders.create(title: "Checkout delivery", sectionIDs: [id("1:1")] + (allGrouped ? [id("3:1"), id("4:1")] : []))
        _ = try folders.create(title: "Account records", sectionIDs: [id("2:1")])
        let model = AppModel(arguments: ["LayruneTests", "--offline-test", "--workspace", directory.path])
        await model.start()
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.isTestWorkspace)
        XCTAssertFalse(model.automaticSync)
        XCTAssertEqual(model.allModules.count, 8)
        return model
    }

    @MainActor private func folder(_ title: String, in model: AppModel) throws -> SectionFolder {
        try XCTUnwrap(model.sectionFolders.first { $0.title == title })
    }

    @MainActor func testAllGroupedRootRetainsFolderCardsWithoutScatteringMembers() async throws {
        let model = try await makeModel(allGrouped: true)
        XCTAssertTrue(model.isFolderOverview)
        XCTAssertTrue(model.modules.isEmpty)
        XCTAssertEqual(Set(model.visibleFolders.map(\.title)), ["Checkout delivery", "Account records"])
        let target = try folder("Checkout delivery", in: model)
        model.selectFolder(target.id)
        XCTAssertEqual(ids(model.modules), ["1:1", "3:1", "4:1"], "Ordinary folder browsing shows its direct members, not all nested descendants")
    }

    @MainActor func testSearchForMemberYieldsFolderAndOpeningPreservesSearchAndScope() async throws {
        let model = try await makeModel()
        let target = try folder("Checkout delivery", in: model)
        model.query = "Address"
        XCTAssertTrue(model.modules.isEmpty)
        XCTAssertEqual(model.visibleFolders.map(\.id), [target.id])
        XCTAssertEqual(ids(model.matchingModules), ["1:2", "1:3"])
        model.selectFolder(target.id, preservingFilters: true)
        XCTAssertEqual(model.query, "Address")
        XCTAssertEqual(model.selectedFolderID, target.id)
        XCTAssertEqual(ids(model.modules), ["1:2", "1:3"])
        XCTAssertTrue(model.visibleFolders.isEmpty)
    }

    @MainActor func testFolderTitleSearchMatchesContainedSectionsButKeepsThemFoldedAtRoot() async throws {
        let model = try await makeModel()
        let target = try folder("Checkout delivery", in: model)
        model.query = "delivery"
        XCTAssertTrue(model.modules.isEmpty)
        XCTAssertEqual(model.visibleFolders.map(\.id), [target.id])
        model.selectFolder(target.id, preservingFilters: true)
        XCTAssertEqual(ids(model.modules), ["1:1", "1:2", "1:3", "1:4", "1:5"])
    }

    @MainActor func testFolderTitleNeverBypassesStatusOrPlatformCriteria() async throws {
        let model = try await makeModel()
        let target = try folder("Checkout delivery", in: model)
        model.query = "delivery"
        model.statusFilter = .done
        XCTAssertTrue(model.visibleFolders.isEmpty)
        XCTAssertTrue(model.modules.isEmpty)
        model.setFolderStatus(.inProgress, folderID: target.id)
        model.statusFilter = .inProgress
        model.platformFilter = "ios"
        XCTAssertEqual(model.visibleFolders.map(\.id), [target.id])
        model.selectFolder(target.id, preservingFilters: true)
        XCTAssertEqual(model.query, "delivery")
        XCTAssertNil(model.statusFilter, "Folder status applies to the outer level, not its individual members")
        XCTAssertEqual(model.platformFilter, "ios")
        XCTAssertEqual(ids(model.modules), ["1:2"])
    }

    @MainActor func testFolderKeepsSourceHierarchyWhenParentAndChildrenWereFiledTogether() async throws {
        let model = try await makeModel()
        let target = try folder("Checkout delivery", in: model)
        try model.saveFolderMembers(id: target.id, members: [id("1:1"), id("1:2"), id("1:3"), id("1:4")], projectID: model.selectedProjectID)
        model.selectFolder(target.id)
        XCTAssertEqual(ids(model.modules), ["1:1"])
        let parent = try XCTUnwrap(model.allModules.first { $0.nodeID == "1:1" })
        model.enterSection(parent)
        XCTAssertEqual(ids(model.modules), ["1:2", "1:4"])
        model.leaveSection()
        XCTAssertEqual(ids(model.modules), ["1:1"])
        model.query = "Address"
        XCTAssertEqual(ids(model.modules), ["1:2", "1:3"], "Search may show direct matches with their source paths")
    }

    @MainActor func testParentWhoseChildrenAreFiledElsewhereDoesNotOfferEmptyNavigation() async throws {
        let model = try await makeModel()
        let outer = try folder("Checkout delivery", in: model)
        model.sectionFolders.append(SectionFolder(title: "Nested elsewhere", sectionIDs: [id("1:2"), id("1:4")]))
        let parent = try XCTUnwrap(model.allModules.first { $0.nodeID == "1:1" })
        model.selectFolder(outer.id)
        XCTAssertEqual(model.childSections(for: parent).count, 2)
        XCTAssertTrue(model.browsableChildSections(for: parent).isEmpty)
        model.selectFile(fileKey)
        XCTAssertEqual(model.browsableChildSections(for: parent).count, 2, "Source browsing retains the actual source hierarchy")
    }

    @MainActor func testFolderReviewIncludesNestedMembersAndPreservesFolderProgress() async throws {
        let model = try await makeModel()
        let target = try folder("Checkout delivery", in: model)
        model.setFolderStatus(.planned, folderID: target.id)
        XCTAssertEqual(model.folderReviewCount(target), 1)
        model.excludedModuleIDs = [id("1:2")]
        XCTAssertEqual(model.folderReviewCount(target), 0, "Folder badge counts only members its review queue can display")
        model.excludedModuleIDs = []
        model.showFolderReview(target)
        XCTAssertEqual(model.filter, .needsReview)
        XCTAssertEqual(ids(model.modules), ["1:2"])
        XCTAssertEqual(model.selectedFolder?.status, .planned)
        XCTAssertTrue(model.visibleFolders.isEmpty)
    }

    @MainActor func testFolderStatusIsIndependentAndFiltersTheFolderLevel() async throws {
        let model = try await makeModel()
        let target = try folder("Checkout delivery", in: model)
        let originalProgress = model.state.progress
        model.setFolderStatus(.planned, folderID: target.id)
        XCTAssertEqual(model.state.progress, originalProgress)
        model.statusFilter = .planned
        XCTAssertEqual(model.visibleFolders.map(\.id), [target.id])
        XCTAssertTrue(model.modules.isEmpty)
        model.query = "Address"
        XCTAssertEqual(model.visibleFolders.map(\.id), [target.id], "Folder status and member text can be combined")
        model.selectFolder(target.id, preservingFilters: true)
        XCTAssertNil(model.statusFilter)
        XCTAssertEqual(model.query, "Address")
        XCTAssertEqual(ids(model.modules), ["1:2", "1:3"])
        XCTAssertEqual(model.state.progress, originalProgress)
        XCTAssertEqual(model.selectedFolder?.status, .planned)
    }

    @MainActor func testUnloadedFolderCanBeFoundByTitleWithoutInventingFilterMatches() async throws {
        let model = try await makeModel()
        let unloaded = SectionFolder(title: "Unloaded archive", sectionIDs: [id("unloaded:1")])
        model.sectionFolders.append(unloaded)
        model.query = "Unloaded archive"
        XCTAssertEqual(model.visibleFolders.map(\.id), [unloaded.id])
        XCTAssertTrue(model.modules.isEmpty)
        model.statusFilter = .done
        XCTAssertTrue(model.visibleFolders.isEmpty, "A folder name alone cannot claim its unloaded members match a status")
    }

    @MainActor func testUnfiledExcludesDescendantsOfFiledParentsIncludingDuringSearch() async throws {
        let model = try await makeModel()
        model.selectFolder(nil, unfiled: true)
        XCTAssertEqual(ids(model.modules), ["3:1", "4:1"])
        model.query = "Address"
        XCTAssertTrue(model.modules.isEmpty)
        XCTAssertTrue(model.visibleFolders.isEmpty)
    }

    @MainActor func testNestedExplicitMembershipOverridesParentFolderDuringSearch() async throws {
        let model = try await makeModel()
        let outer = try folder("Checkout delivery", in: model)
        let nested = SectionFolder(title: "Billing delivery", sectionIDs: [id("1:4")])
        model.sectionFolders.append(nested)
        model.query = "Billing"
        XCTAssertEqual(model.visibleFolders.map(\.id), [nested.id])
        model.selectFolder(outer.id, preservingFilters: true)
        XCTAssertTrue(model.modules.isEmpty)
        model.selectFolder(nested.id, preservingFilters: true)
        XCTAssertEqual(ids(model.modules), ["1:4", "1:5"])
        model.selectFolder(nested.id)
        XCTAssertEqual(ids(model.modules), ["1:4"])
    }

    @MainActor func testFocusedQueuesRetainFiledNestedMembersWithoutFolderCards() async throws {
        let model = try await makeModel()
        model.filter = .starred
        XCTAssertFalse(model.isFolderOverview)
        XCTAssertTrue(model.visibleFolders.isEmpty)
        XCTAssertEqual(ids(model.modules), ["1:2"])
        model.showReviewQueue()
        XCTAssertEqual(model.filter, .needsReview)
        XCTAssertEqual(ids(model.modules), ["1:2"])
        model.filter = .inProgress
        XCTAssertEqual(ids(model.modules), ["1:2"])
    }

    @MainActor func testSourceNavigationRetainsFigmaHierarchyDespiteLocalFolders() async throws {
        let model = try await makeModel()
        model.selectPage("0:1", fileKey: fileKey)
        XCTAssertFalse(model.isFolderOverview)
        XCTAssertEqual(ids(model.modules), ["1:1", "2:1", "3:1", "4:1"])
        let parent = try XCTUnwrap(model.allModules.first { $0.nodeID == "1:1" })
        model.enterSection(parent)
        XCTAssertEqual(ids(model.modules), ["1:2", "1:4"])
    }

    @MainActor func testLocalHiddenListIncludesOnlyExplicitEntriesAndRestoreKeepsAncestorEffect() async throws {
        let model = try await makeModel()
        model.excludedModuleIDs = [id("1:1"), id("1:2")]
        model.query = "Address"
        XCTAssertTrue(model.matchingModules.isEmpty)
        model.query = ""
        model.filter = .hidden
        XCTAssertEqual(ids(model.modules), ["1:1", "1:2"], "Inherited hidden descendants are not separate restore records")
        model.excludedModuleIDs.remove(id("1:2"))
        XCTAssertEqual(ids(model.modules), ["1:1"])
        let child = try XCTUnwrap(model.allModules.first { $0.nodeID == "1:2" })
        XCTAssertTrue(model.isUserHidden(child), "Removing an explicit child record must not implicitly restore its hidden parent")
        model.excludedModuleIDs.remove(id("1:1"))
        XCTAssertTrue(model.modules.isEmpty)
        XCTAssertFalse(model.isUserHidden(child))
        model.filter = .starred
        XCTAssertEqual(ids(model.modules), ["1:2"])
    }

    @MainActor func testSourceHiddenFilterIsSeparateFromLocallyHiddenRestoreList() async throws {
        let model = try await makeModel()
        model.visibilityFilter = .hidden
        XCTAssertEqual(ids(model.modules), ["4:1"])
        model.visibilityFilter = .all
        model.filter = .hidden
        XCTAssertTrue(model.modules.isEmpty, "A Figma-hidden source does not create a local restore record")
        model.excludedModuleIDs = [id("3:1")]
        XCTAssertEqual(ids(model.modules), ["3:1"])
    }
    @MainActor func testNavigateUpMovesExactlyOneLevelAndKeepsFolderFiltersAndSourceContext() async throws {
        let model = try await makeModel()
        let scope = try folder("Checkout delivery", in: model)
        model.selectFolder(scope.id)
        model.selectedFileKey = fileKey; model.selectedPageID = "0:1"
        let parent = try XCTUnwrap(model.allModules.first { $0.nodeID == "1:1" })
        let child = try XCTUnwrap(model.allModules.first { $0.nodeID == "1:2" })
        model.enterSection(child)
        model.query = "address"; model.statusFilter = .inProgress; model.platformFilter = "ios"
        XCTAssertTrue(model.canNavigateUp)
        model.navigateUp()
        XCTAssertEqual(model.selectedSectionParentID, parent.id)
        XCTAssertEqual(model.selectedFolderID, scope.id)
        XCTAssertEqual(model.selectedFileKey, fileKey); XCTAssertEqual(model.selectedPageID, "0:1")
        XCTAssertEqual(model.query, "address"); XCTAssertEqual(model.statusFilter, .inProgress); XCTAssertEqual(model.platformFilter, "ios")
        model.isBusy = true; model.navigateUp()
        XCTAssertEqual(model.selectedSectionParentID, parent.id)
        model.isBusy = false; model.navigateUp()
        XCTAssertNil(model.selectedSectionParentID); XCTAssertEqual(model.selectedFolderID, scope.id)
        model.navigateUp()
        XCTAssertNil(model.selectedFolderID); XCTAssertFalse(model.canNavigateUp)
        XCTAssertEqual(model.query, "address"); XCTAssertEqual(model.statusFilter, .inProgress)
    }

    @MainActor func testFolderExportUsesExistingPermissionGateBeforeAnyOutput() async throws {
        let model = try await makeModel()
        let folder = try folder("Checkout delivery", in: model)
        let authorized = expectation(description: "Export gate called")
        var calls = 0
        model.protectedActionAuthorizer = { feature in
            calls += 1; XCTAssertEqual(feature, "ai_export"); authorized.fulfill(); return false
        }
        model.query = "matches nothing"; model.statusFilter = .done
        model.exportAIContext(for: folder)
        let review = try XCTUnwrap(model.folderAIExportReview)
        XCTAssertEqual(review.folder.title, folder.title)
        let scope = try await model.planFolderAIExport(review)
        XCTAssertEqual(scope.sections.count, 5); XCTAssertEqual(scope.roots.count, 1)
        XCTAssertEqual(calls, 0, "Opening/planning a review does not authorize or export")
        XCTAssertFalse(model.isBusy); XCTAssertNil(model.exportPhase)
        XCTAssertTrue(model.confirmFolderAIExport(review, scope: scope))
        await fulfillment(of: [authorized], timeout: 2)
        await Task.yield()
        XCTAssertFalse(model.isBusy); XCTAssertNil(model.exportPhase); XCTAssertNil(model.lastAIExportURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: model.aiExportDirectory.path))
    }

    @MainActor func testCancelledReviewAndStaleReviewCannotStartExport() async throws {
        let model = try await makeModel()
        let folder = try folder("Checkout delivery", in: model)
        var calls = 0
        model.protectedActionAuthorizer = { _ in calls += 1; return false }
        model.exportAIContext(for: folder)
        let review = try XCTUnwrap(model.folderAIExportReview)
        let scope = try await model.planFolderAIExport(review)
        model.folderAIExportReview = nil // Sheet Cancel.
        XCTAssertFalse(model.confirmFolderAIExport(review, scope: scope))
        model.exportAIContext(for: folder)
        let reopened = try XCTUnwrap(model.folderAIExportReview)
        try model.saveFolderMembers(id: folder.id, members: [id("1:2")], projectID: model.selectedProjectID)
        XCTAssertFalse(model.folderAIExportReviewIsCurrent(reopened))
        XCTAssertFalse(model.confirmFolderAIExport(reopened, scope: scope))
        let changedFolder = try XCTUnwrap(model.sectionFolders.first { $0.id == folder.id })
        model.exportAIContext(for: changedFolder)
        let fresh = try XCTUnwrap(model.folderAIExportReview)
        let freshScope = try await model.planFolderAIExport(fresh)
        model.state.snapshots[fileKey]?.version = "changed-while-reviewing"
        XCTAssertFalse(model.folderAIExportReviewIsCurrent(fresh))
        XCTAssertFalse(model.confirmFolderAIExport(fresh, scope: freshScope))
        XCTAssertEqual(calls, 0); XCTAssertNil(model.lastAIExportURL)
    }

    @MainActor func testExecutionRevalidatesSavedFolderAfterAuthorization() async throws {
        let model = try await makeModel()
        let folder = try folder("Checkout delivery", in: model)
        model.exportAIContext(for: folder)
        let review = try XCTUnwrap(model.folderAIExportReview)
        let scope = try await model.planFolderAIExport(review)
        let authorized = expectation(description: "Gate allowed but saved membership changed")
        let finished = expectation(description: "Actual export authorization rejected stale disk scope")
        let observation = model.$authorizingFeature.dropFirst().filter { !$0 }.sink { _ in finished.fulfill() }
        defer { observation.cancel() }
        model.protectedActionAuthorizer = { _ in
            _ = try! SectionFolderStore(directory: model.projectDirectory).setMembers(id: folder.id, sectionIDs: [self.id("1:2")])
            authorized.fulfill()
            return true
        }
        XCTAssertTrue(model.confirmFolderAIExport(review, scope: scope))
        await fulfillment(of: [authorized, finished], timeout: 2)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertNil(model.exportPhase); XCTAssertNil(model.lastAIExportURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: model.aiExportDirectory.path))
    }

    @MainActor func testDetailBackGesturePopsOneRouteThenClosesWithoutChangingWorkbenchScope() async throws {
        let model = try await makeModel()
        let folder = try folder("Checkout delivery", in: model)
        model.selectFolder(folder.id)
        let root = try XCTUnwrap(model.allModules.first { $0.nodeID == "1:1" })
        let child = try XCTUnwrap(model.allModules.first { $0.nodeID == "1:2" })
        model.enterSection(root)
        var route = [root, child], closes = 0
        var gesture = BrowseBackGesturePolicy()
        for phase in [BrowseBackGesturePolicy.Phase.began, .changed, .changed] {
            if gesture.receive(phase: phase, physicalX: 40, physicalY: 0, precise: true, momentum: false, allowed: true) {
                SectionDetailBackNavigation.perform(route: &route) { closes += 1 }
            }
        }
        XCTAssertEqual(route, [root]); XCTAssertEqual(closes, 0)
        SectionDetailBackNavigation.perform(route: &route) { closes += 1 }
        XCTAssertEqual(closes, 1)
        XCTAssertEqual(model.selectedSectionParentID, root.id); XCTAssertEqual(model.selectedFolderID, folder.id)
    }

    @MainActor func testNoteDraftsSurviveReopeningAndRemainIsolatedBySectionAndProject() async throws {
        let model = try await makeModel()
        let first = try XCTUnwrap(model.allModules.first { $0.nodeID == "1:1" })
        let second = try XCTUnwrap(model.allModules.first { $0.nodeID == "1:2" })
        let projectID = model.selectedProjectID
        let session = model.notesEditingSession(for: first, projectID: projectID)
        session.begin(); session.draft = "Only a memory draft"; session.cancel()
        XCTAssertTrue(model.notesEditingSession(for: first, projectID: projectID) === session)
        XCTAssertEqual(model.notesEditingSession(for: second, projectID: projectID).draft, "")
        XCTAssertEqual(model.notesEditingSession(for: first, projectID: "another-project").draft, "")
        XCTAssertEqual(model.notes(for: first), "")
        XCTAssertEqual(try WorkspaceStore(directory: model.projectDirectory).load().progress[first.id]?.notes ?? "", "")
    }

}
