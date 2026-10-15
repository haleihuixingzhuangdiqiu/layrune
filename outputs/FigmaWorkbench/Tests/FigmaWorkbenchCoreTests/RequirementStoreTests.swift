import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class RequirementStoreTests: XCTestCase {
    private var temporary: URL!
    private var project: URL!
    private var store: RequirementStore!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        temporary = fm.temporaryDirectory.appendingPathComponent("figman-requirement-tests-\(UUID().uuidString)", isDirectory: true)
        project = temporary.appendingPathComponent("project", isDirectory: true)
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        store = RequirementStore(directory: project)
    }

    override func tearDownWithError() throws {
        if let temporary { try fm.removeItem(at: temporary) }
    }

    private func prd(sectionID: String? = nil, directory: URL? = nil) throws -> PRDAttachment {
        try PRDStore(directory: directory ?? project).addLink(URL(string: "https://example.com/requirements")!, title: "来源资料", sectionID: sectionID)
    }

    private func output() throws -> URL {
        let url = temporary.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    func testCreationAndStatusRoundTripNeverChangeFigmaWorkspace() throws {
        XCTAssertTrue(try store.list().isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: project.appendingPathComponent("requirements").path))
        let source = try prd(sectionID: "section-a")
        let workspace = project.appendingPathComponent("workspace.json")
        let original = Data("original section progress".utf8)
        try original.write(to: workspace)
        let record = try store.create(title: "  明确的需求  ", detail: "描述\n第二行", sourcePRDID: source.id)
        XCTAssertEqual(record.title, "明确的需求")
        XCTAssertEqual(record.sectionID, "section-a")
        XCTAssertEqual(record.status, .notStarted)
        let updated = try store.setStatus(id: record.id, status: .done)
        XCTAssertEqual(updated.status, .done)
        XCTAssertEqual(updated.createdAt, record.createdAt)
        XCTAssertGreaterThanOrEqual(updated.updatedAt, updated.createdAt)
        XCTAssertEqual(try RequirementStore(directory: project).list(), [updated])
        XCTAssertEqual(try Data(contentsOf: workspace), original)
    }

    func testCreationRejectsUnknownOrOtherProjectSourcesAndWrongSection() throws {
        let other = try output()
        let externalSource = try prd(directory: other)
        XCTAssertThrowsError(try store.create(title: "不能跨项目", sourcePRDID: externalSource.id))
        let source = try prd(sectionID: "section-a")
        XCTAssertThrowsError(try store.create(title: "不能跨分区", sourcePRDID: source.id, sectionID: "section-b"))
        let global = try prd()
        let scoped = try store.create(title: "通用资料用于当前分区", sourcePRDID: global.id, sectionID: "section-b")
        XCTAssertEqual(scoped.sectionID, "section-b")
        try PRDStore(directory: project).remove(id: source.id)
        XCTAssertThrowsError(try store.create(title: "已移除来源", sourcePRDID: source.id))
        XCTAssertTrue(try RequirementStore(directory: other).list().isEmpty)
    }

    func testSoftRemovalRetainsRecoverableRecordAndCannotMutateIt() throws {
        let source = try prd()
        let record = try store.create(title: "保留原记录", detail: "需求说明", sourcePRDID: source.id)
        _ = try store.setStatus(id: record.id, status: .inProgress)
        try store.remove(id: record.id)
        XCTAssertTrue(try store.list().isEmpty)
        let retained = try XCTUnwrap(store.list(includeRemoved: true).first)
        XCTAssertEqual(retained.detail, "需求说明")
        XCTAssertEqual(retained.status, .inProgress)
        XCTAssertNotNil(retained.removedAt)
        XCTAssertThrowsError(try store.setStatus(id: record.id, status: .done))
        XCTAssertEqual(try PRDStore(directory: project).list().count, 1)
    }

    func testExportSelectsProjectAndSectionAndPreservesLinkManifest() throws {
        let source = try prd()
        let global = try store.create(title: "项目需求", sourcePRDID: source.id)
        let selected = try store.create(title: "当前分区", sourcePRDID: source.id, sectionID: "section-a")
        _ = try store.create(title: "其他分区", sourcePRDID: source.id, sectionID: "section-b")
        let removed = try store.create(title: "移除需求", sourcePRDID: prd().id)
        try store.remove(id: removed.id)
        let prdOutput = try PRDStore(directory: project).export(to: output(), sectionID: "section-a")
        let manifest = prdOutput.appendingPathComponent("requirements.json")
        let original = try Data(contentsOf: manifest)
        let tasks = try store.export(to: prdOutput, sectionID: "section-a")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: tasks)) as? [String: Any])
        let rows = try XCTUnwrap(json["records"] as? [[String: Any]])
        XCTAssertEqual(Set(rows.compactMap { $0["id"] as? String }), Set([global.id, selected.id]))
        XCTAssertEqual(try Data(contentsOf: manifest), original)
        let readme = try String(contentsOf: prdOutput.appendingPathComponent("TASKS.md"), encoding: .utf8)
        XCTAssertTrue(readme.contains("需求状态独立"))
        XCTAssertFalse(readme.contains("其他分区"))
        XCTAssertThrowsError(try store.export(to: prdOutput, sectionID: "section-a"))
    }

    func testRemovingSourceDoesNotDeleteRequirementAndExportMarksUnavailableSource() throws {
        let source = try prd()
        let record = try store.create(title: "独立记录", sourcePRDID: source.id)
        try PRDStore(directory: project).remove(id: source.id)
        XCTAssertEqual(try store.list(), [record])
        let directory = try output()
        let tasks = try store.export(to: directory)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: tasks)) as? [String: Any])
        XCTAssertEqual(json["unavailableSourcePRDIDs"] as? [String], [source.id])
        XCTAssertTrue(try String(contentsOf: directory.appendingPathComponent("TASKS.md"), encoding: .utf8).contains("来源已移除或暂不可用"))
    }

    func testDamagedIndexIsNotReplacedAndInvalidFieldsAreRejected() throws {
        let source = try prd()
        for title in ["", "名称\n下一行", String(repeating: "字", count: 201)] {
            XCTAssertThrowsError(try store.create(title: title, sourcePRDID: source.id))
        }
        XCTAssertThrowsError(try store.create(title: "标题", detail: "包含\u{0000}空值", sourcePRDID: source.id))
        let index = project.appendingPathComponent("requirements/tasks.json")
        let damaged = Data("damaged requirements".utf8)
        try damaged.write(to: index)
        XCTAssertThrowsError(try store.list())
        XCTAssertThrowsError(try store.create(title: "新记录", sourcePRDID: source.id))
        XCTAssertEqual(try Data(contentsOf: index), damaged)
    }

    func testSymlinkIndexDirectoryAndExportAreRejected() throws {
        let source = try prd()
        let outside = try output()
        let outsideIndex = outside.appendingPathComponent("tasks.json")
        try Data("[]".utf8).write(to: outsideIndex)
        let index = project.appendingPathComponent("requirements/tasks.json")
        try fm.createSymbolicLink(at: index, withDestinationURL: outsideIndex)
        XCTAssertThrowsError(try store.list())
        XCTAssertThrowsError(try store.create(title: "不能写到外部", sourcePRDID: source.id))
        XCTAssertEqual(try String(contentsOf: outsideIndex, encoding: .utf8), "[]")
        try fm.removeItem(at: index)
        _ = try store.create(title: "正常记录", sourcePRDID: source.id)
        let outputAlias = temporary.appendingPathComponent("output-alias")
        try fm.createSymbolicLink(at: outputAlias, withDestinationURL: outside)
        XCTAssertThrowsError(try store.export(to: outputAlias))
        let projectAlias = temporary.appendingPathComponent("project-alias")
        try fm.createSymbolicLink(at: projectAlias, withDestinationURL: project)
        XCTAssertThrowsError(try RequirementStore(directory: projectAlias).list())
    }
}
