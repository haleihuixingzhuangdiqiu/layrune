import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class SectionFolderStoreTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private var store: SectionFolderStore { SectionFolderStore(directory: root) }
    private var index: URL { root.appendingPathComponent("organization/folders.json") }

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("layrune-folders-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try fm.removeItem(at: root) }

    func testEmptyReadDoesNotCreateDataAndLegacyOptionalRemovedAtDecodes() throws {
        XCTAssertEqual(try store.list(), [])
        XCTAssertFalse(fm.fileExists(atPath: index.deletingLastPathComponent().path))
        let folder = try store.create(title: "  登录流程  ", sectionIDs: ["page:a", "page:b"])
        XCTAssertEqual(folder.title, "登录流程")
        var rows = try readRows()
        rows[0].removeValue(forKey: "removedAt")
        try writeRows(rows)
        XCTAssertEqual(try store.list().first, folder)
        XCTAssertNil(try store.list().first?.removedAt)
    }

    func testAssignMovesAtomicallyAndPreservesInputAndExistingOrder() throws {
        let first = try store.create(title: "First", sectionIDs: ["a", "unloaded-a", "b"])
        let second = try store.create(title: "Second", sectionIDs: ["c", "d"])
        let result = try store.assign(sectionIDs: ["b", "a", "b", "c"], to: second.id)
        XCTAssertEqual(result.first(where: { $0.id == first.id })?.sectionIDs, ["unloaded-a"])
        XCTAssertEqual(result.first(where: { $0.id == second.id })?.sectionIDs, ["c", "d", "b", "a"])
        XCTAssertEqual(try store.list(), result)
        XCTAssertEqual(result.flatMap(\.sectionIDs).count, Set(result.flatMap(\.sectionIDs)).count)
        let removed = try store.assign(sectionIDs: ["b", "a"], to: nil)
        XCTAssertEqual(removed.first(where: { $0.id == second.id })?.sectionIDs, ["c", "d"])
    }

    func testSetMembersReplacesOneSnapshotAndMovesOnlySelectedIDs() throws {
        let first = try store.create(title: "First", sectionIDs: ["a", "unloaded-a", "b"])
        let second = try store.create(title: "Second", sectionIDs: ["c", "unloaded-c"])
        let result = try store.setMembers(id: first.id, sectionIDs: ["c", "unloaded-a", "a", "c"])
        XCTAssertEqual(result.first(where: { $0.id == first.id })?.sectionIDs, ["c", "unloaded-a", "a"])
        XCTAssertEqual(result.first(where: { $0.id == second.id })?.sectionIDs, ["unloaded-c"])
        XCTAssertFalse(result.flatMap(\.sectionIDs).contains("b"))
        let before = try Data(contentsOf: index)
        _ = try store.setMembers(id: first.id, sectionIDs: ["c", "unloaded-a", "a"])
        XCTAssertEqual(try Data(contentsOf: index), before, "An unchanged selection must not rewrite the index")
    }

    func testCreateWithExistingMembersMigratesWithoutDuplicates() throws {
        let first = try store.create(title: "First", sectionIDs: ["a", "b"])
        let second = try store.create(title: "Second", sectionIDs: ["b", "new", "b"])
        XCTAssertEqual(second.sectionIDs, ["b", "new"])
        XCTAssertEqual(try store.list().first(where: { $0.id == first.id })?.sectionIDs, ["a"])
    }

    func testValidationAndMissingTargetLeaveEntireIndexUntouched() throws {
        let folder = try store.create(title: "A", sectionIDs: ["a"])
        let before = try Data(contentsOf: index)
        XCTAssertThrowsError(try store.create(title: " a "))
        XCTAssertThrowsError(try store.rename(id: folder.id, title: "\n"))
        XCTAssertThrowsError(try store.assign(sectionIDs: ["a", "\t"], to: folder.id))
        XCTAssertThrowsError(try store.assign(sectionIDs: ["a"], to: UUID().uuidString))
        XCTAssertThrowsError(try store.setMembers(id: UUID().uuidString, sectionIDs: ["a"]))
        XCTAssertEqual(try Data(contentsOf: index), before)
    }

    func testSoftDissolvePreservesMembershipHistoryAndAllOtherProjectData() throws {
        let prd = try PRDStore(directory: root).addLink(URL(string: "https://example.test/doc")!, title: "PRD", sectionID: "a")
        let requirements = RequirementStore(directory: root)
        let task = try requirements.create(title: "Feature", sourcePRDIDs: [prd.id], sectionIDs: ["a", "b"])
        _ = try requirements.setStatus(id: task.id, status: .done)
        let workspace = root.appendingPathComponent("workspace.json")
        try Data("opaque workspace and progress".utf8).write(to: workspace)
        let protected = [workspace, root.appendingPathComponent("requirements/items.json"), root.appendingPathComponent("requirements/tasks.json")]
        let original = try protected.map { try Data(contentsOf: $0) }
        let folder = try store.create(title: "Feature", sectionIDs: ["a", "b"])
        try store.remove(id: folder.id)
        XCTAssertTrue(try store.list().isEmpty)
        XCTAssertEqual(try store.list(includeRemoved: true).first?.sectionIDs, ["a", "b"])
        XCTAssertNotNil(try store.list(includeRemoved: true).first?.removedAt)
        XCTAssertThrowsError(try store.rename(id: folder.id, title: "Restore"))
        XCTAssertThrowsError(try store.assign(sectionIDs: ["a"], to: folder.id))
        XCTAssertThrowsError(try store.setMembers(id: folder.id, sectionIDs: []))
        _ = try store.create(title: "Feature", sectionIDs: ["b"])
        XCTAssertEqual(try protected.map { try Data(contentsOf: $0) }, original)
    }

    func testSeparateProjectDirectoriesCannotAffectEachOther() throws {
        let other = root.appendingPathComponent("other", isDirectory: true)
        try fm.createDirectory(at: other, withIntermediateDirectories: false)
        let own = try store.create(title: "Same name", sectionIDs: ["shared-id"])
        let otherStore = SectionFolderStore(directory: other)
        _ = try otherStore.create(title: "Same name", sectionIDs: ["shared-id"])
        XCTAssertThrowsError(try otherStore.assign(sectionIDs: ["shared-id"], to: own.id))
        XCTAssertEqual(try store.list(), [own])
        XCTAssertEqual(try otherStore.list().first?.sectionIDs, ["shared-id"])
    }

    func testDamagedOrDuplicateMembershipIndexIsNeverReplaced() throws {
        _ = try store.create(title: "One", sectionIDs: ["a"])
        _ = try store.create(title: "Two", sectionIDs: ["b"])
        let clean = try readRows()
        var bad = clean; bad[1]["sectionIDs"] = ["a"]
        try assertDamagedPreserved(bad)
        bad = clean; bad[0]["sectionIDs"] = ["a", "a"]
        try assertDamagedPreserved(bad)
        bad = clean; bad[1]["id"] = bad[0]["id"]
        try assertDamagedPreserved(bad)
        bad = clean; bad[1]["title"] = "ONE"
        try assertDamagedPreserved(bad)
        try Data("{invalid".utf8).write(to: index)
        let bytes = try Data(contentsOf: index)
        XCTAssertThrowsError(try store.list())
        XCTAssertThrowsError(try store.create(title: "New"))
        XCTAssertEqual(try Data(contentsOf: index), bytes)
    }

    func testSymlinkIndexDirectoryAndProjectAreRejectedWithoutTouchingTarget() throws {
        let target = root.appendingPathComponent("target.json")
        try Data("protected".utf8).write(to: target)
        try fm.createDirectory(at: index.deletingLastPathComponent(), withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: index, withDestinationURL: target)
        XCTAssertThrowsError(try store.create(title: "Unsafe"))
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "protected")
        try fm.removeItem(at: index.deletingLastPathComponent())
        let targetDirectory = root.appendingPathComponent("target-dir")
        try fm.createDirectory(at: targetDirectory, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: index.deletingLastPathComponent(), withDestinationURL: targetDirectory)
        XCTAssertThrowsError(try store.list())
        let alias = root.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: targetDirectory)
        XCTAssertThrowsError(try SectionFolderStore(directory: alias).create(title: "Unsafe"))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: targetDirectory.path).isEmpty)
    }

    func testIndependentStoreInstancesReadLatestMembershipBeforeSaving() throws {
        let secondStore = SectionFolderStore(directory: root)
        let first = try store.create(title: "First", sectionIDs: ["a", "unknown-a"])
        let second = try secondStore.create(title: "Second", sectionIDs: ["b"])
        _ = try store.assign(sectionIDs: ["b"], to: first.id)
        _ = try secondStore.rename(id: second.id, title: "Updated")
        XCTAssertEqual(try secondStore.list().first(where: { $0.id == first.id })?.sectionIDs, ["a", "unknown-a", "b"])
    }

    func testConcurrentInstancesSerializeMembershipTransactions() throws {
        let project = try XCTUnwrap(root)
        let target = try store.create(title: "Shared")
        let failures = FolderTestFailures()
        DispatchQueue.concurrentPerform(iterations: 16) { number in
            do {
                let independent = SectionFolderStore(directory: project)
                _ = try independent.assign(sectionIDs: ["member-\(number)"], to: target.id)
            } catch { failures.append(error) }
        }
        XCTAssertTrue(failures.errors.isEmpty)
        let loaded = try XCTUnwrap(store.list().first)
        XCTAssertEqual(Set(loaded.sectionIDs), Set((0..<16).map { "member-\($0)" }))
        XCTAssertEqual(loaded.sectionIDs.count, 16, "Concurrent append operations cannot lose or duplicate membership")
    }

    private func readRows() throws -> [[String: Any]] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: index)) as? [[String: Any]])
    }
    private func writeRows(_ rows: [[String: Any]]) throws {
        try JSONSerialization.data(withJSONObject: rows).write(to: index)
    }
    private func assertDamagedPreserved(_ rows: [[String: Any]]) throws {
        try writeRows(rows)
        let bytes = try Data(contentsOf: index)
        XCTAssertThrowsError(try store.list()) { XCTAssertEqual($0 as? SectionFolderStoreError, .damagedIndex) }
        XCTAssertThrowsError(try store.create(title: "New"))
        XCTAssertEqual(try Data(contentsOf: index), bytes)
    }
}

private final class FolderTestFailures: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Error] = []
    var errors: [Error] { lock.lock(); defer { lock.unlock() }; return stored }
    func append(_ error: Error) { lock.lock(); defer { lock.unlock() }; stored.append(error) }
}
