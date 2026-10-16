import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class WatchHiddenBatchTests: XCTestCase {
    private let epoch = Date(timeIntervalSince1970: 1_800_000_000)
    private func section(_ id: String, project: String = "project", date: Date? = nil) -> WatchHiddenSection {
        WatchHiddenSection(projectID: project, fileKey: "synthetic-file", nodeID: id, title: id, hiddenAt: date ?? epoch)
    }
    private func subscription(_ id: String) -> WatchSubscription {
        WatchSubscription(projectID: "project", projectName: "Synthetic", fileKey: "synthetic-file", nodeID: id, title: id, kind: .section, createdAt: epoch)
    }
    func testHideOnlyChangesSelectedVisibleSectionsAndDeduplicates() throws {
        var state = WatchState(); let a = section("a"), b = section("b"), c = section("c")
        state.hide(a); state.hide(c)
        let undo = try XCTUnwrap(state.setHidden([a, b, b], projectID: "project", hidden: true))
        XCTAssertEqual(undo.count, 1); XCTAssertEqual(undo.changedIDs, [b.id])
        XCTAssertEqual(state.hiddenSections, [a, c, b])
        try state.undoHiddenBatch(undo)
        XCTAssertEqual(state.hiddenSections, [a, c])
    }
    func testRestoreUndoPreservesOriginalRecordMetadataAndOrder() throws {
        var state = WatchState(); let sections = ["a", "b", "c", "d"].map { section($0) }
        sections.forEach { state.hide($0) }
        let undo = try XCTUnwrap(state.setHidden([section("d", date: epoch.addingTimeInterval(10)), section("b")], projectID: "project", hidden: false))
        XCTAssertEqual(state.hiddenSections, [sections[0], sections[2]])
        try state.undoHiddenBatch(undo)
        XCTAssertEqual(state.hiddenSections, sections)
    }
    func testUndoPreservesLaterUnrelatedVisibilitySubscriptionsAndPreferences() throws {
        var state = WatchState(); state.subscribe(subscription("a")); state.hide(section("unrelated"))
        let undo = try XCTUnwrap(state.setHidden([section("a"), section("b")], projectID: "project", hidden: true))
        state.unsubscribe(subscription("a").id); state.subscribe(subscription("new"))
        state.preferences.sound = true
        state.restoreHidden(section("unrelated").id); state.hide(section("later"))
        try state.undoHiddenBatch(undo)
        XCTAssertEqual(state.hiddenSections, [section("later")])
        XCTAssertEqual(state.subscriptions, [subscription("new")]); XCTAssertTrue(state.preferences.sound)
    }
    func testRestoreUndoKeepsUnrelatedRemovalsAndNewHiddenRecords() throws {
        var state = WatchState(); ["a", "b", "c", "d"].forEach { state.hide(section($0)) }
        let undo = try XCTUnwrap(state.setHidden([section("b"), section("d")], projectID: "project", hidden: false))
        state.restoreHidden(section("a").id); state.hide(section("later"))
        try state.undoHiddenBatch(undo)
        XCTAssertEqual(state.hiddenSections.map(\.nodeID), ["b", "c", "d", "later"])
    }
    func testNoopAndEmptySelectionDoNotCreateUndoOrChangeRecords() throws {
        var state = WatchState(); state.hide(section("a"))
        XCTAssertNil(try state.setHidden([section("a", date: epoch.addingTimeInterval(60))], projectID: "project", hidden: true))
        XCTAssertNil(try state.setHidden([section("b")], projectID: "project", hidden: false))
        XCTAssertNil(try state.setHidden([], projectID: "project", hidden: true))
        XCTAssertEqual(state.hiddenSections, [section("a")])
    }
    func testMixedProjectsAndInvalidIdentitiesRejectWholeCommand() throws {
        var state = WatchState(); state.hide(section("existing"))
        XCTAssertThrowsError(try state.setHidden([section("a"), section("b", project: "other")], projectID: "project", hidden: true))
        XCTAssertThrowsError(try state.setHidden([section("")], projectID: "project", hidden: true))
        XCTAssertThrowsError(try state.setHidden([section("a")], projectID: "", hidden: true))
        XCTAssertEqual(state.hiddenSections, [section("existing")])
    }
    func testProjectIsolationForIdenticalSourceIdentity() throws {
        var state = WatchState(); state.hide(section("a", project: "other"))
        let undo = try XCTUnwrap(state.setHidden([section("a")], projectID: "project", hidden: true))
        XCTAssertEqual(state.hiddenSections.count, 2)
        try state.undoHiddenBatch(undo)
        XCTAssertEqual(state.hiddenSections, [section("a", project: "other")])
    }
    func testUndoConflictRejectsAllChangesBeforeMutation() throws {
        var state = WatchState()
        let undo = try XCTUnwrap(state.setHidden([section("a"), section("b")], projectID: "project", hidden: true))
        state.restoreHidden(section("b").id)
        let beforeUndo = state.hiddenSections
        XCTAssertThrowsError(try state.undoHiddenBatch(undo))
        XCTAssertEqual(state.hiddenSections, beforeUndo)
    }
    func testUndoDoesNotOverrideLaterRehideWithNewMetadata() throws {
        var state = WatchState()
        let undo = try XCTUnwrap(state.setHidden([section("a")], projectID: "project", hidden: true))
        state.restoreHidden(section("a").id)
        let later = section("a", date: epoch.addingTimeInterval(50)); state.hide(later)
        XCTAssertThrowsError(try state.undoHiddenBatch(undo)); XCTAssertEqual(state.hiddenSections, [later])
    }
    func testRestoreUndoDoesNotOverrideLaterHide() throws {
        var state = WatchState(); state.hide(section("a"))
        let undo = try XCTUnwrap(state.setHidden([section("a")], projectID: "project", hidden: false))
        let later = section("a", date: epoch.addingTimeInterval(30)); state.hide(later)
        XCTAssertThrowsError(try state.undoHiddenBatch(undo)); XCTAssertEqual(state.hiddenSections, [later])
    }
    func testBatchAndUndoRoundTripThroughActualStore() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("layrune-watch-batch-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WatchStateStore(directory: directory)
        var state = WatchState(); state.hide(section("existing")); state.subscribe(subscription("a"))
        let undo = try XCTUnwrap(state.setHidden([section("a"), section("b")], projectID: "project", hidden: true))
        try store.save(state)
        var loaded = try store.load(); XCTAssertEqual(loaded.hiddenSections, state.hiddenSections)
        try loaded.undoHiddenBatch(undo); try store.save(loaded)
        let restored = try store.load()
        XCTAssertEqual(restored.hiddenSections, [section("existing")]); XCTAssertEqual(restored.subscriptions, [subscription("a")])
    }
}
