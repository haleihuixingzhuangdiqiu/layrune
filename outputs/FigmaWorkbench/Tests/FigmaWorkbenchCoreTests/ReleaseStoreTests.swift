import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class ReleaseStoreTests: XCTestCase {
    private var temporary: URL!
    private var requirements: RequirementStore!
    private var releases: ReleaseStore!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        temporary = fm.temporaryDirectory.appendingPathComponent("figman-release-tests-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: temporary, withIntermediateDirectories: true)
        requirements = RequirementStore(directory: temporary)
        releases = ReleaseStore(directory: temporary)
    }

    override func tearDownWithError() throws { if let temporary { try fm.removeItem(at: temporary) } }

    private func prd() throws -> PRDAttachment {
        try PRDStore(directory: temporary).addLink(URL(string: "https://example.com/doc")!, title: "参考需求")
    }

    func testVersionsCanExistBeforePRDAndRejectInvalidOrDuplicateNames() throws {
        XCTAssertTrue(try releases.list().isEmpty)
        let version = try releases.create(title: "  Version 1  ", detail: "版本目标")
        XCTAssertEqual(version.title, "Version 1")
        XCTAssertEqual(try ReleaseStore(directory: temporary).list(), [version])
        XCTAssertTrue(try requirements.list().isEmpty)
        XCTAssertThrowsError(try releases.create(title: "version 1"))
        XCTAssertThrowsError(try releases.create(title: " "))
        XCTAssertThrowsError(try releases.create(title: "版本\n下一行"))
        let renamed = try releases.rename(id: version.id, title: "Version 2")
        XCTAssertEqual(renamed.detail, "版本目标")
        XCTAssertEqual(renamed.createdAt, version.createdAt)
    }

    func testMoveAndUnassignPreserveRequirementStatusContentAndFigmaState() throws {
        let first = try releases.create(title: "版本一")
        let second = try releases.create(title: "版本二")
        let source = try prd()
        let original = try requirements.create(title: "需求", detail: "包装 PRD 与 Figma", sourcePRDID: source.id,
                                               sectionID: "section-a", versionID: first.id)
        _ = try requirements.setStatus(id: original.id, status: .done)
        let workspace = temporary.appendingPathComponent("workspace.json")
        let bytes = Data("unchanged figma progress".utf8); try bytes.write(to: workspace)
        let moved = try requirements.setVersion(id: original.id, versionID: second.id)
        XCTAssertEqual(moved.versionID, second.id)
        XCTAssertEqual(moved.status, .done)
        XCTAssertEqual(moved.detail, original.detail)
        XCTAssertEqual(moved.sourcePRDID, original.sourcePRDID)
        XCTAssertEqual(moved.sectionID, original.sectionID)
        let unassigned = try requirements.setVersion(id: original.id, versionID: nil)
        XCTAssertNil(unassigned.versionID)
        XCTAssertEqual(unassigned.status, .done)
        XCTAssertEqual(try Data(contentsOf: workspace), bytes)
        XCTAssertEqual(try releases.list().count, 2)
    }

    func testArchivePreservesMembershipAndStatusButRejectsNewAssignmentsUntilRestored() throws {
        let version = try releases.create(title: "归档版本")
        let record = try requirements.create(title: "已关联", sourcePRDID: prd().id, versionID: version.id)
        _ = try requirements.setStatus(id: record.id, status: .inProgress)
        _ = try releases.archive(id: version.id)
        XCTAssertTrue(try releases.list().isEmpty)
        XCTAssertNotNil(try releases.list(includeArchived: true).first?.archivedAt)
        XCTAssertEqual(try requirements.list().first?.versionID, version.id)
        XCTAssertEqual(try requirements.list().first?.status, .inProgress)
        let unassigned = try requirements.create(title: "未归入", sourcePRDID: prd().id)
        XCTAssertThrowsError(try requirements.setVersion(id: unassigned.id, versionID: version.id))
        XCTAssertThrowsError(try requirements.create(title: "禁止新关联", sourcePRDID: prd().id, versionID: version.id))
        _ = try releases.restore(id: version.id)
        XCTAssertNil(try releases.list().first?.archivedAt)
        XCTAssertEqual(try requirements.setVersion(id: unassigned.id, versionID: version.id).versionID, version.id)
    }

    func testCrossProjectVersionCannotBeAssignedAndExistingRecordIsUnchanged() throws {
        let record = try requirements.create(title: "当前项目", sourcePRDID: prd().id)
        let other = temporary.appendingPathComponent("other", isDirectory: true)
        try fm.createDirectory(at: other, withIntermediateDirectories: false)
        let foreign = try ReleaseStore(directory: other).create(title: "别的项目版本")
        XCTAssertThrowsError(try requirements.setVersion(id: record.id, versionID: foreign.id))
        XCTAssertEqual(try requirements.list(), [record])
        XCTAssertTrue(try releases.list().isEmpty)
    }

    func testCreateIsIdempotentForPRDAndScopeWithoutOverwritingUserEdits() throws {
        let source = try prd()
        let version = try releases.create(title: "当前版本")
        let first = try requirements.create(title: "第一次生成", sourcePRDID: source.id, sectionID: "section-a")
        _ = try requirements.setStatus(id: first.id, status: .blocked)
        _ = try requirements.setVersion(id: first.id, versionID: version.id)
        let edited = try requirements.update(id: first.id, title: "修改后的名称", detail: "用户说明")
        let duplicate = try requirements.create(title: "再次生成", detail: "不应覆盖", sourcePRDID: source.id, sectionID: "section-a")
        XCTAssertEqual(duplicate, edited)
        XCTAssertEqual(try requirements.list().count, 1)
        let otherScope = try requirements.create(title: "另一个分区", sourcePRDID: source.id, sectionID: "section-b")
        XCTAssertNotEqual(otherScope.id, first.id)
        try requirements.remove(id: first.id)
        let recreated = try requirements.create(title: "移除后重建", sourcePRDID: source.id, sectionID: "section-a")
        XCTAssertNotEqual(recreated.id, first.id)
        XCTAssertEqual(recreated.status, .notStarted)
        XCTAssertEqual(try requirements.list(includeRemoved: true).count, 3)
    }

    func testLegacyArrayWithoutVersionIDMigratesAtomicallyWhenVersionCreated() throws {
        let source = try prd()
        let old = RequirementRecord(title: "旧需求", detail: "保留内容", sourcePRDID: source.id,
                                    status: .done, createdAt: Date(timeIntervalSince1970: 1_000))
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let index = temporary.appendingPathComponent("requirements/tasks.json")
        let original = try encoder.encode([old]); try original.write(to: index)
        XCTAssertFalse(String(data: original, encoding: .utf8)!.contains("versionID"))
        XCTAssertEqual(try requirements.list(), [old])
        XCTAssertEqual(try Data(contentsOf: index), original, "A read must not rewrite legacy data")
        let version = try releases.create(title: "新增版本")
        XCTAssertEqual(try requirements.list(), [old])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: index)) as? [String: Any])
        XCTAssertEqual(object["schemaVersion"] as? Int, 2)
        XCTAssertEqual((object["versions"] as? [[String: Any]])?.first?["id"] as? String, version.id)
        XCTAssertEqual(try requirements.setVersion(id: old.id, versionID: version.id).status, .done)
    }

    func testExportIncludesOnlyReferencedVersionMetadataAndSelectedScopeRecords() throws {
        let shared = try releases.create(title: "共同版本", detail: "版本元数据")
        _ = try releases.create(title: "不相关版本")
        let source = try prd()
        let selected = try requirements.create(title: "所选分区需求", sourcePRDID: source.id, sectionID: "section-a", versionID: shared.id)
        _ = try requirements.create(title: "其他分区私有需求", sourcePRDID: source.id, sectionID: "section-b", versionID: shared.id)
        _ = try releases.archive(id: shared.id)
        let output = temporary.appendingPathComponent("export", isDirectory: true)
        try fm.createDirectory(at: output, withIntermediateDirectories: false)
        let tasks = try requirements.export(to: output, sectionID: "section-a")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: tasks)) as? [String: Any])
        let rows = try XCTUnwrap(object["records"] as? [[String: Any]])
        XCTAssertEqual(rows.compactMap { $0["id"] as? String }, [selected.id])
        let versions = try XCTUnwrap(object["versions"] as? [[String: Any]])
        XCTAssertEqual(versions.compactMap { $0["id"] as? String }, [shared.id])
        XCTAssertNotNil(versions.first?["archivedAt"])
        let json = try String(contentsOf: tasks, encoding: .utf8)
        XCTAssertFalse(json.contains("其他分区私有需求"))
        XCTAssertFalse(json.contains("不相关版本"))
    }

    func testDanglingVersionReferenceIsRejectedWithoutOverwritingIndex() throws {
        _ = try requirements.create(title: "完整需求", sourcePRDID: prd().id)
        let index = temporary.appendingPathComponent("requirements/tasks.json")
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: index)) as? [String: Any])
        var rows = try XCTUnwrap(object["records"] as? [[String: Any]])
        rows[0]["versionID"] = UUID().uuidString
        object["records"] = rows
        let tampered = try JSONSerialization.data(withJSONObject: object); try tampered.write(to: index)
        XCTAssertThrowsError(try requirements.list())
        XCTAssertThrowsError(try releases.create(title: "不能覆盖坏索引"))
        XCTAssertEqual(try Data(contentsOf: index), tampered)
    }
}
