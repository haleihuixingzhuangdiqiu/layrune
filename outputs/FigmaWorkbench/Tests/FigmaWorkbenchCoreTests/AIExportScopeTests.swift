import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class AIExportScopeTests: XCTestCase {
    private var directory: URL!
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("layrune-scope-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }
    private func snapshot(_ key: String = "A") -> FileSnapshot {
        FileSnapshot(fileKey: key, name: "Synthetic", version: key + "-v1", pages: [.init(id: "p", name: "Page")], nodes: [
            .init(id: "p", name: "Page", type: "CANVAS", pageID: "p", children: ["a", "unrelated", "context"]),
            .init(id: "a", name: "Parent", type: "SECTION", pageID: "p", parentID: "p", children: ["wrap", "note"]),
            .init(id: "wrap", name: "Wrapper", type: "GROUP", pageID: "p", parentID: "a", children: ["b"]),
            .init(id: "b", name: "Child", type: "SECTION", pageID: "p", parentID: "wrap", children: ["c"]),
            .init(id: "c", name: "Grandchild", type: "SECTION", pageID: "p", parentID: "b", children: ["frame"]),
            .init(id: "frame", name: "Screen", type: "FRAME", pageID: "p", parentID: "c"),
            .init(id: "note", name: "Parent note", type: "TEXT", pageID: "p", parentID: "a", properties: ["characters": "Parent context"]),
            .init(id: "context", name: "Page note", type: "TEXT", pageID: "p", parentID: "p"),
            .init(id: "unrelated", name: "Excluded", type: "SECTION", pageID: "p", parentID: "p")
        ], isComplete: true, origin: "synthetic test")
    }
    private func json(_ url: URL) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }
    func testOverlappingMembersAcrossFilesKeepThreeLevelsAndDoNotDuplicateImagesOrNodes() throws {
        let snapshots = ["A": snapshot(), "B": snapshot("B")]
        let ids = ["A:c", "A:a", "A:b", "A:a", "B:a", "A:unloaded"]
        let scope = try AIExportScope(sectionIDs: ids, snapshots: snapshots)
        XCTAssertEqual(scope.roots.map(\.id), ["A:a", "B:a"])
        XCTAssertEqual(scope.missingSectionIDs, ["A:unloaded"])
        XCTAssertEqual(Set(scope.sections.map(\.id)), ["A:a", "A:b", "A:c", "B:a", "B:b", "B:c"])
        let png = directory.appendingPathComponent("preview.png")
        try Data([137, 80, 78, 71, 13, 10, 26, 10]).write(to: png)
        let folder = SectionFolder(title: "Synthetic folder", sectionIDs: ids)
        let output = try AIContextExporter.export(scope: scope, snapshots: snapshots,
            progress: ["A:c": .init(notes: "Grandchild development notes", localTitle: "Local grandchild")],
            changes: [], previewFiles: ["A": ["frame": png]], folder: folder, directory: directory)
        let hierarchy = try json(output.appendingPathComponent("hierarchy.json"))
        let sections = try XCTUnwrap(hierarchy["sections"] as? [[String: Any]])
        let grandchild = try XCTUnwrap(sections.first { $0["id"] as? String == "A:c" })
        XCTAssertEqual(grandchild["parentSectionID"] as? String, "A:b")
        XCTAssertEqual((grandchild["progress"] as? [String: Any])?["notes"] as? String, "Grandchild development notes")
        let rootPaths = Set(sections.compactMap { $0["bundlePath"] as? String })
        XCTAssertEqual(rootPaths.count, 2)
        var exported: [String] = []
        for path in rootPaths {
            let child = output.appendingPathComponent(path)
            let design = try json(child.appendingPathComponent("design.json"))
            let file = try XCTUnwrap((design["source"] as? [String: Any])?["fileKey"] as? String)
            let nodes = try XCTUnwrap(design["nodes"] as? [[String: Any]])
            exported += nodes.compactMap { ($0["id"] as? String).map { file + ":" + $0 } }
            XCTAssertEqual((try json(child.appendingPathComponent("context.json"))["nodes"] as? [[String: Any]])?.count, 1)
        }
        XCTAssertEqual(exported.count, Set(exported).count)
        XCTAssertFalse(exported.contains("A:unrelated")); XCTAssertTrue(exported.contains("A:note"))
        let images = FileManager.default.enumerator(at: output, includingPropertiesForKeys: nil)!.compactMap { $0 as? URL }.filter { $0.pathExtension == "png" }
        XCTAssertEqual(images.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(images.first)), try Data(contentsOf: png))
    }
    func testPRDAndRequirementUnionRetainsDescendantAndCrossSectionRelationshipsOnce() throws {
        let store = PRDStore(directory: directory), tasks = RequirementStore(directory: directory)
        let global = try store.addLink(URL(string: "https://example.com/global")!, title: "Global")
        let nested = try store.addLink(URL(string: "https://example.com/nested")!, title: "Nested", sectionID: "A:c")
        let external = try store.addLink(URL(string: "https://example.com/referenced")!, title: "Referenced", sectionID: "A:external")
        let unrelated = try store.addLink(URL(string: "https://example.com/unrelated")!, title: "Unrelated", sectionID: "A:unrelated")
        let shared = try tasks.create(title: "Shared requirement", sourcePRDIDs: [nested.id, external.id], sectionIDs: ["A:b", "A:c"])
        _ = try tasks.create(title: "Unrelated requirement", sourcePRDID: unrelated.id)
        let scope = try AIExportScope(sectionIDs: ["A:a"], snapshots: ["A": snapshot()])
        let ids = scope.sections.map(\.id)
        let referenced = try tasks.list().filter { record in ids.contains { record.applies(to: $0) } }.flatMap(\.sourcePRDIDs)
        let bundle = directory.appendingPathComponent("bundle")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: false)
        let output = try store.export(to: bundle, sectionIDs: ids, additionalPRDIDs: referenced)
        _ = try tasks.export(to: output, sectionIDs: ids)
        let documents = try XCTUnwrap(json(output.appendingPathComponent("requirements.json"))["items"] as? [[String: Any]])
        XCTAssertEqual(Set(documents.compactMap { $0["id"] as? String }), [global.id, nested.id, external.id])
        XCTAssertEqual(documents.count, 3)
        let records = try XCTUnwrap(json(output.appendingPathComponent("tasks.json"))["records"] as? [[String: Any]])
        XCTAssertEqual(records.count, 1); XCTAssertEqual(records.first?["id"] as? String, shared.id)
        XCTAssertEqual(Set(records.first?["additionalSectionIDs"] as? [String] ?? []), ["A:c"])
        XCTAssertEqual(Set((records.first?["additionalPRDIDs"] as? [String] ?? [])), [external.id])
    }
    func testFailedSecondRootRemovesOnlyNewFolderBundle() throws {
        var bad = snapshot("B")
        bad.nodes[1].children.append("wrap") // Invalid duplicate child edge.
        let snapshots = ["A": snapshot(), "B": bad]
        let scope = try AIExportScope(sectionIDs: ["A:a", "B:a"], snapshots: snapshots)
        let existing = directory.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: existing)
        XCTAssertThrowsError(try AIContextExporter.export(scope: scope, snapshots: snapshots, progress: [:], changes: [], previewFiles: [:], folder: .init(title: "Folder", sectionIDs: ["A:a", "B:a"]), directory: directory))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["keep.txt"])
    }
    func testCancellationBeforeFolderExportLeavesExistingOutputUntouched() async throws {
        let snapshots = ["A": snapshot()]
        let scope = try AIExportScope(sectionIDs: ["A:a"], snapshots: snapshots)
        let output = directory!
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try AIContextExporter.export(scope: scope, snapshots: snapshots, progress: [:], changes: [], previewFiles: [:], folder: .init(title: "Folder", sectionIDs: ["A:a"]), directory: output)
        }
        do { _ = try await task.value; XCTFail("Cancelled export must not publish") }
        catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
    }

    func testMissingMembersNodesAndIncompleteSourcesAreExplicitInScopeAndManifest() throws {
        var partial = snapshot()
        partial.nodes[1].children.append("unloaded-child")
        partial.isCompleteForScope = false
        let snapshots = ["A": partial]
        let scope = try AIExportScope(sectionIDs: ["A:a", "B:unloaded"], snapshots: snapshots)
        XCTAssertEqual(scope.missingSectionIDs, ["B:unloaded"])
        XCTAssertEqual(scope.missingNodeIDsByFile, ["A": ["unloaded-child"]])
        XCTAssertEqual(scope.incompleteFileKeys, ["A"])
        XCTAssertEqual(scope.sections.count, 3); XCTAssertEqual(scope.roots.count, 1)
        let output = try AIContextExporter.export(scope: scope, snapshots: snapshots, progress: [:], changes: [], previewFiles: [:], folder: .init(title: "Partial", sectionIDs: ["A:a", "B:unloaded"]), directory: directory)
        let manifest = try json(output.appendingPathComponent("hierarchy.json"))
        XCTAssertEqual(manifest["missingSectionIDs"] as? [String], ["B:unloaded"])
        XCTAssertEqual(manifest["missingNodeIDsByFile"] as? [String: [String]], ["A": ["unloaded-child"]])
    }

    func testRootScreenshotsReportPathsAndMultipleFileVersionsMatchActualBundles() throws {
        let snapshots = ["A": snapshot(), "B": snapshot("B")]
        let scope = try AIExportScope(sectionIDs: ["A:a", "B:a"], snapshots: snapshots)
        let png = directory.appendingPathComponent("preview.png")
        try Data([137, 80, 78, 71, 13, 10, 26, 10]).write(to: png)
        let output = try AIContextExporter.export(scope: scope, snapshots: snapshots, progress: ["A:a": .init(notes: "Literal capture-report.json reference")], changes: [], previewFiles: ["A": ["a": png]], folder: .init(title: "Multi", sectionIDs: ["A:a", "B:a"]), directory: directory)
        let hierarchy = try json(output.appendingPathComponent("hierarchy.json"))
        let files = try XCTUnwrap(hierarchy["files"] as? [[String: Any]])
        XCTAssertEqual(files.compactMap { $0["currentVersion"] as? String }, ["A-v1", "B-v1"])
        let sections = try XCTUnwrap(hierarchy["sections"] as? [[String: Any]])
        for key in ["A", "B"] {
            let record = try XCTUnwrap(sections.first { $0["id"] as? String == key + ":a" })
            XCTAssertEqual(record["currentVersion"] as? String, key + "-v1")
            let child = output.appendingPathComponent(try XCTUnwrap(record["bundlePath"] as? String))
            let full = child.appendingPathComponent("section-full.png")
            XCTAssertEqual(FileManager.default.fileExists(atPath: full.path), key == "A")
            if key == "A" { XCTAssertEqual(try Data(contentsOf: full), try Data(contentsOf: png)) }
            XCTAssertFalse(FileManager.default.fileExists(atPath: child.appendingPathComponent("capture-report.json").path))
            XCTAssertTrue(try String(contentsOf: child.appendingPathComponent("README.md"), encoding: .utf8).contains("../capture-report.json"))
            if key == "A" {
                XCTAssertTrue(try String(contentsOf: child.appendingPathComponent("README.md"), encoding: .utf8).contains("Literal capture-report.json reference"), "Report paths must not rewrite user notes")
            }
            let manifest = try json(child.appendingPathComponent("manifest.json"))
            let paths = try XCTUnwrap(manifest["files"] as? [String: Any])
            if key == "A" { XCTAssertEqual(paths["fullSection"] as? String, "section-full.png") }
            else { XCTAssertTrue(paths["fullSection"] is NSNull) }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.appendingPathComponent("section-full.png").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.appendingPathComponent("screens").path))
        XCTAssertEqual(hierarchy["captureReportPath"] as? String, "capture-report.json")
        let supplement = AIExportDocumentation.supplement(isFolder: true, warnings: [])
        XCTAssertTrue(supplement.contains("bundlePath/section-full.png")); XCTAssertTrue(supplement.contains("bundlePath/screens/"))
        XCTAssertFalse(supplement.contains("\n- section-full.png")); XCTAssertFalse(supplement.contains("\n- screens/"))
        XCTAssertTrue(supplement.contains("PRD/requirements.json")); XCTAssertTrue(supplement.contains("PRD/TASKS.md"))
        let version = AIExportDocumentation.designVersion(scope: scope, snapshots: snapshots, isFolder: true)
        XCTAssertTrue(version.contains("A = A-v1")); XCTAssertTrue(version.contains("B = B-v1")); XCTAssertTrue(version.contains("hierarchy.json"))
    }

    func testSingleSectionScreenshotAndLegacyFallbackIdentifiersRemainCompatible() throws {
        let snapshots = ["A": snapshot()]
        let scope = try AIExportScope(sectionIDs: ["A:a"], snapshots: snapshots)
        let png = directory.appendingPathComponent("preview.png")
        try Data([137, 80, 78, 71, 13, 10, 26, 10]).write(to: png)
        let output = try AIContextExporter.export(scope: scope, snapshots: snapshots, progress: [:], changes: [], previewFiles: ["A": ["a": png]], directory: directory)
        XCTAssertEqual(try Data(contentsOf: output.appendingPathComponent("section-full.png")), try Data(contentsOf: png))
        XCTAssertTrue(AIExportDocumentation.supplement(isFolder: false, warnings: []).contains("\n- section-full.png"))
        XCTAssertEqual(AIExportDocumentation.designVersion(scope: scope, snapshots: snapshots, isFolder: false), "A-v1")
        XCTAssertEqual(AIExportDocumentation.fallbackIDs(["1:2"], fileKey: "A", isFolder: false), ["1:2"])
        XCTAssertEqual(AIExportDocumentation.fallbackIDs(["1:2"], fileKey: "A", isFolder: true), ["A:1:2"])
        let invalid = directory.appendingPathComponent("invalid.png")
        try Data("not png".utf8).write(to: invalid)
        let missing = try AIContextExporter.export(scope: scope, snapshots: snapshots, progress: [:], changes: [], previewFiles: ["A": ["a": invalid]], directory: directory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.appendingPathComponent("section-full.png").path))
    }

    func testNilAndSinglePRDScopesKeepTheirOriginalSelectionSemantics() throws {
        let prds = PRDStore(directory: directory), tasks = RequirementStore(directory: directory)
        let global = try prds.addLink(URL(string: "https://example.com/global")!, title: "Global")
        let local = try prds.addLink(URL(string: "https://example.com/local")!, title: "Local", sectionID: "A:a")
        let other = try prds.addLink(URL(string: "https://example.com/other")!, title: "Other", sectionID: "A:other")
        let generalTask = try tasks.create(title: "Global task", sourcePRDID: global.id)
        let localTask = try tasks.create(title: "Local task", sourcePRDID: local.id)
        _ = try tasks.create(title: "Other task", sourcePRDID: other.id)
        for sectionID in [nil, "A:a"] as [String?] {
            let bundle = directory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: false)
            let output = try prds.export(to: bundle, sectionID: sectionID)
            _ = try tasks.export(to: output, sectionID: sectionID)
            let docs = try XCTUnwrap(json(output.appendingPathComponent("requirements.json"))["items"] as? [[String: Any]])
            XCTAssertEqual(Set(docs.compactMap { $0["id"] as? String }), sectionID == nil ? [global.id] : [global.id, local.id])
            let records = try XCTUnwrap(json(output.appendingPathComponent("tasks.json"))["records"] as? [[String: Any]])
            XCTAssertEqual(Set(records.compactMap { $0["id"] as? String }), sectionID == nil ? [generalTask.id] : [generalTask.id, localTask.id])
        }
    }

    func testCancellationAfterFolderStagingRemovesOnlyNewBundle() async throws {
        let snapshots = ["A": snapshot()]
        let scope = try AIExportScope(sectionIDs: ["A:a"], snapshots: snapshots)
        let existing = directory.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: existing)
        let destination = directory!
        let task = Task.detached {
            try AIContextExporter.export(scope: scope, snapshots: snapshots, progress: [:], changes: [], previewFiles: [:], folder: .init(title: "Folder", sectionIDs: ["A:a"]), directory: destination, beforePublish: {
                let staging = try! FileManager.default.contentsOfDirectory(at: destination, includingPropertiesForKeys: nil).first { $0.lastPathComponent.hasSuffix(".partial") }!
                XCTAssertTrue(FileManager.default.fileExists(atPath: staging.appendingPathComponent("hierarchy.json").path))
                withUnsafeCurrentTask { $0?.cancel() }
            })
        }
        do { _ = try await task.value; XCTFail("Cancelled staging must not publish") }
        catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["keep.txt"])
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "keep")
    }

}
