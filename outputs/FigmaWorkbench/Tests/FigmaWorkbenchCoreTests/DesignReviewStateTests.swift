import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class DesignReviewStateTests: XCTestCase {
    private let key = "DesignReviewFixture"
    private var sectionID: String { key + ":a" }

    private func snapshot(version: String = "1", text: String = "Original", name: String = "Section A",
                          includeA: Bool = true, added: Bool = false, moved: Bool = false,
                          nested: Bool = false) throws -> FileSnapshot {
        let page = moved ? "page2" : "page1"
        var firstChildren = ["b"]
        if includeA && !moved { firstChildren.insert("a", at: 0) }
        if added { firstChildren.append("c") }
        var nodes = [
            SourceNode(id: "root", name: "Document", type: "DOCUMENT", pageID: "", children: ["page1", "page2"]),
            SourceNode(id: "page1", name: "First", type: "CANVAS", pageID: "page1", parentID: "root", children: firstChildren),
            SourceNode(id: "page2", name: "Second", type: "CANVAS", pageID: "page2", parentID: "root", children: includeA && moved ? ["a"] : []),
            SourceNode(id: "b", name: "Unchanged", type: "SECTION", pageID: "page1", parentID: "page1")
        ]
        if includeA {
            nodes.append(SourceNode(id: "a", name: name, type: "SECTION", pageID: page, parentID: page,
                                    children: [nested ? "nested" : "text"]))
            if nested {
                nodes.append(SourceNode(id: "nested", name: "Nested", type: "SECTION", pageID: page,
                                        parentID: "a", children: ["text"]))
            }
            nodes.append(SourceNode(id: "text", name: "Copy", type: "TEXT", pageID: page,
                                    parentID: nested ? "nested" : "a", properties: ["characters": text]))
        }
        if added { nodes.append(SourceNode(id: "c", name: "New section", type: "SECTION", pageID: "page1", parentID: "page1")) }
        var result = FileSnapshot(fileKey: key, name: "Synthetic review", version: version,
                                  capturedAt: Date(timeIntervalSince1970: 1_750_000_000),
                                  pages: [.init(id: "page1", name: "First"), .init(id: "page2", name: "Second")],
                                  nodes: nodes, isComplete: true, origin: "test")
        try Importer.prepare(&result)
        return result
    }

    func testRealContentRenameMoveAdditionAndRemovalCreateDefaultReviewRecords() throws {
        let revisions: [(FileSnapshot, String, ChangeKind)] = [
            (try snapshot(version: "2", text: "Changed"), "a", .modified),
            (try snapshot(version: "2", name: "Renamed"), "a", .modified),
            (try snapshot(version: "2", moved: true), "a", .modified),
            (try snapshot(version: "2", added: true), "c", .added),
            (try snapshot(version: "2", includeA: false), "a", .removed)
        ]
        for (revision, nodeID, kind) in revisions {
            var state = WorkspaceState()
            try state.apply(snapshot: snapshot())
            XCTAssertTrue(state.progress.isEmpty)
            try state.apply(snapshot: revision)
            let id = key + ":" + nodeID
            let progress = try XCTUnwrap(state.progress[id]?.platforms["general"])
            XCTAssertEqual(progress.status, .notStarted)
            XCTAssertTrue(progress.needsReview)
            XCTAssertNil(progress.baselineHash)
            XCTAssertNil(progress.reviewedHash)
            XCTAssertEqual(state.changes.map(\.kind), [kind])
            XCTAssertEqual(state.changes.map(\.nodeID), [nodeID])
            XCTAssertEqual(Set(state.progress.keys), [id], "Unchanged modules need no new progress record")
        }
    }

    func testReviewPreservesEveryDevelopmentStateAndAllExistingPlatformEvidence() throws {
        for status in WorkStatus.allCases {
            var state = WorkspaceState()
            try state.apply(snapshot: snapshot())
            let original = ModuleProgress(platforms: [
                "general": PlatformProgress(status: status, baselineHash: "completed-proof", baselineFingerprintFormat: "figma-rest-v1",
                                            baselineVersion: "prior", reviewedHash: "reviewed-proof", reviewedFingerprintFormat: "figma-rest-v1"),
                "web": PlatformProgress(status: .notStarted),
                "android": PlatformProgress(status: .done, baselineHash: "android-proof"),
                "future-platform": PlatformProgress(status: .planned, reviewedHash: "future-proof")
            ], notes: "Keep notes", starred: true, platformTags: ["web"], localTitle: "Local title", materialSummary: "Summary")
            state.progress[sectionID] = original
            try state.apply(snapshot: snapshot(version: "2", text: "Changed"))
            var expected = original
            for platform in Array(expected.platforms.keys) { expected.platforms[platform]?.needsReview = true }
            XCTAssertEqual(state.progress[sectionID], expected, "Only review flags may change for \(status)")
            XCTAssertNil(state.progress[key + ":b"])
        }
    }

    func testLegacyPlatformOnlyProgressAcquiresOverallReviewWithoutLosingEvidence() throws {
        var state = WorkspaceState()
        try state.apply(snapshot: snapshot())
        let legacy = PlatformProgress(status: .done, baselineHash: "kept", baselineVersion: "previous")
        state.progress[sectionID] = ModuleProgress(platforms: ["ios": legacy], notes: "iOS note")
        try state.apply(snapshot: snapshot(version: "2", text: "Changed"))
        var expected = legacy; expected.needsReview = true
        XCTAssertEqual(state.progress[sectionID]?.platforms["ios"], expected)
        XCTAssertEqual(state.progress[sectionID]?.platforms["general"], PlatformProgress(status: .notStarted, needsReview: true))
        XCTAssertEqual(state.progress[sectionID]?.notes, "iOS note")
    }

    func testNestedSectionUpdateMarksBothChildAndParentWithoutProgress() throws {
        var state = WorkspaceState()
        try state.apply(snapshot: snapshot(nested: true))
        try state.apply(snapshot: snapshot(version: "2", text: "Changed descendant", nested: true))
        XCTAssertEqual(Set(state.changes.map(\.nodeID)), ["a", "nested"])
        XCTAssertEqual(Set(state.progress.keys), [sectionID, key + ":nested"])
        XCTAssertTrue(state.progress.values.allSatisfy { $0.platforms["general"] == PlatformProgress(status: .notStarted, needsReview: true) })
    }

    func testFirstImportMetadataBaselineAndVersionOnlyChangesDoNotInventReviews() throws {
        var state = WorkspaceState()
        var metadata = try snapshot()
        metadata.fingerprintFormat = "metadata-v1"
        metadata.version = nil
        try state.apply(snapshot: metadata)
        XCTAssertTrue(state.progress.isEmpty)
        XCTAssertTrue(state.changes.isEmpty)
        XCTAssertNil(state.lastCompleteSnapshots[key])
        try state.apply(snapshot: snapshot(version: "2", text: "First full content"))
        XCTAssertTrue(state.progress.isEmpty)
        XCTAssertTrue(state.changes.isEmpty)
        try state.apply(snapshot: snapshot(version: "3", text: "First full content"))
        XCTAssertTrue(state.progress.isEmpty)
        XCTAssertTrue(state.changes.isEmpty, "A remote version change alone cannot identify a design change")
    }

    func testAcknowledgmentSurvivesRestartRepeatAndOverlappingBaselineReplay() throws {
        var state = WorkspaceState()
        let first = try snapshot(), latest = try snapshot(version: "3", text: "Latest")
        try state.apply(snapshot: first)
        try state.apply(snapshot: latest)
        XCTAssertEqual(state.progress[sectionID]?.platforms["general"]?.needsReview, true)
        let eventIDs = state.changes.map(\.id)
        state.acknowledge(moduleID: sectionID, platform: .general, needsWork: false)
        let acknowledged = try XCTUnwrap(state.progress[sectionID])
        XCTAssertEqual(acknowledged.platforms["general"]?.status, .notStarted)
        XCTAssertEqual(acknowledged.platforms["general"]?.needsReview, false)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("layrune-review-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(directory: directory)
        try store.save(state)
        state = try store.load()
        try state.apply(snapshot: latest)
        XCTAssertEqual(state.progress[sectionID], acknowledged)
        // Loading groups may restore an older source reference while keeping shared progress/history.
        state.snapshots[key] = try snapshot(version: "2", text: "Another baseline")
        state.lastCompleteSnapshots[key] = state.snapshots[key]
        try state.apply(snapshot: latest)
        XCTAssertEqual(state.changes.map(\.id), eventIDs)
        XCTAssertEqual(state.progress[sectionID], acknowledged)
        try state.apply(snapshot: snapshot(version: "4", text: "Latest"))
        XCTAssertEqual(state.progress[sectionID], acknowledged)
        try state.apply(snapshot: snapshot(version: "5", text: "New change"))
        XCTAssertEqual(state.progress[sectionID]?.platforms["general"]?.needsReview, true)
        XCTAssertEqual(state.progress[sectionID]?.platforms["general"]?.status, .notStarted)
    }

    func testRemovedUnstartedSourceCanBeAcknowledgedWithoutRepeatedWarnings() throws {
        var state = WorkspaceState()
        try state.apply(snapshot: snapshot())
        let removed = try snapshot(version: "2", includeA: false)
        try state.apply(snapshot: removed)
        XCTAssertEqual(state.progress[sectionID]?.platforms["general"]?.needsReview, true)
        state.acknowledge(moduleID: sectionID, platform: .general, needsWork: false)
        XCTAssertEqual(state.progress[sectionID]?.platforms["general"]?.needsReview, false)
        try state.apply(snapshot: removed)
        XCTAssertEqual(state.progress[sectionID]?.platforms["general"]?.needsReview, false)
        XCTAssertEqual(state.changes.count, 1)
    }

    func testFailedPartialReadDoesNotCreateReviewAndNextCompleteReadStillDoes() throws {
        var state = WorkspaceState()
        try state.apply(snapshot: snapshot())
        var partial = try snapshot(version: "2", includeA: false, added: true)
        partial.isComplete = false
        try state.apply(snapshot: partial)
        XCTAssertTrue(state.progress.isEmpty)
        XCTAssertTrue(state.changes.isEmpty)
        XCTAssertEqual(state.snapshots[key]?.version, "1")
        XCTAssertNotNil(state.incompleteSnapshots[key])
        try state.apply(snapshot: snapshot(version: "2", includeA: false, added: true))
        XCTAssertEqual(Set(state.changes.map(\.kind)), [.added, .removed])
        XCTAssertEqual(Set(state.progress.keys), [sectionID, key + ":c"])
        XCTAssertTrue(state.progress.values.allSatisfy { $0.platforms["general"]?.needsReview == true })
    }

    func testSelectedScopeOnlyReviewsComparableIntersectionAndNeverGuessesRemoval() throws {
        let roots = FileFocusScope.selected(pageIDs: [], rootIDs: ["a"])
        let page = FileFocusScope.selected(pageIDs: ["page1"], rootIDs: [])
        var state = WorkspaceState()
        try state.apply(snapshot: snapshot().restricted(to: roots))
        XCTAssertTrue(state.progress.isEmpty)
        try state.apply(snapshot: snapshot(version: "2", text: "Changed", added: true).restricted(to: page))
        XCTAssertEqual(state.changes.map(\.nodeID), ["a"], "Newly followed scope establishes a baseline")
        XCTAssertEqual(Set(state.progress.keys), [sectionID])
        XCTAssertEqual(state.progress[sectionID]?.platforms["general"]?.needsReview, true)
        state.acknowledge(moduleID: sectionID, platform: .general, needsWork: false)
        try state.apply(snapshot: snapshot(version: "3", includeA: false, added: true).restricted(to: page))
        XCTAssertEqual(state.changes.count, 1, "Absence in selected coverage cannot prove source deletion")
        XCTAssertEqual(state.progress[sectionID]?.platforms["general"]?.needsReview, false)
        XCTAssertNil(state.progress[key + ":b"])
        XCTAssertNil(state.progress[key + ":c"])
    }
}
