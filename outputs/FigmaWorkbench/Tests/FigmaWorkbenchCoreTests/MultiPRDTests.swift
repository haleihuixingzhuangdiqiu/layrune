import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class MultiPRDTests: XCTestCase {
    var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("figman-multi-prd-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }
    func testBatchValidationDedupAndReplay() throws {
        let store = PRDStore(directory: root)
        let input = "https://example.com/one, https://EXAMPLE.com/one#heading\nhttps://example.com/two，https://example.com/three"
        XCTAssertEqual(try PRDLinkBatch.parse(input).duplicateCount, 1)
        let first = try store.addLinks(input, title: "Feature", sectionID: "s")
        XCTAssertEqual(first.count, 3)
        XCTAssertEqual(try store.addLinks(input, title: "Ignored", sectionID: "s").map(\.id), first.map(\.id))
        XCTAssertEqual(try store.list().count, 3)
        XCTAssertThrowsError(try store.addLinks("https://example.com/four javascript:evil", title: "Bad"))
        XCTAssertEqual(try store.list().count, 3, "Invalid batches cannot partially write")
    }
    func testOneRequirementAppendPreservesStateAndAllReferencesExport() throws {
        let prds = PRDStore(directory: root), requirements = RequirementStore(directory: root)
        let docs = try prds.addLinks("https://example.com/a https://example.com/b", sectionID: "s")
        let initial = try requirements.create(title: "One feature", sourcePRDIDs: docs.map(\.id), sectionID: "s")
        _ = try requirements.setStatus(id: initial.id, status: .done)
        let additional = try prds.addLinks("https://example.com/c", sectionID: "s")
        let updated = try requirements.appendPRDs(id: initial.id, sourcePRDIDs: docs.map(\.id) + additional.map(\.id))
        XCTAssertEqual(updated.status, .done)
        XCTAssertEqual(updated.sourcePRDIDs.count, 3)
        XCTAssertEqual(try requirements.list().count, 1)
        XCTAssertEqual(try requirements.appendPRDs(id: initial.id, sourcePRDIDs: additional.map(\.id)), updated)
        let bundle = root.appendingPathComponent("export")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let output = try prds.export(to: bundle, sectionID: "s")
        try requirements.export(to: output, sectionID: "s")
        let records = try JSONSerialization.jsonObject(with: Data(contentsOf: output.appendingPathComponent("tasks.json"))) as! [String: Any]
        XCTAssertEqual((records["records"] as? [[String: Any]])?.count, 1)
        let text = try String(contentsOf: output.appendingPathComponent("TASKS.md"), encoding: .utf8)
        for item in updated.sourcePRDIDs { XCTAssertTrue(text.contains(item)) }
    }
    func testLegacyRequirementAndCrossScopeProtection() throws {
        let store = PRDStore(directory: root), requirements = RequirementStore(directory: root)
        let first = try store.addLink(URL(string: "https://example.com/old")!, title: "Old", sectionID: "s")
        let record = try requirements.create(title: "Legacy", sourcePRDID: first.id, sectionID: "s")
        let second = try store.addLink(URL(string: "https://example.com/other")!, title: "Other", sectionID: "different")
        XCTAssertThrowsError(try requirements.appendPRDs(id: record.id, sourcePRDIDs: [second.id]))
        XCTAssertEqual(try requirements.list().first?.sourcePRDIDs, [first.id])
    }
    func testPDFPerDocumentStateAndRetryKeepsOriginalLink() throws {
        let store = PRDStore(directory: root)
        let docs = try store.addLinks("https://example.com/a https://example.com/b")
        try store.setPDFState(id: docs[0].id, state: .awaitingAuthorization)
        try store.setPDFState(id: docs[1].id, state: .failed, message: "Retry later")
        XCTAssertEqual(try store.list().map(\.pdfState), [.awaitingAuthorization, .failed])
        let pdf = root.appendingPathComponent("fixture.pdf"); try Data("%PDF-1.7\nfixture".utf8).write(to: pdf)
        let ready = try store.attachPDF(id: docs[1].id, pdf)
        XCTAssertEqual(ready.pdfState, .ready); XCTAssertEqual(ready.sourceURL, docs[1].sourceURL)
        XCTAssertNil(ready.pdfStatusMessage)
    }
    func testNonPrimaryPRDParticipatesInFilters() throws {
        let docs = try PRDStore(directory: root).addLinks("https://example.com/a https://example.com/b")
        let requirement = try RequirementStore(directory: root).create(title: "Combined", sourcePRDIDs: docs.map(\.id))
        XCTAssertEqual(PRDBrowser.filter(docs, requirements: [requirement], requirement: .created).count, 2)
    }
}
