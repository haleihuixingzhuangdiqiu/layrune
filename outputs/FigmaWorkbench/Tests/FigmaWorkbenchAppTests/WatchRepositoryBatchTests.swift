import Foundation
import XCTest
@testable import FigmaWorkbench
import FigmaWorkbenchCore

final class WatchRepositoryBatchTests: XCTestCase {
    private var directory: URL!
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("layrune-watch-repository-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }
    override func tearDownWithError() throws { if let directory { try FileManager.default.removeItem(at: directory) } }
    private func section(_ id: String) -> WatchHiddenSection {
        WatchHiddenSection(projectID: "project", fileKey: "synthetic-file", nodeID: id, title: id, hiddenAt: Date(timeIntervalSince1970: 1_800_000_000))
    }
    func testBatchAndUndoUseLatestRepositoryStateWithoutOverwritingSubscription() async throws {
        let repository = WatchRepository(directory: directory)
        let (_, result) = try await repository.setHidden([section("a"), section("b")], projectID: "project", hidden: true)
        let undo = try XCTUnwrap(result)
        let subscribed = WatchSubscription(projectID: "project", projectName: "Synthetic", fileKey: "synthetic-file", nodeID: "later", title: "Later", kind: .section)
        _ = try await repository.update { $0.subscribe(subscribed) }
        let restored = try await repository.undoHidden(undo)
        XCTAssertTrue(restored.hiddenSections.isEmpty); XCTAssertEqual(restored.subscriptions, [subscribed])
        let disk = try WatchStateStore(directory: directory).load()
        XCTAssertTrue(disk.hiddenSections.isEmpty); XCTAssertEqual(disk.subscriptions, [subscribed])
    }
    func testFailedSaveDoesNotPublishPartialBatchInRepository() async throws {
        let repository = WatchRepository(directory: directory)
        _ = try await repository.setHidden([section("existing")], projectID: "project", hidden: true)
        let url = WatchStateStore(directory: directory).url
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        do {
            _ = try await repository.setHidden([section("a"), section("b")], projectID: "project", hidden: true)
            XCTFail("Save should fail when its destination is a directory")
        } catch { }
        let state = try await repository.read()
        XCTAssertEqual(state.hiddenSections, [section("existing")])
    }
    func testNoopDoesNotRewritePersistedFile() async throws {
        let repository = WatchRepository(directory: directory)
        _ = try await repository.setHidden([section("a")], projectID: "project", hidden: true)
        let url = WatchStateStore(directory: directory).url
        let sentinel = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.modificationDate: sentinel], ofItemAtPath: url.path)
        let original = try Data(contentsOf: url)
        let (_, undo) = try await repository.setHidden([section("a")], projectID: "project", hidden: true)
        XCTAssertNil(undo); XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date, sentinel)
    }
    func testUndoConflictLeavesWholeDiskBatchUntouched() async throws {
        let repository = WatchRepository(directory: directory)
        let (_, result) = try await repository.setHidden([section("a"), section("b")], projectID: "project", hidden: true)
        let undo = try XCTUnwrap(result), bID = section("b").id
        _ = try await repository.update { $0.restoreHidden(bID) }
        let url = WatchStateStore(directory: directory).url, before = try Data(contentsOf: url)
        do { _ = try await repository.undoHidden(undo); XCTFail("Conflicting undo must fail") } catch { }
        XCTAssertEqual(try Data(contentsOf: url), before)
        let state = try await repository.read(); XCTAssertEqual(state.hiddenSections, [section("a")])
    }
}
