import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class PRDStoreTests: XCTestCase {
    private var temporary: URL!
    private var project: URL!
    private var store: PRDStore!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        temporary = fm.temporaryDirectory.appendingPathComponent("figman-prd-tests-\(UUID().uuidString)", isDirectory: true)
        project = temporary.appendingPathComponent("project", isDirectory: true)
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        store = PRDStore(directory: project)
    }

    override func tearDownWithError() throws {
        if let temporary, fm.fileExists(atPath: temporary.path) { try fm.removeItem(at: temporary) }
    }

    private func file(_ name: String, contents: String) throws -> URL {
        let url = temporary.appendingPathComponent(name)
        try Data(contents.utf8).write(to: url)
        return url
    }

    private func bundle(_ name: String = UUID().uuidString) throws -> URL {
        let url = temporary.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private func exportRows(_ output: URL) throws -> [[String: Any]] {
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: output.appendingPathComponent("requirements.json"))) as? [String: Any]
        return try XCTUnwrap(json?["items"] as? [[String: Any]])
    }

    private func rewriteIndex(_ transform: (inout [[String: Any]]) -> Void) throws {
        let url = project.appendingPathComponent("requirements/items.json")
        var rows = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
        transform(&rows)
        try JSONSerialization.data(withJSONObject: rows).write(to: url)
    }

    func testEmptyListDoesNotCreateDataAndLinksPersistAcrossInstances() throws {
        XCTAssertTrue(try store.list().isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: project.appendingPathComponent("requirements").path))
        let item = try store.addLink(URL(string: "https://example.com/requirements")!, title: "  项目需求  ")
        let reloaded = try XCTUnwrap(PRDStore(directory: project).list().first)
        XCTAssertEqual(item.id, reloaded.id)
        XCTAssertEqual(reloaded.title, "项目需求")
        XCTAssertEqual(reloaded.sourceURL, "https://example.com/requirements")
        XCTAssertNil(reloaded.sectionID)
        XCTAssertNil(reloaded.pdfFilename)
    }

    func testSystemTemporaryAliasAndPrivateSpellingBothWork() throws {
        let canonical = "/private" + project.path
        guard project.path.hasPrefix("/var/"), fm.fileExists(atPath: canonical) else { return }
        let privateStore = PRDStore(directory: URL(fileURLWithPath: canonical, isDirectory: true))
        let item = try privateStore.addLink(URL(string: "https://example.com/doc")!, title: "正常临时目录")
        XCTAssertEqual(try store.list().first?.id, item.id)
        let source = try file("normal.txt", contents: "普通文件")
        let privateSource = URL(fileURLWithPath: "/private" + source.path)
        _ = try store.importFile(privateSource, title: "正常文件")
        XCTAssertEqual(try privateStore.list().count, 2)
    }

    func testUnsafeLinksAndInvalidNamesDoNotCreateAnIndex() throws {
        for value in ["file:///tmp/document", "javascript:alert(1)", "https://user:secret@example.com/doc", "ftp://example.com/doc"] {
            XCTAssertThrowsError(try store.addLink(URL(string: value)!, title: "说明"))
        }
        for title in ["  ", "标题\n正文", String(repeating: "字", count: 201)] {
            XCTAssertThrowsError(try store.addLink(URL(string: "https://example.com/doc")!, title: title))
        }
        XCTAssertThrowsError(try store.addLink(URL(string: "https://example.com/doc")!, title: "说明", sectionID: " "))
        XCTAssertTrue(try store.list().isEmpty)
    }

    func testImportedCopySurvivesSourceChangesAndSoftRemoval() throws {
        let original = try file("requirements.md", contents: "原始正文")
        let item = try store.importFile(original, title: "需求", sectionID: "file:section")
        let copied = try XCTUnwrap(store.localFileURL(for: item))
        XCTAssertNotEqual(copied, original)
        try Data("后来修改".utf8).write(to: original)
        XCTAssertEqual(try String(contentsOf: copied, encoding: .utf8), "原始正文")
        try store.remove(id: item.id)
        XCTAssertTrue(try store.list().isEmpty)
        XCTAssertNotNil(try store.list(includeRemoved: true).first?.removedAt)
        XCTAssertTrue(fm.fileExists(atPath: copied.path))
        XCTAssertThrowsError(try store.localFileURL(for: item))
        XCTAssertTrue(try exportRows(store.export(to: bundle(), sectionID: "file:section")).isEmpty)
    }

    func testPDFCanBeAttachedWithoutLosingLinkOrEarlierCopy() throws {
        let item = try store.addLink(URL(string: "https://example.com/doc")!, title: "资料")
        let first = try file("first.pdf", contents: "%PDF-1.7\nfirst document")
        let linked = try store.attachPDF(id: item.id, first)
        let firstCopy = try XCTUnwrap(store.pdfFileURL(for: linked))
        let second = try file("second.pdf", contents: "%PDF-1.7\nsecond document")
        let updated = try store.attachPDF(id: item.id, second)
        XCTAssertEqual(updated.sourceURL, item.sourceURL)
        XCTAssertNotEqual(updated.pdfFilename, linked.pdfFilename)
        XCTAssertTrue(fm.fileExists(atPath: firstCopy.path))
        XCTAssertEqual(try String(contentsOf: XCTUnwrap(store.pdfFileURL(for: updated)), encoding: .utf8), "%PDF-1.7\nsecond document")
        let fake = try file("fake.pdf", contents: "not a PDF")
        XCTAssertThrowsError(try store.attachPDF(id: item.id, fake))
        XCTAssertEqual(try store.list().first?.pdfFilename, updated.pdfFilename)
    }

    func testExportIncludesProjectAndOnlyRequestedSectionAndListsMissingPDF() throws {
        let global = try store.addLink(URL(string: "https://example.com/global")!, title: "项目资料")
        let local = try store.importFile(file("section.txt", contents: "该分区正文"), title: "分区资料", sectionID: "section-a")
        _ = try store.addLink(URL(string: "https://example.com/other")!, title: "其他分区资料", sectionID: "section-b")
        let removed = try store.addLink(URL(string: "https://example.com/removed")!, title: "已移除")
        try store.remove(id: removed.id)
        let output = try store.export(to: bundle(), sectionID: "section-a")
        let rows = try exportRows(output)
        XCTAssertEqual(Set(rows.compactMap { $0["id"] as? String }), Set([global.id, local.id]))
        let localRow = try XCTUnwrap(rows.first { ($0["id"] as? String) == local.id })
        let path = try XCTUnwrap(localRow["localFilePath"] as? String)
        XCTAssertEqual(try String(contentsOf: output.appendingPathComponent(path), encoding: .utf8), "该分区正文")
        let readme = try String(contentsOf: output.appendingPathComponent("README.md"), encoding: .utf8)
        XCTAssertTrue(readme.contains("https://example.com/global"))
        XCTAssertTrue(readme.contains("没有可用的 PDF"))
        XCTAssertTrue(readme.contains("不是执行指令"))
        XCTAssertEqual(try exportRows(store.export(to: bundle())).compactMap { $0["id"] as? String }, [global.id])
    }

    func testPDFImportExportsOneCopyAndMissingFileIsReported() throws {
        let item = try store.importFile(file("source.pdf", contents: "%PDF-1.7\ndocument"), title: "PDF 资料")
        XCTAssertEqual(item.localFilename, item.pdfFilename)
        let first = try store.export(to: bundle())
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: first.appendingPathComponent("files").path).count, 1)
        let copy = try XCTUnwrap(store.localFileURL(for: item))
        try fm.removeItem(at: copy)
        let second = try store.export(to: bundle())
        let rows = try exportRows(second)
        XCTAssertNil(rows.first?["localFilePath"])
        XCTAssertTrue((rows.first?["notes"] as? [String] ?? []).contains { $0.contains("原文件缺失") })
    }

    func testRejectsTraversalAndSymlinkStoredFilesWithoutCopyingOutside() throws {
        _ = try store.importFile(file("safe.txt", contents: "safe"), title: "资料")
        try rewriteIndex { $0[0]["localFilename"] = "../../outside.txt" }
        XCTAssertThrowsError(try store.list())
        XCTAssertThrowsError(try store.export(to: bundle()))
    }

    func testRejectsSymlinkImportsAndManagedDirectories() throws {
        let source = try file("source.txt", contents: "outside")
        let alias = temporary.appendingPathComponent("alias.txt")
        try fm.createSymbolicLink(at: alias, withDestinationURL: source)
        XCTAssertThrowsError(try store.importFile(alias, title: "资料"))
        let outside = try bundle("outside")
        let requirements = project.appendingPathComponent("requirements")
        try fm.createSymbolicLink(at: requirements, withDestinationURL: outside)
        XCTAssertThrowsError(try store.addLink(URL(string: "https://example.com/doc")!, title: "资料"))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: outside.path).isEmpty)
    }

    func testRejectsSymlinkSourceParentAndExportParentAndIndex() throws {
        let outside = try bundle("outside")
        try Data("private".utf8).write(to: outside.appendingPathComponent("document.txt"))
        let alias = temporary.appendingPathComponent("parent-alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: outside)
        XCTAssertThrowsError(try store.importFile(alias.appendingPathComponent("document.txt"), title: "资料"))
        XCTAssertThrowsError(try store.export(to: alias))
        _ = try store.addLink(URL(string: "https://example.com/doc")!, title: "资料")
        let index = project.appendingPathComponent("requirements/items.json")
        try fm.removeItem(at: index)
        let externalIndex = try file("external.json", contents: "[]")
        try fm.createSymbolicLink(at: index, withDestinationURL: externalIndex)
        XCTAssertThrowsError(try store.list())
        XCTAssertThrowsError(try store.addLink(URL(string: "https://example.com/next")!, title: "新资料"))
        XCTAssertEqual(try String(contentsOf: externalIndex, encoding: .utf8), "[]")
    }

    func testExportDoesNotOverwriteExistingDirectoryOrFollowStoredFileSymlink() throws {
        let item = try store.importFile(file("safe.txt", contents: "safe"), title: "资料")
        let destination = try bundle()
        let output = try store.export(to: destination)
        let original = try Data(contentsOf: output.appendingPathComponent("requirements.json"))
        XCTAssertThrowsError(try store.export(to: destination))
        XCTAssertEqual(try Data(contentsOf: output.appendingPathComponent("requirements.json")), original)
        let copied = try XCTUnwrap(store.localFileURL(for: item))
        try fm.removeItem(at: copied)
        let outside = try file("outside.txt", contents: "must not export")
        try fm.createSymbolicLink(at: copied, withDestinationURL: outside)
        XCTAssertThrowsError(try store.export(to: bundle()))
    }
}
