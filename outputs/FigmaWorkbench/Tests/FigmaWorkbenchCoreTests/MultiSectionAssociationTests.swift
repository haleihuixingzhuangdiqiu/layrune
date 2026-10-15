import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class MultiSectionAssociationTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private var prds: PRDStore { PRDStore(directory: root) }
    private var requirements: RequirementStore { RequirementStore(directory: root) }

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("layrune-multisection-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try fm.removeItem(at: root) }

    func testLegacySingleSectionIndexesDecodeWithoutAdditionalFields() throws {
        let doc = try addPRD("Legacy", sectionID: "a")
        let task = try requirements.create(title: "Legacy", sourcePRDID: doc.id)
        let itemPath = root.appendingPathComponent("requirements/items.json")
        var items = try rows(at: itemPath)
        items[0].removeValue(forKey: "additionalSectionIDs")
        try writeJSON(items, to: itemPath)
        let taskPath = root.appendingPathComponent("requirements/tasks.json")
        var old = try taskRows(); old[0].removeValue(forKey: "additionalSectionIDs")
        old[0].removeValue(forKey: "additionalPRDIDs")
        // Legacy format was a bare record array, before versions shared the same database.
        try writeJSON(old, to: taskPath)
        XCTAssertEqual(try prds.list().first?.sectionIDs, ["a"])
        let decoded = try XCTUnwrap(requirements.list().first)
        XCTAssertEqual(decoded.id, task.id); XCTAssertEqual(decoded.sectionIDs, ["a"])
        XCTAssertNil(decoded.additionalSectionIDs); XCTAssertFalse(decoded.isProjectWide)
        _ = try requirements.setSectionLinks(id: task.id, sectionIDs: ["a", "unloaded-b"])
        XCTAssertEqual(try requirements.list().first?.sectionIDs, ["a", "unloaded-b"])
    }

    func testProjectWideAndMultiSectionApplySemantics() throws {
        let global = try addPRD("Global")
        let scoped = try addPRD("Multi", sectionID: "a")
        let multi = try prds.setSectionLinks(id: scoped.id, sectionIDs: ["a", "b", "a"])
        XCTAssertEqual(multi.sectionID, "a"); XCTAssertEqual(multi.additionalSectionIDs, ["b"])
        XCTAssertTrue(global.isProjectWide); XCTAssertTrue(global.applies(to: nil)); XCTAssertTrue(global.applies(to: "other"))
        XCTAssertFalse(multi.isProjectWide); XCTAssertFalse(multi.applies(to: nil))
        XCTAssertTrue(multi.applies(to: "b")); XCTAssertFalse(multi.applies(to: "other"))
        let task = try requirements.create(title: "Multi", sourcePRDIDs: [multi.id], sectionIDs: ["b", "a", "b"])
        XCTAssertEqual(task.sectionIDs, ["b", "a"]); XCTAssertFalse(task.applies(to: nil))
        XCTAssertTrue(task.applies(to: "a")); XCTAssertFalse(task.applies(to: "other"))
        let common = try requirements.setSectionLinks(id: task.id, sectionIDs: [])
        XCTAssertNil(common.sectionID); XCTAssertNil(common.additionalSectionIDs)
        XCTAssertTrue(common.isProjectWide); XCTAssertTrue(common.applies(to: nil)); XCTAssertTrue(common.applies(to: "other"))
    }

    func testPRDRelinkingReusesFilesAndRetainsPDFStateAndUnloadedIDs() throws {
        let file = root.appendingPathComponent("source.pdf")
        try Data("%PDF-1.7\nfixture".utf8).write(to: file)
        let original = try prds.importFile(file, title: "Reference", sectionID: "a")
        _ = try prds.setPDFState(id: original.id, state: .failed, message: "Retry later")
        let before = try XCTUnwrap(prds.list().first)
        let fileDirectory = root.appendingPathComponent("requirements/files")
        let files = try fm.contentsOfDirectory(atPath: fileDirectory.path)
        let linked = try prds.setSectionLinks(id: original.id, sectionIDs: ["b", "unloaded-c", "a", "b"])
        XCTAssertEqual(linked.sectionIDs, ["b", "unloaded-c", "a"])
        XCTAssertEqual(linked.localFilename, before.localFilename); XCTAssertEqual(linked.pdfFilename, before.pdfFilename)
        XCTAssertEqual(linked.pdfState, before.pdfState); XCTAssertEqual(linked.pdfStatusMessage, before.pdfStatusMessage)
        XCTAssertEqual(linked.pdfUpdatedAt, before.pdfUpdatedAt); XCTAssertEqual(linked.createdAt, before.createdAt)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: fileDirectory.path), files)
        XCTAssertEqual(try prds.list().first?.sectionIDs, ["b", "unloaded-c", "a"])
        let shared = try prds.setSectionLinks(id: original.id, sectionIDs: [])
        XCTAssertTrue(shared.isProjectWide); XCTAssertEqual(shared.pdfFilename, original.pdfFilename)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(prds.localFileURL(for: shared))), Data("%PDF-1.7\nfixture".utf8))
    }

    func testAtomicPRDBatchAppendPreservesGlobalScopeOrderAndState() throws {
        let first = try addPRD("First", sectionID: "a"), shared = try addPRD("Shared"), second = try addPRD("Second", sectionID: "b")
        _ = try prds.setSectionLinks(id: first.id, sectionIDs: ["a", "unloaded"])
        _ = try prds.setPDFState(id: second.id, state: .failed, message: "Keep status")
        let original = try prds.list()
        let result = try prds.appendSectionLinks(ids: [second.id, first.id, shared.id, second.id], sectionIDs: ["b", "new", "a", "new"])
        XCTAssertEqual(result.map(\.id), [second.id, first.id, shared.id])
        XCTAssertEqual(result[0].sectionIDs, ["b", "new", "a"])
        XCTAssertEqual(result[1].sectionIDs, ["a", "unloaded", "b", "new"])
        XCTAssertTrue(result[2].isProjectWide)
        for item in result {
            let before = try XCTUnwrap(original.first(where: { $0.id == item.id }))
            XCTAssertEqual(item.title, before.title); XCTAssertEqual(item.sourceURL, before.sourceURL)
            XCTAssertEqual(item.createdAt, before.createdAt); XCTAssertEqual(item.pdfState, before.pdfState)
            XCTAssertEqual(item.pdfUpdatedAt, before.pdfUpdatedAt); XCTAssertEqual(item.pdfStatusMessage, before.pdfStatusMessage)
        }
        let index = root.appendingPathComponent("requirements/items.json")
        let bytes = try Data(contentsOf: index)
        _ = try prds.appendSectionLinks(ids: result.map(\.id), sectionIDs: ["new"])
        XCTAssertEqual(try Data(contentsOf: index), bytes, "An already-linked batch must not rewrite metadata")
        XCTAssertEqual(try prds.appendSectionLinks(ids: [], sectionIDs: ["new"]), [])
    }

    func testPRDBatchAppendRejectsEntireBatchWhenAnyDocumentIsUnavailable() throws {
        let active = try addPRD("Active", sectionID: "a"), removed = try addPRD("Removed", sectionID: "b")
        try prds.remove(id: removed.id)
        let other = try makeDirectory("foreign-project")
        let foreign = try PRDStore(directory: other).addLink(URL(string: "https://example.test/foreign")!, title: "Foreign")
        let index = root.appendingPathComponent("requirements/items.json")
        let bytes = try Data(contentsOf: index)
        for unavailable in [removed.id, foreign.id, UUID().uuidString] {
            XCTAssertThrowsError(try prds.appendSectionLinks(ids: [active.id, unavailable], sectionIDs: ["new"])) {
                XCTAssertEqual($0 as? PRDStoreError, .missingItem)
            }
            XCTAssertEqual(try Data(contentsOf: index), bytes, "Validation failure must precede every write")
        }
        XCTAssertThrowsError(try prds.appendSectionLinks(ids: [active.id], sectionIDs: ["new", "bad\nvalue"]))
        XCTAssertEqual(try Data(contentsOf: index), bytes)
        XCTAssertEqual(try prds.list().first?.sectionIDs, ["a"])
    }

    func testRequirementCrossScopeCreationPreservesSourceScopeAndStatusVersionOnRelink() throws {
        let a = try addPRD("A", sectionID: "a"), b = try addPRD("B", sectionID: "b")
        let sourceBytes = try Data(contentsOf: root.appendingPathComponent("requirements/items.json"))
        let version = try ReleaseStore(directory: root).create(title: "1.0")
        let task = try requirements.create(title: "One feature", detail: "Acceptance", sourcePRDIDs: [a.id, b.id], sectionIDs: ["a", "b"], versionID: version.id)
        _ = try requirements.setStatus(id: task.id, status: .done)
        let changed = try requirements.setSectionLinks(id: task.id, sectionIDs: ["unloaded-c", "b"])
        XCTAssertEqual(changed.status, .done); XCTAssertEqual(changed.versionID, version.id)
        XCTAssertEqual(changed.sourcePRDIDs, [a.id, b.id]); XCTAssertEqual(changed.title, "One feature")
        XCTAssertEqual(changed.detail, "Acceptance"); XCTAssertEqual(changed.createdAt, task.createdAt)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("requirements/items.json")), sourceBytes)
        XCTAssertEqual(try requirements.list().first?.sectionIDs, ["unloaded-c", "b"])
    }

    func testExplicitProjectWideRequirementCanReferenceScopedDocumentsWithoutInference() throws {
        let a = try addPRD("A", sectionID: "a"), b = try addPRD("B", sectionID: "b")
        let common = try requirements.create(title: "Common", sourcePRDIDs: [a.id, b.id], sectionIDs: [])
        XCTAssertTrue(common.isProjectWide)
        XCTAssertEqual(try prds.list().map(\.sectionIDs), [["a"], ["b"]])
        let again = try requirements.create(title: "Repeated", sourcePRDIDs: [b.id, a.id, b.id], sectionIDs: [])
        XCTAssertEqual(again.id, common.id)
        XCTAssertThrowsError(try requirements.create(title: "Old incompatible", sourcePRDIDs: [a.id, b.id], sectionID: "a"))
    }

    func testOldSingleSectionAPIStillInfersAndValidatesButAcceptsSecondaryDocumentBinding() throws {
        let doc = try addPRD("A", sectionID: "a")
        _ = try prds.setSectionLinks(id: doc.id, sectionIDs: ["a", "b"])
        let inferred = try requirements.create(title: "Inferred", sourcePRDID: doc.id)
        XCTAssertEqual(inferred.sectionIDs, ["a"])
        let secondary = try requirements.create(title: "Secondary", sourcePRDID: doc.id, sectionID: "b")
        XCTAssertEqual(secondary.sectionIDs, ["b"])
        XCTAssertThrowsError(try requirements.create(title: "Wrong", sourcePRDID: doc.id, sectionID: "c"))
    }

    func testExplicitAppendAllowsCrossSectionButNotOtherProjectOrRemovedPRD() throws {
        let a = try addPRD("A", sectionID: "a"), b = try addPRD("B", sectionID: "b")
        let task = try requirements.create(title: "Feature", sourcePRDID: a.id)
        XCTAssertThrowsError(try requirements.appendPRDs(id: task.id, sourcePRDIDs: [b.id]))
        let appended = try requirements.appendPRDs(id: task.id, sourcePRDIDs: [b.id], allowCrossSectionReferences: true)
        XCTAssertEqual(appended.sourcePRDIDs, [a.id, b.id]); XCTAssertEqual(appended.sectionIDs, ["a"])
        let other = try makeDirectory("other")
        let foreign = try PRDStore(directory: other).addLink(URL(string: "https://example.test/foreign")!, title: "Foreign")
        let taskPath = root.appendingPathComponent("requirements/tasks.json")
        let before = try Data(contentsOf: taskPath)
        XCTAssertThrowsError(try requirements.create(title: "Foreign", sourcePRDIDs: [foreign.id], sectionIDs: ["a", "b"]))
        XCTAssertThrowsError(try requirements.appendPRDs(id: task.id, sourcePRDIDs: [foreign.id], allowCrossSectionReferences: true))
        try prds.remove(id: b.id)
        XCTAssertThrowsError(try requirements.create(title: "Removed", sourcePRDIDs: [b.id], sectionIDs: []))
        XCTAssertThrowsError(try requirements.appendPRDs(id: task.id, sourcePRDIDs: [b.id], allowCrossSectionReferences: true))
        XCTAssertEqual(try Data(contentsOf: taskPath), before)
    }

    func testLinkedRequirementAndAllExplicitPRDsExportFromAnyAssociatedSection() throws {
        let global = try addPRD("Shared"), a = try addPRD("A", sectionID: "a"), b = try addPRD("B", sectionID: "b")
        let unrelated = try addPRD("Unrelated", sectionID: "unrelated")
        let task = try requirements.create(title: "Combined", sourcePRDIDs: [a.id, b.id], sectionIDs: ["a", "b"])
        for section in ["a", "b"] {
            let active = try requirements.list().filter { $0.applies(to: section) }
            XCTAssertEqual(active.map(\.id), [task.id])
            let ids = active.flatMap(\.sourcePRDIDs)
            XCTAssertEqual(Set(try prds.relevantAttachments(sectionID: section, additionalPRDIDs: ids).map(\.id)), Set([global.id, a.id, b.id]))
            let output = try prds.export(to: makeDirectory("export-" + section), sectionID: section, additionalPRDIDs: ids)
            try requirements.export(to: output, sectionID: section)
            let documents = try manifestRows(output.appendingPathComponent("requirements.json"), key: "items")
            XCTAssertEqual(Set(documents.compactMap { $0["id"] as? String }), Set([global.id, a.id, b.id]))
            XCTAssertFalse(documents.contains(where: { $0["id"] as? String == unrelated.id }))
            let tasks = try manifestRows(output.appendingPathComponent("tasks.json"), key: "records")
            XCTAssertEqual(tasks.count, 1); XCTAssertEqual(tasks.first?["additionalSectionIDs"] as? [String], ["b"])
        }
        let own = try prds.export(to: makeDirectory("direct-only"), sectionID: "a")
        XCTAssertEqual(Set(try manifestRows(own.appendingPathComponent("requirements.json"), key: "items").compactMap { $0["id"] as? String }), Set([global.id, a.id]))
    }

    func testMultiSectionPRDManifestRetainsAllBindingsAndGlobalExportExcludesScoped() throws {
        let global = try addPRD("Global"), scoped = try addPRD("Scoped", sectionID: "a")
        _ = try prds.setSectionLinks(id: scoped.id, sectionIDs: ["a", "b"])
        let output = try prds.export(to: makeDirectory("secondary"), sectionID: "b")
        let exported = try manifestRows(output.appendingPathComponent("requirements.json"), key: "items")
        let row = try XCTUnwrap(exported.first(where: { $0["id"] as? String == scoped.id }))
        XCTAssertEqual(row["sectionID"] as? String, "a"); XCTAssertEqual(row["additionalSectionIDs"] as? [String], ["b"])
        let common = try prds.export(to: makeDirectory("global"))
        XCTAssertEqual(try manifestRows(common.appendingPathComponent("requirements.json"), key: "items").compactMap { $0["id"] as? String }, [global.id])
    }

    func testProjectWideRequirementExportIncludesExplicitScopedReferenceAndExplainsOriginalScope() throws {
        let doc = try addPRD("Scoped source", sectionID: "source-a")
        _ = try prds.setSectionLinks(id: doc.id, sectionIDs: ["source-a", "source-b"])
        let global = try requirements.create(title: "Cross-cutting feature", sourcePRDIDs: [doc.id], sectionIDs: [])
        _ = try requirements.create(title: "Scoped feature", sourcePRDIDs: [doc.id], sectionIDs: ["source-b"])
        let selected = try requirements.list().filter { $0.applies(to: nil) }
        XCTAssertEqual(selected.map(\.id), [global.id])
        let output = try prds.export(to: makeDirectory("common-reference"), additionalPRDIDs: selected.flatMap(\.sourcePRDIDs))
        try requirements.export(to: output)
        XCTAssertEqual(try manifestRows(output.appendingPathComponent("tasks.json"), key: "records").compactMap { $0["id"] as? String }, [global.id])
        let documents = try manifestRows(output.appendingPathComponent("requirements.json"), key: "items")
        XCTAssertEqual(documents.first?["sectionID"] as? String, "source-a")
        XCTAssertEqual(documents.first?["additionalSectionIDs"] as? [String], ["source-b"])
        let text = try String(contentsOf: output.appendingPathComponent("README.md"), encoding: .utf8)
        XCTAssertTrue(text.contains(L10n.tr("显式关联的需求引用", "explicitly linked requirement references")))
        XCTAssertTrue(text.contains("source-a, source-b"))
    }

    func testRemovedRequirementDoesNotPullUnrelatedPRDIntoAnExport() throws {
        let doc = try addPRD("Scoped source", sectionID: "other")
        let removed = try requirements.create(title: "Removed requirement", sourcePRDIDs: [doc.id], sectionIDs: ["a", "b"])
        try requirements.remove(id: removed.id)
        let references = try requirements.list().filter { $0.applies(to: "b") }.flatMap(\.sourcePRDIDs)
        XCTAssertTrue(references.isEmpty)
        let output = try prds.export(to: makeDirectory("removed-requirement"), sectionID: "b", additionalPRDIDs: references)
        try requirements.export(to: output, sectionID: "b")
        XCTAssertTrue(try manifestRows(output.appendingPathComponent("requirements.json"), key: "items").isEmpty)
        XCTAssertTrue(try manifestRows(output.appendingPathComponent("tasks.json"), key: "records").isEmpty)
        XCTAssertEqual(try prds.list().map(\.id), [doc.id], "Removal only excludes the reference; it cannot delete the PRD")
    }

    func testExportAdditionalIDsNeverCrossProjectOrRestoreRemovedSources() throws {
        let own = try addPRD("Own", sectionID: "a"), removed = try addPRD("Removed", sectionID: "b")
        let task = try requirements.create(title: "Feature", sourcePRDIDs: [own.id, removed.id], sectionIDs: ["a", "b"])
        try prds.remove(id: removed.id)
        let other = try makeDirectory("other")
        let foreign = try PRDStore(directory: other).addLink(URL(string: "https://example.test/foreign")!, title: "Foreign")
        let output = try prds.export(to: makeDirectory("filtered"), sectionID: "b", additionalPRDIDs: task.sourcePRDIDs + [foreign.id, "missing"])
        try requirements.export(to: output, sectionID: "b")
        XCTAssertEqual(try manifestRows(output.appendingPathComponent("requirements.json"), key: "items").compactMap { $0["id"] as? String }, [own.id])
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: output.appendingPathComponent("tasks.json"))) as? [String: Any])
        XCTAssertEqual(manifest["unavailableSourcePRDIDs"] as? [String], [removed.id])
        XCTAssertEqual(try requirements.list().first?.sourcePRDIDs, task.sourcePRDIDs)
    }

    func testPRDBrowserFiltersSecondaryBindingAndKeepsProjectWideFilterDistinct() throws {
        let global = try addPRD("Global"), doc = try addPRD("Multi", sectionID: "a")
        let multi = try prds.setSectionLinks(id: doc.id, sectionIDs: ["a", "b"])
        let task = try requirements.create(title: "Feature", sourcePRDIDs: [multi.id], sectionIDs: ["a", "b"])
        let items = try prds.list()
        XCTAssertEqual(PRDBrowser.filter(items, requirements: [task], sectionID: "b").map(\.id), [multi.id])
        XCTAssertEqual(PRDBrowser.filter(items, requirements: [task], binding: .project).map(\.id), [global.id])
        XCTAssertEqual(PRDBrowser.filter(items, requirements: [task], binding: .section, requirement: .created).map(\.id), [multi.id])
    }

    func testInvalidAssociationsAndRemovedRecordsCannotMutateFiles() throws {
        let doc = try addPRD("Doc", sectionID: "a")
        let task = try requirements.create(title: "Task", sourcePRDIDs: [doc.id], sectionIDs: ["a", "b"])
        for invalid in [[""], ["a", "bad\nvalue"], [String(repeating: "x", count: 501)]] {
            XCTAssertThrowsError(try prds.setSectionLinks(id: doc.id, sectionIDs: invalid))
            XCTAssertThrowsError(try requirements.setSectionLinks(id: task.id, sectionIDs: invalid))
        }
        try prds.remove(id: doc.id); try requirements.remove(id: task.id)
        let itemPath = root.appendingPathComponent("requirements/items.json"), taskPath = root.appendingPathComponent("requirements/tasks.json")
        let before = try [itemPath, taskPath].map { try Data(contentsOf: $0) }
        XCTAssertThrowsError(try prds.setSectionLinks(id: doc.id, sectionIDs: []))
        XCTAssertThrowsError(try requirements.setSectionLinks(id: task.id, sectionIDs: []))
        XCTAssertEqual(try [itemPath, taskPath].map { try Data(contentsOf: $0) }, before)
    }

    func testDamagedAdditionalAssociationsArePreservedOnReadAndMutation() throws {
        let doc = try addPRD("Doc", sectionID: "a")
        let task = try requirements.create(title: "Task", sourcePRDID: doc.id)
        let itemPath = root.appendingPathComponent("requirements/items.json"), taskPath = root.appendingPathComponent("requirements/tasks.json")
        let cleanItems = try rows(at: itemPath), cleanTasks = try taskRows()
        for additional in [["a"], ["b", "b"], ["bad\nvalue"]] {
            var items = cleanItems; items[0]["additionalSectionIDs"] = additional
            try writeJSON(items, to: itemPath)
            let before = try Data(contentsOf: itemPath)
            XCTAssertThrowsError(try prds.list())
            XCTAssertThrowsError(try prds.setSectionLinks(id: doc.id, sectionIDs: []))
            XCTAssertEqual(try Data(contentsOf: itemPath), before)
            try writeJSON(cleanItems, to: itemPath)
            var tasks = cleanTasks; tasks[0]["additionalSectionIDs"] = additional
            try writeJSON(tasks, to: taskPath)
            let taskBefore = try Data(contentsOf: taskPath)
            XCTAssertThrowsError(try requirements.list())
            XCTAssertThrowsError(try requirements.setSectionLinks(id: task.id, sectionIDs: []))
            XCTAssertEqual(try Data(contentsOf: taskPath), taskBefore)
        }
        var orphan = cleanItems; orphan[0].removeValue(forKey: "sectionID"); orphan[0]["additionalSectionIDs"] = ["b"]
        try writeJSON(orphan, to: itemPath)
        XCTAssertThrowsError(try prds.list())
        var orphanTasks = cleanTasks; orphanTasks[0].removeValue(forKey: "sectionID"); orphanTasks[0]["additionalSectionIDs"] = ["b"]
        try writeJSON(orphanTasks, to: taskPath)
        XCTAssertThrowsError(try requirements.list())
    }

    private func addPRD(_ title: String, sectionID: String? = nil) throws -> PRDAttachment {
        try prds.addLink(URL(string: "https://example.test/" + UUID().uuidString)!, title: title, sectionID: sectionID)
    }
    private func makeDirectory(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }
    private func rows(at url: URL) throws -> [[String: Any]] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
    }
    private func manifestRows(_ url: URL, key: String) throws -> [[String: Any]] {
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        return try XCTUnwrap(json[key] as? [[String: Any]])
    }
    private func taskRows() throws -> [[String: Any]] {
        try manifestRows(root.appendingPathComponent("requirements/tasks.json"), key: "records")
    }
    private func writeJSON(_ object: Any, to url: URL) throws {
        try JSONSerialization.data(withJSONObject: object).write(to: url)
    }
}
