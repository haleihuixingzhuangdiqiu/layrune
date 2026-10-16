import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class SectionFolderBrowsingTests: XCTestCase {
    private func folder(_ id: String, _ members: [String], removed: Bool = false) -> SectionFolder {
        SectionFolder(id: id, title: id, sectionIDs: members, createdAt: .distantPast,
                      updatedAt: .distantPast, removedAt: removed ? .distantPast : nil)
    }

    func testDirectOwnershipAndUnfiledPreserveCandidateOrder() {
        let owners = SectionFolderBrowsing.ownership(folders: [folder("f", ["a"])], parentByID: [:], moduleIDs: ["a", "b", "c"])
        XCTAssertEqual(owners, ["a": "f"])
        XCTAssertEqual(SectionFolderBrowsing.unfiledIDs(["c", "a", "b", "c"], ownership: owners), ["c", "b"])
    }

    func testDescendantsInheritNearestFiledAncestorAndCannotLeakAsUnfiled() {
        let owners = SectionFolderBrowsing.ownership(folders: [folder("f", ["parent"])],
            parentByID: ["child": "parent", "grandchild": "child"], moduleIDs: ["parent", "child", "grandchild", "other"])
        XCTAssertEqual(owners, ["parent": "f", "child": "f", "grandchild": "f"])
        XCTAssertEqual(SectionFolderBrowsing.unfiledIDs(["child", "other", "grandchild"], ownership: owners), ["other"])
    }

    func testDirectChildMembershipOverridesParentAndFlowsToGrandchild() {
        let owners = SectionFolderBrowsing.ownership(folders: [folder("parent-folder", ["parent"]), folder("child-folder", ["child"])],
            parentByID: ["child": "parent", "grandchild": "child", "sibling": "parent"], moduleIDs: ["parent", "child", "grandchild", "sibling"])
        XCTAssertEqual(owners, ["parent": "parent-folder", "child": "child-folder", "grandchild": "child-folder", "sibling": "parent-folder"])
    }

    func testFolderDefaultShowsOnlyExplicitMembersAndFilteredViewIncludesOwnedDescendants() {
        let first = folder("first", ["parent"]), second = folder("second", ["child"])
        let ids = ["parent", "sibling", "child", "grandchild", "unfiled"]
        let owners = SectionFolderBrowsing.ownership(folders: [first, second],
            parentByID: ["sibling": "parent", "child": "parent", "grandchild": "child"], moduleIDs: Set(ids))
        XCTAssertEqual(SectionFolderBrowsing.members(ids, folder: first, ownership: owners, includeDescendants: false), ["parent"])
        XCTAssertEqual(SectionFolderBrowsing.members(ids, folder: first, ownership: owners, includeDescendants: true), ["parent", "sibling"])
        XCTAssertEqual(SectionFolderBrowsing.members(ids, folder: second, ownership: owners, includeDescendants: true), ["child", "grandchild"])
    }

    func testCycleWithoutExplicitOwnerTerminatesAndStaysUnfiled() {
        let owners = SectionFolderBrowsing.ownership(folders: [], parentByID: ["a": "b", "b": "a", "c": "a", "self": "self"], moduleIDs: ["a", "b", "c", "self"])
        XCTAssertTrue(owners.isEmpty)
    }

    func testCycleWithExplicitOwnerStillResolvesNearestMembership() {
        let owners = SectionFolderBrowsing.ownership(folders: [folder("first", ["a"]), folder("second", ["c"])],
            parentByID: ["a": "b", "b": "c", "c": "a", "d": "b"], moduleIDs: ["a", "b", "c", "d"])
        XCTAssertEqual(owners, ["a": "first", "b": "second", "c": "second", "d": "second"])
    }

    func testUnknownAncestorsCanResolveButOutputContainsOnlyLoadedModules() {
        let owners = SectionFolderBrowsing.ownership(folders: [folder("f", ["unloaded-parent", "unloaded-alone"])],
            parentByID: ["loaded-child": "unloaded-middle", "unloaded-middle": "unloaded-parent", "orphan": "missing"], moduleIDs: ["loaded-child", "orphan"])
        XCTAssertEqual(owners, ["loaded-child": "f"])
    }

    func testRemovedFolderDoesNotOwnOrContainMembers() {
        let removed = folder("removed", ["a"], removed: true)
        let owners = SectionFolderBrowsing.ownership(folders: [removed], parentByID: ["b": "a"], moduleIDs: ["a", "b"])
        XCTAssertTrue(owners.isEmpty)
        XCTAssertEqual(SectionFolderBrowsing.members(["a"], folder: removed, ownership: ["a": "removed"], includeDescendants: false), [])
    }

    func testAllGroupedOverviewStillHasContentAndDoesNotExposeMemberCards() {
        let folders = [folder("one", ["a"]), folder("two", ["b"])]
        let owners = SectionFolderBrowsing.ownership(folders: folders, parentByID: [:], moduleIDs: ["a", "b"])
        let result = SectionFolderBrowsing.overview(folders: folders, matchingSectionIDs: ["a", "b"], ownership: owners, hasActiveCriteria: false)
        XCTAssertTrue(result.hasContent)
        XCTAssertEqual(result.folders.map(\.id), ["one", "two"])
        XCTAssertTrue(result.unfiledIDs.isEmpty)
        XCTAssertEqual(result.matchCounts, ["one": 1, "two": 1])
    }

    func testFilteredOverviewUsesOnlyMatchingMembersAndNeverBroadensToOtherFolders() {
        let folders = [folder("one", ["a"]), folder("two", ["b"]), folder("empty", [])]
        let owners = SectionFolderBrowsing.ownership(folders: folders, parentByID: ["a-child": "a"], moduleIDs: ["a", "a-child", "b", "c"])
        let result = SectionFolderBrowsing.overview(folders: folders, matchingSectionIDs: ["a-child", "c", "a-child"], ownership: owners, hasActiveCriteria: true)
        XCTAssertEqual(result.folders.map(\.id), ["one"])
        XCTAssertEqual(result.matchCounts, ["one": 1])
        XCTAssertEqual(result.unfiledIDs, ["c"])
    }

    func testEmptyAndUnloadedFoldersRemainDiscoverableWithoutFilters() {
        let folders = [folder("empty", []), folder("unloaded", ["missing"])]
        let result = SectionFolderBrowsing.overview(folders: folders, matchingSectionIDs: [], ownership: [:], hasActiveCriteria: false)
        XCTAssertTrue(result.hasContent)
        XCTAssertEqual(result.folders.map(\.id), ["empty", "unloaded"])
        XCTAssertTrue(result.matchCounts.isEmpty)
        let filtered = SectionFolderBrowsing.overview(folders: folders, matchingSectionIDs: [], ownership: [:], hasActiveCriteria: true)
        XCTAssertFalse(filtered.hasContent)
    }

    func testDuplicateCandidateIDsDoNotInflateMatchesOrBatchCandidates() {
        let item = folder("f", ["a"])
        let owners = ["a": "f"]
        XCTAssertEqual(SectionFolderBrowsing.members(["a", "a"], folder: item, ownership: owners, includeDescendants: false), ["a"])
        let result = SectionFolderBrowsing.overview(folders: [item], matchingSectionIDs: ["a", "a", "b", "b"], ownership: owners, hasActiveCriteria: false)
        XCTAssertEqual(result.matchCounts, ["f": 1])
        XCTAssertEqual(result.unfiledIDs, ["b"])
    }
}
