import XCTest
@testable import FigmaWorkbenchCore

final class LoadingGroupTests: XCTestCase {
    func testCoveredLiveGroupDoesNotReadUnusedDiskObservation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = LoadingGroupCache(directory: directory)
        let source = try SyntheticFixture.inventory()
        var state = WorkspaceState(); try state.apply(snapshot: source)
        let group = LoadingGroup(name: "Covered", scopes: [source.fileKey: .selected(pageIDs: ["100:1"], rootIDs: [])])
        try cache.save(state, groupID: group.id)
        // An unused old group payload must not be decoded or block a live-only switch.
        try Data("invalid cached JSON".utf8).write(to: cache.directory.appendingPathComponent(group.id + ".json"))
        let result = try cache.selecting(group, from: state)
        XCTAssertEqual(result.snapshots[source.fileKey]?.pages.map(\.id), ["100:1"])
        XCTAssertNil(result.lastCompleteSnapshots[source.fileKey], "Metadata-only inventory must not invent a complete baseline")
    }

    func testGroupsShareProgressAndHistoryButKeepSeparateTreesOnRestart() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = LoadingGroupCache(directory: directory)
        var current = WorkspaceState()
        let source = try SyntheticFixture.inventory()
        try current.apply(snapshot: source)
        let groupA = LoadingGroup(name: "A", scopes: [source.fileKey: .selected(pageIDs: ["100:1"], rootIDs: [])])
        let groupB = LoadingGroup(name: "B", scopes: [source.fileKey: .selected(pageIDs: ["100:2"], rootIDs: [])])
        var a = try cache.selecting(groupA, from: current)
        a.setNotes(moduleID: source.fileKey + ":200:1", notes: "Keep shared notes")
        a.setStatus(moduleID: source.fileKey + ":200:1", platform: .general, status: .done)
        try cache.save(a, groupID: groupA.id)
        var b = try cache.selecting(groupB, from: current)
        b.progress = a.progress
        try cache.save(b, groupID: groupB.id)
        let restored = try LoadingGroupCache(directory: directory).selecting(groupA, from: b)
        XCTAssertEqual(restored.snapshots[source.fileKey]?.pages.map(\.id), ["100:1"])
        XCTAssertEqual(restored.progress[source.fileKey + ":200:1"]?.notes, "Keep shared notes")
        XCTAssertEqual(restored.progress[source.fileKey + ":200:1"]?.platforms["general"]?.status, .done)
        XCTAssertEqual(restored.changes.count, a.changes.count)
        XCTAssertFalse(restored.snapshots[source.fileKey]?.nodes.contains(where: { $0.id == "200:3" }) ?? true)
        XCTAssertThrowsError(try cache.save(a, groupID: "../escape"))
    }

    func testGroupExpansionKeepsExistingSubtreeWithoutInventingCoverage() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let snapshot = try SyntheticFixture.inventory()
        var state = WorkspaceState(); try state.apply(snapshot: snapshot)
        let cache = LoadingGroupCache(directory: directory)
        let a = LoadingGroup(name: "A", scopes: [snapshot.fileKey: .selected(pageIDs: ["100:1"], rootIDs: [])])
        let small = try cache.selecting(a, from: state)
        try cache.save(small, groupID: a.id)
        let expanded = LoadingGroup(id: a.id, name: "A+", scopes: [snapshot.fileKey: .all])
        let result = try cache.selecting(expanded, from: small)
        XCTAssertFalse(result.snapshots[snapshot.fileKey]!.canRestrict(to: .all))
        XCTAssertEqual(result.snapshots[snapshot.fileKey]?.pages.map(\.id), ["100:1"])
    }
}
