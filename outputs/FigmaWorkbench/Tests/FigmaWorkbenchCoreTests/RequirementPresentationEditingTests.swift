import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class RequirementPresentationEditingTests: XCTestCase {
    func testCustomRequirementAndVersionTextPreserveAllAssociationsAndProgress() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let documents = PRDStore(directory: root)
        let first = try documents.addLink(URL(string: "https://example.invalid/first")!, title: "Original PRD title", sectionID: "section-a")
        let second = try documents.addLink(URL(string: "https://example.invalid/second")!, title: "Supplement")
        let requirements = RequirementStore(directory: root), versions = ReleaseStore(directory: root)
        let version = try versions.create(title: "Initial version", detail: "Original goal")
        let record = try requirements.create(title: first.title, sourcePRDIDs: [first.id, second.id], sectionID: "section-a", versionID: version.id)
        _ = try requirements.setStatus(id: record.id, status: .inProgress)
        let workspaceURL = root.appendingPathComponent("workspace.json")
        let originalWorkspace = Data("unchanged design progress".utf8)
        try originalWorkspace.write(to: workspaceURL)

        _ = try requirements.update(id: record.id, title: "自定义需求 · Account recovery", detail: "验收条件\nKeep original design references")
        _ = try versions.rename(id: version.id, title: "自定义版本 · October", detail: "目标与范围\nDelivery scope")
        let saved = try XCTUnwrap(RequirementStore(directory: root).list().first)
        let savedVersion = try XCTUnwrap(ReleaseStore(directory: root).list().first)
        XCTAssertEqual(saved.title, "自定义需求 · Account recovery")
        XCTAssertEqual(saved.detail, "验收条件\nKeep original design references")
        XCTAssertEqual(saved.id, record.id)
        XCTAssertEqual(saved.sourcePRDIDs, [first.id, second.id])
        XCTAssertEqual(saved.sectionID, "section-a")
        XCTAssertEqual(saved.versionID, version.id)
        XCTAssertEqual(saved.status, .inProgress)
        XCTAssertEqual(savedVersion.id, version.id)
        XCTAssertEqual(savedVersion.title, "自定义版本 · October")
        XCTAssertEqual(savedVersion.detail, "目标与范围\nDelivery scope")
        XCTAssertEqual(try documents.list().first(where: { $0.id == first.id })?.title, first.title)
        XCTAssertEqual(try Data(contentsOf: workspaceURL), originalWorkspace)

        let extra = try documents.addLink(URL(string: "https://example.invalid/extra")!, title: "Extra PRD")
        let appended = try requirements.appendPRDs(id: record.id, sourcePRDIDs: [extra.id, second.id])
        XCTAssertEqual(appended.title, saved.title)
        XCTAssertEqual(appended.detail, saved.detail)
        XCTAssertEqual(appended.sourcePRDIDs, [first.id, second.id, extra.id])
        XCTAssertEqual(appended.status, .inProgress)
        XCTAssertEqual(appended.versionID, version.id)
    }

    func testEditingArchivedVersionAndRejectedNamesNeverChangeMembership() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = try PRDStore(directory: root).addLink(URL(string: "https://example.invalid/doc")!, title: "Reference")
        let requirements = RequirementStore(directory: root), versions = ReleaseStore(directory: root)
        let version = try versions.create(title: "Version A")
        _ = try versions.create(title: "Version B")
        let record = try requirements.create(title: "Keep requirement", sourcePRDID: source.id, versionID: version.id)
        _ = try requirements.setStatus(id: record.id, status: .done)
        let archived = try versions.archive(id: version.id)
        let edited = try versions.rename(id: version.id, title: "Archive with custom name", detail: "Retained delivery notes")
        XCTAssertEqual(edited.archivedAt, archived.archivedAt)
        XCTAssertThrowsError(try versions.rename(id: version.id, title: "Version B", detail: "Rejected change"))
        XCTAssertThrowsError(try requirements.update(id: record.id, title: " ", detail: "Rejected change"))
        XCTAssertEqual(try versions.list(includeArchived: true).first(where: { $0.id == version.id }), edited)
        let preserved = try XCTUnwrap(requirements.list().first)
        XCTAssertEqual(preserved.title, record.title)
        XCTAssertEqual(preserved.versionID, version.id)
        XCTAssertEqual(preserved.status, .done)
        _ = try versions.restore(id: version.id)
        XCTAssertEqual(try requirements.list().first?.versionID, version.id)
    }
}
