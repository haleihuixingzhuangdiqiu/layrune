import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class FolderBatchOperationTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private var store: SectionFolderStore { SectionFolderStore(directory: root) }
    private var index: URL { root.appendingPathComponent("organization/folders.json") }

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("layrune-folder-batch-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try fm.removeItem(at: root) }

    func testEmptySelectionDoesNotCreateAnIndex() throws {
        let status = try store.setStatus(ids: [], status: .planned)
        let order = try store.reorder(ids: [], beforeID: nil)
        XCTAssertEqual(status.folders, [])
        XCTAssertEqual(order.folders, [])
        XCTAssertNil(status.undo)
        XCTAssertNil(order.undo)
        XCTAssertFalse(fm.fileExists(atPath: index.path))
    }

    func testBatchStatusDeduplicatesPersistsAndLeavesOtherRecordsUntouched() throws {
        let a = try store.create(title: "A", sectionIDs: ["a", "unloaded-a"])
        let b = try store.create(title: "B", sectionIDs: ["b"])
        let other = try store.create(title: "Other", sectionIDs: ["unloaded-other"])
        let result = try store.setStatus(ids: [b.id, a.id, b.id], status: .planned)
        XCTAssertNotNil(result.undo)
        XCTAssertEqual(result.folders.map(\.id), [a.id, b.id, other.id])
        XCTAssertEqual(result.folders.map(\.status), [.planned, .planned, .notStarted])
        XCTAssertEqual(result.folders.map(\.sectionIDs), [a.sectionIDs, b.sectionIDs, other.sectionIDs])
        XCTAssertEqual(result.folders[2], other)
        XCTAssertEqual(try SectionFolderStore(directory: root).list(), result.folders)
        let restored = try store.undo(XCTUnwrap(result.undo))
        XCTAssertEqual(restored.map(\.status), [.notStarted, .notStarted, .notStarted])
    }

    func testMissingOrDissolvedBatchTargetRejectsTheWholeWrite() throws {
        let a = try store.create(title: "A"), removed = try store.create(title: "Removed")
        try store.remove(id: removed.id)
        let bytes = try Data(contentsOf: index)
        for stale in [removed.id, UUID().uuidString.lowercased()] {
            XCTAssertThrowsError(try store.setStatus(ids: [a.id, stale], status: .done)) {
                XCTAssertEqual($0 as? SectionFolderStoreError, .missingFolder)
            }
            XCTAssertThrowsError(try store.reorder(ids: [a.id, stale], beforeID: nil)) {
                XCTAssertEqual($0 as? SectionFolderStoreError, .missingFolder)
            }
            XCTAssertThrowsError(try store.reorder(ids: [a.id], beforeID: stale)) {
                XCTAssertEqual($0 as? SectionFolderStoreError, .missingFolder)
            }
            XCTAssertEqual(try Data(contentsOf: index), bytes)
        }
    }

    func testNoOpStatusAndReorderDoNotWriteOrOfferUndo() throws {
        let a = try store.create(title: "A"), b = try store.create(title: "B")
        let bytes = try Data(contentsOf: index)
        let sentinel = Date(timeIntervalSince1970: 1_000_000_000)
        try fm.setAttributes([.modificationDate: sentinel], ofItemAtPath: index.path)
        XCTAssertNil(try store.setStatus(ids: [a.id, b.id], status: .notStarted).undo)
        XCTAssertNil(try store.reorder(ids: [b.id], beforeID: nil).undo)
        XCTAssertNil(try store.reorder(ids: [a.id], beforeID: b.id).undo)
        XCTAssertNil(try store.reorder(ids: [a.id, b.id], beforeID: a.id).undo)
        XCTAssertNil(try store.reorder(ids: [], beforeID: nil).undo)
        XCTAssertEqual(try Data(contentsOf: index), bytes)
        XCTAssertEqual(try fm.attributesOfItem(atPath: index.path)[.modificationDate] as? Date, sentinel)
    }

    func testStatusUndoRestoresOnlyChangedFieldsAndPreservesLaterMetadataOrderAndFolders() throws {
        let a = try store.create(title: "A", sectionIDs: ["a"])
        let b = try store.create(title: "B", sectionIDs: ["b"])
        let alreadyDone = try store.create(title: "Already done", sectionIDs: ["c"])
        _ = try store.setStatus(id: alreadyDone.id, status: .done)
        let change = try store.setStatus(ids: [a.id, b.id, alreadyDone.id], status: .done)
        let token = try XCTUnwrap(change.undo)
        let later = SectionFolderStore(directory: root)
        _ = try later.rename(id: a.id, title: "Renamed later")
        _ = try later.assign(sectionIDs: ["b", "later-member"], to: a.id)
        // This selected folder was already done, so the earlier operation does
        // not own its status and must preserve a subsequent edit to it.
        _ = try later.setStatus(id: alreadyDone.id, status: .blocked)
        _ = try later.reorder(ids: [b.id], beforeID: a.id)
        let added = try later.create(title: "Added later")
        let latest = try later.list()
        let restored = try store.undo(token)
        XCTAssertEqual(restored.map(\.id), latest.map(\.id))
        let byID = Dictionary(uniqueKeysWithValues: restored.map { ($0.id, $0) })
        XCTAssertEqual(byID[a.id]?.status, .notStarted)
        XCTAssertEqual(byID[b.id]?.status, .notStarted)
        XCTAssertEqual(byID[a.id]?.title, "Renamed later")
        XCTAssertEqual(byID[a.id]?.sectionIDs, ["a", "b", "later-member"])
        XCTAssertEqual(byID[b.id]?.sectionIDs, [])
        XCTAssertEqual(byID[alreadyDone.id]?.status, .blocked)
        XCTAssertEqual(byID[added.id], added)
        for beforeUndo in latest {
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(byID[beforeUndo.id]).updatedAt, beforeUndo.updatedAt)
        }
        try assertUndoRejectedWithoutWrite(token)
    }

    func testConflictingStatusRejectsUndoAtomicallyAcrossAllTargets() throws {
        let a = try store.create(title: "A"), b = try store.create(title: "B")
        let token = try XCTUnwrap(store.setStatus(ids: [a.id, b.id], status: .done).undo)
        _ = try store.setStatus(id: b.id, status: .inProgress)
        try assertUndoRejectedWithoutWrite(token)
        XCTAssertEqual(try store.list().map(\.status), [.done, .inProgress])
    }

    func testStatusUndoRejectsChangedThenChangedBackAcrossStoreInstances() throws {
        let a = try store.create(title: "A")
        let token = try XCTUnwrap(store.setStatus(ids: [a.id], status: .done).undo)
        let later = SectionFolderStore(directory: root)
        _ = try later.setStatus(id: a.id, status: .inProgress)
        _ = try later.setStatus(ids: [a.id], status: .done)
        try assertUndoRejectedWithoutWrite(token)
    }

    func testUnchangedStatusWriteDoesNotInvalidateUndo() throws {
        let a = try store.create(title: "A")
        let token = try XCTUnwrap(store.setStatus(ids: [a.id], status: .done).undo)
        _ = try store.setStatus(id: a.id, status: .done)
        XCTAssertNil(try store.setStatus(ids: [a.id], status: .done).undo)
        XCTAssertEqual(try store.undo(token).first?.status, .notStarted)
    }

    func testDissolvedTargetsCannotBeRestoredByStatusOrOrderUndo() throws {
        let a = try store.create(title: "A", sectionIDs: ["a"]), b = try store.create(title: "B")
        let status = try XCTUnwrap(store.setStatus(ids: [a.id, b.id], status: .done).undo)
        let order = try XCTUnwrap(store.reorder(ids: [a.id], beforeID: nil).undo)
        try store.remove(id: a.id)
        try assertUndoRejectedWithoutWrite(status)
        try assertUndoRejectedWithoutWrite(order)
        XCTAssertEqual(try store.list().map(\.id), [b.id])
        XCTAssertEqual(try store.list(includeRemoved: true).first { $0.id == a.id }?.sectionIDs, ["a"])
    }

    func testStableMultiMovePreservesFilteredAndDissolvedRecords() throws {
        let a = try store.create(title: "A", sectionIDs: ["a"])
        let filtered = try store.create(title: "Filtered", sectionIDs: ["unloaded"])
        let removed = try store.create(title: "Removed", sectionIDs: ["removed-member"])
        let c = try store.create(title: "C", sectionIDs: ["c"])
        let d = try store.create(title: "D", sectionIDs: ["d"])
        try store.remove(id: removed.id)
        let original = try store.list(includeRemoved: true)
        // Input selection order is deliberately reversed. Saved visual order wins.
        let result = try store.reorder(ids: [c.id, a.id, c.id], beforeID: d.id)
        XCTAssertEqual(result.folders.map(\.id), [filtered.id, a.id, c.id, d.id])
        let all = try store.list(includeRemoved: true)
        XCTAssertEqual(all.map(\.id), [filtered.id, removed.id, a.id, c.id, d.id])
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) }),
                       Dictionary(uniqueKeysWithValues: original.map { ($0.id, $0) }))
        XCTAssertEqual(try SectionFolderStore(directory: root).list(), result.folders)
        _ = try store.undo(XCTUnwrap(result.undo))
        XCTAssertEqual(try store.list(includeRemoved: true), original)
    }

    func testNilAnchorMovesStableBlockToEndWithoutDroppingUnselected() throws {
        let folders = try (0..<5).map { try store.create(title: "Folder \($0)") }
        let result = try store.reorder(ids: [folders[2].id, folders[0].id], beforeID: nil)
        XCTAssertEqual(result.folders.map(\.id), [folders[1], folders[3], folders[4], folders[0], folders[2]].map(\.id))
        XCTAssertNil(try store.reorder(ids: [folders[0].id, folders[2].id], beforeID: nil).undo)
    }

    func testOrderUndoPreservesLaterMetadataAndStatusChanges() throws {
        let a = try store.create(title: "A", sectionIDs: ["a"])
        let b = try store.create(title: "B", sectionIDs: ["b"])
        let c = try store.create(title: "C", sectionIDs: ["c"])
        let token = try XCTUnwrap(store.reorder(ids: [a.id], beforeID: nil).undo)
        _ = try store.rename(id: a.id, title: "Renamed after move")
        _ = try store.assign(sectionIDs: ["b", "late"], to: a.id)
        _ = try store.setStatus(ids: [a.id, c.id], status: .planned)
        let latest = try store.list()
        let restored = try store.undo(token)
        XCTAssertEqual(restored.map(\.id), [a.id, b.id, c.id])
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: restored.map { ($0.id, $0) }),
                       Dictionary(uniqueKeysWithValues: latest.map { ($0.id, $0) }))
        try assertUndoRejectedWithoutWrite(token)
    }

    func testConflictingOrderAndChangedThenChangedBackBothRejectUndo() throws {
        let a = try store.create(title: "A"), b = try store.create(title: "B"), c = try store.create(title: "C")
        let token = try XCTUnwrap(store.reorder(ids: [a.id], beforeID: nil).undo) // B, C, A
        _ = try store.reorder(ids: [a.id], beforeID: b.id) // A, B, C
        try assertUndoRejectedWithoutWrite(token)
        _ = try SectionFolderStore(directory: root).reorder(ids: [a.id], beforeID: nil) // B, C, A again
        XCTAssertEqual(try store.list().map(\.id), [b.id, c.id, a.id])
        try assertUndoRejectedWithoutWrite(token)
    }

    func testNewFolderAfterReorderRejectsUndoRatherThanDroppingIt() throws {
        let a = try store.create(title: "A"), b = try store.create(title: "B")
        let token = try XCTUnwrap(store.reorder(ids: [a.id], beforeID: nil).undo)
        let added = try store.create(title: "Added")
        try assertUndoRejectedWithoutWrite(token)
        XCTAssertEqual(try store.list().map(\.id), [b.id, a.id, added.id])
    }

    func testBothUndoKindsAreBoundToProjectEvenWithIdenticalIndexes() throws {
        let a = try store.create(title: "A"), b = try store.create(title: "B")
        let status = try XCTUnwrap(store.setStatus(ids: [a.id, b.id], status: .done).undo)
        let order = try XCTUnwrap(store.reorder(ids: [a.id], beforeID: nil).undo)
        let other = root.appendingPathComponent("other", isDirectory: true)
        let otherIndex = other.appendingPathComponent("organization/folders.json")
        try fm.createDirectory(at: otherIndex.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = try Data(contentsOf: index)
        try original.write(to: otherIndex)
        let otherStore = SectionFolderStore(directory: other)
        for token in [status, order] {
            XCTAssertThrowsError(try otherStore.undo(token)) {
                XCTAssertEqual($0 as? SectionFolderStoreError, .staleUndo)
            }
            XCTAssertEqual(try Data(contentsOf: otherIndex), original)
            XCTAssertEqual(try Data(contentsOf: index), original)
        }
    }

    func testBatchAndUndoNeverWritePRDsRequirementsMemberProgressOrAnotherProject() throws {
        let a = try store.create(title: "A", sectionIDs: ["a", "unloaded-a"]), b = try store.create(title: "B")
        let protected = ["workspace.json", "requirements/items.json", "requirements/tasks.json", "other/organization/folders.json"]
            .map { root.appendingPathComponent($0) }
        for (offset, file) in protected.enumerated() {
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("protected bytes \(offset)".utf8).write(to: file)
        }
        let original = try protected.map { try Data(contentsOf: $0) }
        let status = try XCTUnwrap(store.setStatus(ids: [a.id, b.id], status: .planned).undo)
        let order = try XCTUnwrap(store.reorder(ids: [a.id], beforeID: nil).undo)
        _ = try store.undo(status)
        _ = try store.undo(order)
        XCTAssertEqual(try protected.map { try Data(contentsOf: $0) }, original)
        XCTAssertEqual(try store.list().first?.sectionIDs, ["a", "unloaded-a"])
    }

    func testLegacyStatusReadAndNoOpRemainByteIdenticalBeforeBatchMutation() throws {
        let a = try store.create(title: "A"), b = try store.create(title: "B")
        var rows = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: index)) as? [[String: Any]])
        for i in rows.indices { rows[i].removeValue(forKey: "status") }
        try JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys]).write(to: index)
        let legacy = try Data(contentsOf: index)
        XCTAssertEqual(try store.list().map(\.status), [.notStarted, .notStarted])
        XCTAssertNil(try store.setStatus(ids: [a.id, b.id], status: .notStarted).undo)
        XCTAssertEqual(try Data(contentsOf: index), legacy)
        let result = try store.setStatus(ids: [a.id], status: .planned)
        XCTAssertEqual(result.folders.map(\.status), [.planned, .notStarted])
        _ = try store.undo(XCTUnwrap(result.undo))
        XCTAssertEqual(try store.list().map(\.status), [.notStarted, .notStarted])
    }

    func testDamagedIndexIsNeverReplacedByBatchOrUndo() throws {
        let a = try store.create(title: "A"), b = try store.create(title: "B")
        let token = try XCTUnwrap(store.setStatus(ids: [a.id], status: .planned).undo)
        let damaged = Data("{broken index".utf8)
        try damaged.write(to: index)
        XCTAssertThrowsError(try store.setStatus(ids: [a.id, b.id], status: .done))
        XCTAssertThrowsError(try store.reorder(ids: [a.id], beforeID: nil))
        XCTAssertThrowsError(try store.undo(token))
        XCTAssertEqual(try Data(contentsOf: index), damaged)
    }

    private func assertUndoRejectedWithoutWrite(_ token: SectionFolderBatchUndo,
                                               file: StaticString = #filePath, line: UInt = #line) throws {
        let bytes = try Data(contentsOf: index)
        XCTAssertThrowsError(try store.undo(token), file: file, line: line) {
            XCTAssertEqual($0 as? SectionFolderStoreError, .staleUndo, file: file, line: line)
        }
        XCTAssertEqual(try Data(contentsOf: index), bytes, file: file, line: line)
    }
}
