import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class FocusScopeStoreTests: XCTestCase {
    private let key = "ScopeFixture"
    private let page = "0:1"
    private let first = "2:1"
    private let second = "3:1"

    private func snapshot(version: String = "1", firstName: String = "A", secondName: String = "B",
                          includeFirst: Bool = true) throws -> FileSnapshot {
        func node(_ id: String, _ type: String, _ name: String, _ parent: String?, _ children: [String], _ pageID: String = "0:1") -> SourceNode {
            SourceNode(id: id, name: name, type: type, pageID: pageID, parentID: parent, children: children)
        }
        var nodes = [
            node("0:0", "DOCUMENT", "File", nil, ["0:1", "0:2"], ""),
            node("0:1", "CANVAS", "Page One", "0:0", (includeFirst ? [first] : []) + [second]),
            node(second, "SECTION", secondName, page, ["3:2"]),
            node("3:2", "FRAME", "B Screen", second, []),
            node("0:2", "CANVAS", "Page Two", "0:0", ["4:1"], "0:2"),
            node("4:1", "SECTION", "C", "0:2", ["4:2"], "0:2"),
            node("4:2", "FRAME", "C Screen", "4:1", [], "0:2")
        ]
        if includeFirst {
            nodes.insert(contentsOf: [node(first, "SECTION", firstName, page, ["2:2"]),
                                      node("2:2", "FRAME", "A Screen", first, ["2:3"]),
                                      node("2:3", "TEXT", "A Text", "2:2", [])], at: 2)
        }
        var result = FileSnapshot(fileKey: key, name: "Synthetic", version: version,
                                  capturedAt: Date(timeIntervalSince1970: 1_750_000_000),
                                  pages: [.init(id: page, name: "Page One"), .init(id: "0:2", name: "Page Two")],
                                  nodes: nodes, isComplete: true, origin: "test")
        try Importer.prepare(&result)
        return result
    }

    private func root() throws -> URL {
        let result = FileManager.default.temporaryDirectory.appendingPathComponent("figman-focus-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: result, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: result) }
        return result
    }

    private func encoded(_ state: WorkspaceState) throws -> Data {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(state)
    }

    private func diskIndex(_ store: WorkspaceStore) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: store.fileURL)) as? [String: Any])
    }

    func testRootRestrictionKeepsClosedTreeAndNoSiblingTasks() throws {
        let original = try snapshot()
        let selected = try original.restricted(to: .selected(pageIDs: [], rootIDs: [first]))
        XCTAssertFalse(selected.isComplete)
        XCTAssertTrue(selected.isCompleteForScope)
        XCTAssertEqual(Set(selected.nodes.map(\.id)), ["0:0", page, first, "2:2", "2:3"])
        XCTAssertEqual(selected.nodes.first { $0.id == page }?.children, [first])
        XCTAssertEqual(selected.pages.map(\.id), [page])
        XCTAssertEqual(selected.records().map(\.nodeID), [first])
        XCTAssertEqual(selected.records().first?.contentHash, original.records().first { $0.nodeID == first }?.contentHash)
        XCTAssertFalse(selected.canRestrict(to: .all))
        XCTAssertFalse(selected.canRestrict(to: .selected(pageIDs: [page], rootIDs: [])))
        XCTAssertThrowsError(try selected.restricted(to: .selected(pageIDs: [], rootIDs: [second])))
        XCTAssertThrowsError(try original.restricted(to: .selected(pageIDs: [], rootIDs: ["2:2"])), "Nested frames are not selectable directory roots")
        XCTAssertFalse(original.canRestrict(to: .selected(pageIDs: [page], rootIDs: ["2:2"])), "A whole page cannot make a nested root selection valid")
    }

    func testReduceAndRestoreFocusPreservesWorkWithoutInventingRemovalsOrAdditions() throws {
        var state = WorkspaceState()
        try state.apply(snapshot: snapshot())
        let id = key + ":" + second
        state.setStatus(moduleID: id, platform: .general, status: .done)
        state.setNotes(moduleID: id, notes: "Keep this work")
        state.toggleStar(moduleID: id)
        try state.restrict(to: .selected(pageIDs: [], rootIDs: [first]), fileKey: key)
        XCTAssertTrue(state.changes.isEmpty)
        XCTAssertEqual(state.snapshots[key]?.records().map(\.nodeID), [first])
        XCTAssertFalse(state.lastCompleteSnapshots[key]?.nodes.contains { $0.id == second } ?? true)
        XCTAssertEqual(state.progress[id]?.notes, "Keep this work")
        try state.apply(snapshot: snapshot(version: "2", secondName: "B revised while outside focus"))
        XCTAssertTrue(state.changes.isEmpty, "Newly followed coverage establishes its baseline without invented events")
        XCTAssertEqual(state.progress[id]?.platforms["general"]?.status, .done)
        XCTAssertEqual(state.progress[id]?.platforms["general"]?.needsReview, false)
        XCTAssertEqual(state.progress[id]?.starred, true)
    }

    func testScopedChangesCompareOnlyPreviouslyFollowedIntersection() throws {
        var state = WorkspaceState()
        try state.apply(snapshot: snapshot().restricted(to: .selected(pageIDs: [], rootIDs: [first])))
        state.setStatus(moduleID: key + ":" + first, platform: .general, status: .inProgress)
        try state.apply(snapshot: snapshot(version: "2", firstName: "A revised", secondName: "B revised")
            .restricted(to: .selected(pageIDs: [page], rootIDs: [])))
        XCTAssertEqual(state.changes.map(\.nodeID), [first])
        XCTAssertEqual(state.changes.first?.kind, .modified)
        XCTAssertTrue(state.progress[key + ":" + first]?.platforms["general"]?.needsReview ?? false)
        XCTAssertEqual(state.progress[key + ":" + first]?.platforms["general"]?.status, .inProgress)
    }

    func testScopedMissingIsNotDeletionButWholeFileStillDetectsDeletion() throws {
        var scoped = WorkspaceState()
        try scoped.apply(snapshot: snapshot().restricted(to: .selected(pageIDs: [page], rootIDs: [])))
        try scoped.apply(snapshot: snapshot(version: "2", includeFirst: false).restricted(to: .selected(pageIDs: [page], rootIDs: [])))
        XCTAssertTrue(scoped.changes.isEmpty, "A source may have moved outside the selected page")
        var full = WorkspaceState()
        try full.apply(snapshot: snapshot())
        try full.apply(snapshot: snapshot(version: "2", includeFirst: false))
        XCTAssertEqual(full.changes.map(\.kind), [.removed])
        XCTAssertEqual(full.changes.first?.nodeID, first)
    }

    func testEmptyFocusSurvivesRestartAndRestoreEstablishesNewBaseline() throws {
        let empty = FileFocusScope.selected(pageIDs: [], rootIDs: [])
        XCTAssertTrue(empty.isEmpty)
        XCTAssertFalse(FileFocusScope.all.isEmpty)
        XCTAssertFalse(FileFocusScope.selected(pageIDs: [page], rootIDs: []).isEmpty)
        var state = WorkspaceState()
        try state.apply(snapshot: snapshot().restricted(to: .selected(pageIDs: [], rootIDs: [first])))
        let id = key + ":" + first
        state.setStatus(moduleID: id, platform: .general, status: .done)
        state.setNotes(moduleID: id, notes: "Preserved while unfollowed")
        try state.restrict(to: empty, fileKey: key)
        XCTAssertEqual(state.snapshots[key]?.nodes.map(\.id), ["0:0"])
        XCTAssertTrue(state.snapshots[key]?.pages.isEmpty ?? false)
        XCTAssertTrue(state.modules.isEmpty)
        XCTAssertTrue(state.unclassifiedRecords.isEmpty)
        XCTAssertTrue(state.lastCompleteSnapshots[key]?.focusScope.isEmpty ?? false)
        let store = WorkspaceStore(directory: try root())
        try store.save(state)
        state = try store.load()
        XCTAssertEqual(state.snapshots[key]?.focusScope, empty)
        XCTAssertEqual(state.progress[id]?.notes, "Preserved while unfollowed")
        try state.apply(snapshot: snapshot(version: "2", firstName: "Changed during pause")
            .restricted(to: .selected(pageIDs: [], rootIDs: [first])))
        XCTAssertTrue(state.changes.isEmpty, "Resuming attention is not a source addition or a reviewed change")
        XCTAssertEqual(state.progress[id]?.platforms["general"]?.status, .done)
        XCTAssertEqual(state.progress[id]?.platforms["general"]?.needsReview, false)
        try state.apply(snapshot: snapshot(version: "3", firstName: "Changed after resume")
            .restricted(to: .selected(pageIDs: [], rootIDs: [first])))
        XCTAssertEqual(state.changes.map(\.nodeID), [first])
        XCTAssertTrue(state.progress[id]?.platforms["general"]?.needsReview ?? false)
    }

    func testSamePageMoveIntoNewlyFollowedSectionIsModificationNeverRemoval() throws {
        var state = WorkspaceState()
        try state.apply(snapshot: snapshot().restricted(to: .selected(pageIDs: [], rootIDs: [first])))
        state.setStatus(moduleID: key + ":" + first, platform: .general, status: .inProgress)
        var moved = try snapshot(version: "2")
        let canvasIndex = try XCTUnwrap(moved.nodes.firstIndex { $0.id == page })
        let firstIndex = try XCTUnwrap(moved.nodes.firstIndex { $0.id == first })
        let secondIndex = try XCTUnwrap(moved.nodes.firstIndex { $0.id == second })
        moved.nodes[canvasIndex].children.removeAll { $0 == first }
        moved.nodes[firstIndex].parentID = second
        moved.nodes[secondIndex].children.append(first)
        try Importer.prepare(&moved)
        try state.apply(snapshot: moved.restricted(to: .selected(pageIDs: [page], rootIDs: [])))
        XCTAssertEqual(state.changes.map(\.nodeID), [first])
        XCTAssertEqual(state.changes.map(\.kind), [.modified])
        XCTAssertTrue(state.progress[key + ":" + first]?.platforms["general"]?.needsReview ?? false)
        XCTAssertEqual(state.progress[key + ":" + first]?.platforms["general"]?.status, .inProgress)
    }

    func testShrinkingPreservesExistingHistoryAndOnlyComparesRetainedCoverage() throws {
        var state = WorkspaceState()
        try state.apply(snapshot: snapshot())
        try state.apply(snapshot: snapshot(version: "2", secondName: "B changed"))
        let eventIDs = state.changes.map(\.id)
        XCTAssertEqual(eventIDs.count, 1)
        try state.restrict(to: .selected(pageIDs: [], rootIDs: [first]), fileKey: key)
        XCTAssertEqual(state.changes.map(\.id), eventIDs)
        try state.apply(snapshot: snapshot(version: "3", firstName: "A changed", secondName: "B changed again")
            .restricted(to: .selected(pageIDs: [], rootIDs: [first])))
        XCTAssertEqual(state.changes.map(\.nodeID), [second, first])
        XCTAssertFalse(state.changes.contains { $0.kind == .removed })
    }

    func testPartialObservationCannotRetainOutsideFocusOrReplaceCompleteSelectedTree() throws {
        var state = WorkspaceState()
        try state.apply(snapshot: snapshot().restricted(to: .selected(pageIDs: [], rootIDs: [first])))
        var partial = try snapshot(version: "2")
        partial.isComplete = false
        try state.apply(snapshot: partial)
        XCTAssertEqual(state.snapshots[key]?.version, "1")
        XCTAssertFalse(state.incompleteSnapshots[key]?.nodes.contains { $0.id == second } ?? true)
        XCTAssertFalse(state.incompleteSnapshots[key]?.isCompleteForScope ?? true)
        try state.restrict(to: .selected(pageIDs: [], rootIDs: []), fileKey: key)
        XCTAssertTrue(state.snapshots[key]?.records().isEmpty ?? false)
        XCTAssertNil(state.incompleteSnapshots[key])
    }

    func testLegacyV1IsReadAndBackedUpExactlyBeforeWritingSmallV2Index() throws {
        let directory = try root()
        let store = WorkspaceStore(directory: directory)
        var state = WorkspaceState(); try state.apply(snapshot: snapshot())
        // Strip new keys to simulate a backup produced before focus support existed.
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: encoded(state)) as? [String: Any])
        for field in ["snapshots", "lastCompleteSnapshots", "incompleteSnapshots"] {
            var values = object[field] as? [String: [String: Any]] ?? [:]
            for key in values.keys { values[key]?.removeValue(forKey: "focusScope"); values[key]?.removeValue(forKey: "isCompleteForScope") }
            object[field] = values
        }
        let original = try JSONSerialization.data(withJSONObject: object)
        try original.write(to: store.fileURL)
        let loaded = try store.load()
        XCTAssertEqual(loaded.snapshots[key]?.focusScope, .all)
        XCTAssertTrue(loaded.snapshots[key]?.isCompleteForScope ?? false)
        try store.save(loaded)
        let backup = try XCTUnwrap(store.lastMigrationBackupURL)
        XCTAssertEqual(try Data(contentsOf: backup), original)
        let index = try diskIndex(store)
        XCTAssertEqual(index["schemaVersion"] as? Int, 2)
        let current = try XCTUnwrap(index["snapshots"] as? [String: String])
        let baseline = try XCTUnwrap(index["lastCompleteSnapshots"] as? [String: String])
        XCTAssertEqual(current[key], baseline[key], "Equal active and baseline snapshots share one payload")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("sources").path).count, 1)
        XCTAssertFalse(String(decoding: try Data(contentsOf: store.fileURL), as: UTF8.self).contains("A Screen"))
        XCTAssertEqual(try store.load().snapshots[key], loaded.snapshots[key])
    }

    func testStatusSaveReusesSourceMtimeAndSameVersionChangedValueGetsNewPayload() throws {
        let store = WorkspaceStore(directory: try root())
        var state = WorkspaceState(); try state.apply(snapshot: snapshot())
        try store.save(state)
        let before = try XCTUnwrap((diskIndex(store)["snapshots"] as? [String: String])?[key])
        let url = store.directory.appendingPathComponent(before)
        let timestamp = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        state.setNotes(moduleID: key + ":" + first, notes: "New local note")
        state.setStatus(moduleID: key + ":" + first, platform: .general, status: .done)
        try store.save(state)
        XCTAssertEqual((try diskIndex(store)["snapshots"] as? [String: String])?[key], before)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date, timestamp)
        // Equality cannot be guessed from version/capture date/hash fields alone.
        let index = try XCTUnwrap(state.snapshots[key]?.nodes.firstIndex { $0.id == "2:3" })
        state.snapshots[key]?.nodes[index].properties["characters"] = "changed value at the same version and capture date"
        try store.save(state)
        XCTAssertNotEqual((try diskIndex(store)["snapshots"] as? [String: String])?[key], before)
        XCTAssertEqual(try store.load().progress[key + ":" + first]?.notes, "New local note")
    }

    func testSelfContainedBackupDoesNotRequireSourceFiles() throws {
        let store = WorkspaceStore(directory: try root())
        var state = WorkspaceState()
        try state.apply(snapshot: snapshot().restricted(to: .selected(pageIDs: [], rootIDs: [first])))
        state.setNotes(moduleID: key + ":" + first, notes: "Portable")
        try store.save(state)
        let portable = try encoded(try store.load())
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: portable) as? [String: Any])
        let snapshots = try XCTUnwrap(object["snapshots"] as? [String: [String: Any]])
        XCTAssertNotNil(snapshots[key]?["nodes"] as? [[String: Any]])
        let restored = WorkspaceStore(directory: try root())
        try portable.write(to: restored.fileURL)
        let loaded = try restored.load()
        XCTAssertEqual(loaded.snapshots[key]?.nodes.map(\.id), state.snapshots[key]?.nodes.map(\.id))
        XCTAssertEqual(loaded.progress[key + ":" + first]?.notes, "Portable")
    }

    func testSuccessfulRestrictionReclaimsOldPayloadAndRestartLoadsOnlyFocus() throws {
        let store = WorkspaceStore(directory: try root())
        var state = WorkspaceState(); try state.apply(snapshot: snapshot())
        try store.save(state)
        let oldReference = try XCTUnwrap((diskIndex(store)["snapshots"] as? [String: String])?[key])
        let unrelated = store.directory.appendingPathComponent("sources/keep.txt")
        let sentinel = Data("not owned by the source index".utf8)
        try sentinel.write(to: unrelated)
        try state.restrict(to: .selected(pageIDs: [], rootIDs: [first]), fileKey: key)
        try store.save(state)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.directory.appendingPathComponent(oldReference).path))
        XCTAssertEqual(try Data(contentsOf: unrelated), sentinel)
        let reopened = WorkspaceStore(directory: store.directory)
        let loaded = try reopened.load()
        XCTAssertEqual(loaded.snapshots[key]?.records().map(\.nodeID), [first])
        XCTAssertFalse(loaded.snapshots[key]?.nodes.contains { $0.id == second } ?? true)
        XCTAssertEqual(loaded.snapshots[key]?.focusScope, .selected(pageIDs: [], rootIDs: [first]))
    }

    func testLoadedStoreReusesExistingSourceForLocalRecordSave() throws {
        let directory = try root()
        var initial = WorkspaceState(); try initial.apply(snapshot: snapshot())
        try WorkspaceStore(directory: directory).save(initial)
        let activeStore = WorkspaceStore(directory: directory)
        var loaded = try activeStore.load()
        let reference = try XCTUnwrap((diskIndex(activeStore)["snapshots"] as? [String: String])?[key])
        let source = directory.appendingPathComponent(reference)
        let timestamp = try FileManager.default.attributesOfItem(atPath: source.path)[.modificationDate] as? Date
        loaded.setNotes(moduleID: key + ":" + first, notes: "saved after restart")
        try activeStore.save(loaded)
        XCTAssertEqual((try diskIndex(activeStore)["snapshots"] as? [String: String])?[key], reference)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: source.path)[.modificationDate] as? Date, timestamp)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("sources").path).count, 1)
    }

    func testCancelledMigrationKeepsLegacyFileAndRecoverableBackupThenCanRetry() async throws {
        let store = WorkspaceStore(directory: try root())
        var state = WorkspaceState(); try state.apply(snapshot: snapshot())
        state.setNotes(moduleID: key + ":" + first, notes: "legacy work")
        let original = try encoded(state)
        try original.write(to: store.fileURL)
        let loaded = try store.load()
        let task = Task.detached {
            try store.save(loaded, beforeCommit: { withUnsafeCurrentTask { $0?.cancel() } })
        }
        do { try await task.value; XCTFail("Expected cancellation") }
        catch is CancellationError { }
        catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertEqual(try Data(contentsOf: store.fileURL), original)
        let backup = try XCTUnwrap(store.lastMigrationBackupURL)
        XCTAssertEqual(try Data(contentsOf: backup), original)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: store.directory.appendingPathComponent("sources").path).isEmpty)
        XCTAssertEqual(try store.load().progress[key + ":" + first]?.notes, "legacy work")
        try store.save(loaded)
        XCTAssertEqual(try diskIndex(store)["schemaVersion"] as? Int, 2)
        XCTAssertEqual(try Data(contentsOf: backup), original)
        XCTAssertEqual(try store.load().progress[key + ":" + first]?.notes, "legacy work")
    }

    func testCancellationDoesNotPublishHalfRestrictedState() async throws {
        var state = WorkspaceState(); try state.apply(snapshot: snapshot())
        state.setNotes(moduleID: key + ":" + second, notes: "preserve on cancel")
        let original = state
        let task = Task.detached {
            var next = original
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                try next.restrict(to: .selected(pageIDs: [], rootIDs: []), fileKey: "ScopeFixture")
                return (next, false)
            } catch is CancellationError { return (next, true) }
        }
        let result = try await task.value
        XCTAssertTrue(result.1)
        XCTAssertEqual(result.0.snapshots[key], original.snapshots[key])
        XCTAssertEqual(result.0.lastCompleteSnapshots[key], original.lastCompleteSnapshots[key])
        XCTAssertEqual(result.0.progress[key + ":" + second]?.notes, "preserve on cancel")
    }

    func testCancelledDiskCommitPreservesPriorIndexAndOnlyItsReferencedPayloads() async throws {
        let store = WorkspaceStore(directory: try root())
        var state = WorkspaceState(); try state.apply(snapshot: snapshot())
        try store.save(state)
        let original = try Data(contentsOf: store.fileURL)
        let sourceDirectory = store.directory.appendingPathComponent("sources")
        let names = Set(try FileManager.default.contentsOfDirectory(atPath: sourceDirectory.path))
        try state.apply(snapshot: snapshot(version: "2", firstName: "revision"))
        let next = state
        let task = Task.detached {
            try store.save(next, beforeCommit: { withUnsafeCurrentTask { $0?.cancel() } })
        }
        do { try await task.value; XCTFail("Expected cancellation") }
        catch is CancellationError { }
        catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertEqual(try Data(contentsOf: store.fileURL), original)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: sourceDirectory.path)), names)
        XCTAssertEqual(try store.load().snapshots[key]?.version, "1")
    }

    func testRejectsEscapingOrSymlinkSourceReferencesWithoutChangingIndex() throws {
        let store = WorkspaceStore(directory: try root())
        var state = WorkspaceState(); try state.apply(snapshot: snapshot())
        try store.save(state)
        var index = try diskIndex(store)
        index["snapshots"] = [key: "../outside.json"]
        let corrupt = try JSONSerialization.data(withJSONObject: index)
        try corrupt.write(to: store.fileURL)
        XCTAssertThrowsError(try store.load())
        XCTAssertEqual(try Data(contentsOf: store.fileURL), corrupt)

        let secondStore = WorkspaceStore(directory: try root())
        try secondStore.save(state)
        let reference = try XCTUnwrap((diskIndex(secondStore)["snapshots"] as? [String: String])?[key])
        let source = secondStore.directory.appendingPathComponent(reference)
        let outside = (try root()).appendingPathComponent("outside.json")
        let sentinel = Data("untouched".utf8); try sentinel.write(to: outside)
        try FileManager.default.removeItem(at: source)
        try FileManager.default.createSymbolicLink(at: source, withDestinationURL: outside)
        XCTAssertThrowsError(try secondStore.load())
        XCTAssertEqual(try Data(contentsOf: outside), sentinel)
    }
}
