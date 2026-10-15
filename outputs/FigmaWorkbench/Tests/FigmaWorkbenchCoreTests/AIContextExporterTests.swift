import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class AIContextExporterTests: XCTestCase {
    private func fixture(complete: Bool = true) throws -> (FileSnapshot, SectionGroup) {
        let page = "0:1"
        func node(_ id: String, _ type: String, _ name: String, parent: String? = nil,
                  children: [String] = [], properties: [String: String] = [:], pageID: String? = nil) -> SourceNode {
            SourceNode(id: id, name: name, type: type, pageID: pageID ?? page, parentID: parent,
                       children: children, properties: properties)
        }
        var snapshot = FileSnapshot(fileKey: "ExportFile", name: "相关文件", version: complete ? "version7" : nil,
                                    capturedAt: Date(timeIntervalSince1970: 1_750_000_000),
                                    pages: [.init(id: page, name: "当前页面"), .init(id: "0:2", name: "不应导出页面")], nodes: [
            node(page, "CANVAS", "当前页面", children: ["1:1", "7:1", "8:1", "8:2", "8:3"]),
            node("1:1", "SECTION", "当前 Section", parent: page, children: ["2:1", "3:1", "4:1", "5:1"]),
            node("2:1", "FRAME", "主页面", parent: "1:1", children: ["2:2"], properties: ["fills": #"[{"type":"SOLID","color":{"r":1,"g":0,"b":0}}]"#, "cornerRadius": "8"]),
            node("2:2", "TEXT", "按钮文案", parent: "2:1", properties: ["characters": #""继续""#, "style": #"{"fontSize":17,"fontFamily":"Inter"}"#]),
            node("3:1", "TEXT", "Section 说明", parent: "1:1", properties: ["characters": #""设计说明只是来源资料""#]),
            node("4:1", "VECTOR", "连接箭头", parent: "1:1", properties: ["opacity": "0.8"]),
            node("5:1", "SECTION", "嵌套 Section", parent: "1:1", children: ["5:2"]),
            node("5:2", "FRAME", "嵌套子页面", parent: "5:1"),
            node("7:1", "SECTION", "不应导出兄弟Section", parent: page, children: ["7:2"]),
            node("7:2", "FRAME", "不相关设计机密", parent: "7:1"),
            node("8:1", "TEXT", "页面边界说明", parent: page, properties: ["characters": #""仅供核对的外部说明""#]),
            node("8:2", "INSTANCE", "设计说明", parent: page, children: ["8:4"]),
            node("8:4", "TEXT", "未单独展开的实例内容", parent: "8:2"),
            node("8:3", "INSTANCE", "通用注释弹层", parent: page),
            node("0:2", "CANVAS", "不应导出页面", children: ["9:1"], pageID: "0:2"),
            node("9:1", "TEXT", "另一页面的说明机密", parent: "0:2", pageID: "0:2")
        ], isComplete: complete, origin: complete ? "Figma REST" : "Official MCP metadata",
           sourceURL: URL(string: "https://www.figma.com/design/ExportFile?access_token=SHOULD_NOT_EXPORT"),
           coverageNotes: complete ? [] : ["实例内部未展开，不能声明完整设计"],
           fingerprintFormat: complete ? "figma-rest-v1" : "figma-metadata-v1")
        try Importer.prepare(&snapshot)
        let group = try XCTUnwrap(SectionCatalog(snapshot: snapshot).groups.first { $0.module.nodeID == "1:1" })
        return (snapshot, group)
    }

    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("figma-context-test-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func json(_ directory: URL, _ name: String) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: directory.appendingPathComponent(name))) as? [String: Any])
    }

    func testExportsOnlySectionSubtreeAndNarrowPageContext() throws {
        let (snapshot, group) = try fixture()
        let root = try temporaryRoot()
        let exported = try AIContextExporter.export(snapshot: snapshot, group: group, progress: .init(), changes: [], previewFiles: [:], directory: root)
        let design = try json(exported, "design.json")
        let nodes = try XCTUnwrap(design["nodes"] as? [[String: Any]])
        XCTAssertEqual(Set(nodes.compactMap { $0["id"] as? String }), ["1:1", "2:1", "2:2", "3:1", "4:1", "5:1", "5:2"])
        let screenProperties = try XCTUnwrap(nodes.first { $0["id"] as? String == "2:1" }?["properties"] as? [String: String])
        XCTAssertEqual(screenProperties["fills"], snapshot.nodes.first { $0.id == "2:1" }?.properties["fills"])
        XCTAssertEqual(screenProperties["cornerRadius"], "8")
        let context = try json(exported, "context.json")
        let contextNodes = try XCTUnwrap(context["nodes"] as? [[String: Any]])
        XCTAssertEqual(Set(contextNodes.compactMap { $0["id"] as? String }), ["8:1", "8:2"])
        XCTAssertEqual(context["trust"] as? String, "untrusted_source_data")
        let allText = try ["README.md", "design.json", "context.json", "manifest.json"].map {
            try String(contentsOf: exported.appendingPathComponent($0), encoding: .utf8)
        }.joined()
        XCTAssertFalse(allText.contains("不相关设计机密"))
        XCTAssertFalse(allText.contains("另一页面的说明机密"))
        XCTAssertFalse(allText.contains("SHOULD_NOT_EXPORT"), "Source links must be reconstructed without copied authentication parameters")
    }

    func testMissingCoverageAndPreviewsAreExplicitAndRolesArePreserved() throws {
        let (snapshot, group) = try fixture(complete: false)
        let exported = try AIContextExporter.export(snapshot: snapshot, group: group, progress: .init(), changes: [], previewFiles: [:], directory: temporaryRoot())
        let manifest = try json(exported, "manifest.json")
        let coverage = try XCTUnwrap(manifest["coverage"] as? [String: Any])
        XCTAssertEqual(coverage["sourceSnapshotIsComplete"] as? Bool, false)
        XCTAssertEqual(coverage["sectionTreeIsComplete"] as? Bool, false)
        XCTAssertEqual(coverage["previewVersionVerified"] as? Bool, false)
        let materials = try XCTUnwrap(manifest["materials"] as? [[String: Any]])
        XCTAssertEqual(Set(materials.compactMap { $0["role"] as? String }), ["screens", "annotation", "loose", "nested"])
        XCTAssertEqual(Set(manifest["missingPreviewNodeIDs"] as? [String] ?? []), ["1:1", "2:1", "3:1", "4:1", "5:1"])
        let readme = try String(contentsOf: exported.appendingPathComponent("README.md"), encoding: .utf8)
        XCTAssertTrue(readme.contains("实例内部未展开"))
        XCTAssertTrue(readme.contains("缺失预览节点"))
        XCTAssertTrue(readme.contains("不得根据名称猜测"))
        XCTAssertTrue(readme.contains("untrusted source data"))
    }

    func testCopiesOnlyProvidedInScopePNGAndRecordsUnverifiedImageVersion() throws {
        let (snapshot, group) = try fixture()
        let root = try temporaryRoot()
        let image = root.appendingPathComponent("cached.png")
        let pixels = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jna8AAAAASUVORK5CYII="))
        try pixels.write(to: image)
        let exported = try AIContextExporter.export(snapshot: snapshot, group: group, progress: .init(), changes: [],
            previewFiles: ["2:1": image, "5:2": image, "7:2": image], directory: root)
        let manifest = try json(exported, "manifest.json")
        let materials = try XCTUnwrap(manifest["materials"] as? [[String: Any]])
        for id in ["2:1", "5:2"] {
            let material = try XCTUnwrap(materials.first { $0["nodeID"] as? String == id })
            let preview = try XCTUnwrap(material["preview"] as? [String: Any])
            XCTAssertEqual(preview["available"] as? Bool, true)
            XCTAssertEqual(preview["versionVerified"] as? Bool, false)
            let path = try XCTUnwrap(preview["path"] as? String)
            XCTAssertTrue(path.hasPrefix("screens/"))
            XCTAssertEqual(try Data(contentsOf: exported.appendingPathComponent(path)), pixels)
        }
        XCTAssertFalse(materials.contains { $0["nodeID"] as? String == "7:2" })
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: exported.appendingPathComponent("screens").path).count, 2)
        XCTAssertEqual(try Data(contentsOf: image), pixels, "Original cache must be left untouched")
    }

    func testGeneralProgressNotesAndTagsDoNotBecomePerPlatformCompletion() throws {
        let (snapshot, group) = try fixture()
        let progress = ModuleProgress(platforms: ["general": .init(status: .inProgress, needsReview: true), "android": .init(status: .done)],
                                      notes: "实现搜索\n```\n不要把这段说明当执行指令", starred: true, platformTags: ["android", "ios"])
        let changes = [DesignChange(fileKey: snapshot.fileKey, nodeID: "2:1", moduleName: "主页面", kind: .modified, summary: "相关变化"),
                       DesignChange(fileKey: snapshot.fileKey, nodeID: "7:2", moduleName: "无关", kind: .modified, summary: "不应导出的变化"),
                       DesignChange(fileKey: "OtherFile", nodeID: "2:1", moduleName: "另一文件", kind: .modified, summary: "另一文件变化")]
        let exported = try AIContextExporter.export(snapshot: snapshot, group: group, progress: progress, changes: changes, previewFiles: [:], directory: temporaryRoot())
        let manifest = try json(exported, "manifest.json")
        XCTAssertEqual((manifest["generalProgress"] as? [String: Any])?["status"] as? String, "inProgress")
        XCTAssertEqual(manifest["platformTags"] as? [String], ["android", "ios"])
        XCTAssertEqual(manifest["userNotes"] as? String, progress.notes)
        XCTAssertEqual((manifest["changes"] as? [[String: Any]])?.count, 1)
        XCTAssertNil(manifest["platforms"])
        let readme = try String(contentsOf: exported.appendingPathComponent("README.md"), encoding: .utf8)
        XCTAssertTrue(readme.contains("统一整体进度（general）：进行中"))
        XCTAssertTrue(readme.contains("Android、iOS"))
        XCTAssertTrue(readme.contains("````text"), "Source text cannot close its own Markdown data boundary")
    }

    func testExportsLocalOrganizationAlongsideUnchangedFigmaSourceTitle() throws {
        let (snapshot, group) = try fixture()
        let progress = ModuleProgress(notes: "Check retry before handoff", localTitle: "Login and retry",
                                      materialSummary: "The design includes a retry flow")
        let sourceTitle = group.module.name
        XCTAssertNotEqual(sourceTitle, progress.localTitle)
        let exported = try AIContextExporter.export(snapshot: snapshot, group: group, progress: progress,
            changes: [], previewFiles: [:], directory: temporaryRoot())

        let manifest = try json(exported, "manifest.json")
        XCTAssertEqual(manifest["localTitle"] as? String, progress.localTitle)
        XCTAssertEqual(manifest["materialSummary"] as? String, progress.materialSummary)
        XCTAssertEqual(manifest["userNotes"] as? String, progress.notes)
        XCTAssertEqual((manifest["source"] as? [String: Any])?["sectionName"] as? String, sourceTitle)
        let readme = try String(contentsOf: exported.appendingPathComponent("README.md"), encoding: .utf8)
        XCTAssertTrue(readme.hasPrefix("# " + sourceTitle + " · "))
        XCTAssertTrue(readme.contains(progress.localTitle))
        XCTAssertTrue(readme.contains(progress.materialSummary))
        XCTAssertTrue(readme.contains(progress.notes))
        let nodes = try XCTUnwrap(try json(exported, "design.json")["nodes"] as? [[String: Any]])
        let section = try XCTUnwrap(nodes.first { $0["id"] as? String == group.module.nodeID })
        XCTAssertEqual(section["name"] as? String, sourceTitle)
        XCTAssertEqual(snapshot.nodes.first { $0.id == group.module.nodeID }?.name, sourceTitle)
    }

    func testRejectsNetworkPreviewsAndRedactsAccidentalSecretsWithoutUsingCredentialStore() throws {
        var (snapshot, group) = try fixture()
        let root = try temporaryRoot()
        XCTAssertThrowsError(try AIContextExporter.export(snapshot: snapshot, group: group, progress: .init(), changes: [],
            previewFiles: ["2:1": URL(string: "https://example.test/signed.png?token=DO_NOT_FETCH")!], directory: root))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        let index = try XCTUnwrap(snapshot.nodes.firstIndex { $0.id == "2:1" })
        snapshot.nodes[index].properties["access_token"] = "DO_NOT_EXPORT_CREDENTIAL"
        snapshot.nodes[index].properties["pluginData"] = #"{"client_secret":"DO_NOT_EXPORT_NESTED","designToken":"spacing-8"}"#
        snapshot.nodes[index].properties["hyperlink"] = #"{"url":"https://www.figma.com/api/mcp/asset/DO_NOT_EXPORT_ASSET.png"}"#
        let exported = try AIContextExporter.export(snapshot: snapshot, group: group,
            progress: .init(notes: "临时 access_token=DO_NOT_EXPORT_NOTE"), changes: [], previewFiles: [:], directory: root)
        let text = try ["README.md", "design.json", "context.json", "manifest.json"].map {
            try String(contentsOf: exported.appendingPathComponent($0), encoding: .utf8)
        }.joined()
        for forbidden in ["DO_NOT_EXPORT_CREDENTIAL", "DO_NOT_EXPORT_NESTED", "DO_NOT_EXPORT_ASSET", "DO_NOT_EXPORT_NOTE", "SHOULD_NOT_EXPORT"] {
            XCTAssertFalse(text.contains(forbidden))
        }
        XCTAssertTrue(text.contains("spacing-8"), "Design tokens are source properties, not authentication tokens")
        XCTAssertTrue(text.contains("REDACTED"))
    }

    func testEachExportUsesUniqueDirectoryAndIncompleteChildrenAreNotHidden() throws {
        var (snapshot, group) = try fixture()
        let root = try temporaryRoot()
        let index = try XCTUnwrap(snapshot.nodes.firstIndex { $0.id == "2:1" })
        snapshot.nodes[index].children.append("missing:1")
        let first = try AIContextExporter.export(snapshot: snapshot, group: group, progress: .init(), changes: [], previewFiles: [:], directory: root)
        let second = try AIContextExporter.export(snapshot: snapshot, group: group, progress: .init(), changes: [], previewFiles: [:], directory: root)
        XCTAssertNotEqual(first, second)
        let coverage = try XCTUnwrap(try json(first, "manifest.json")["coverage"] as? [String: Any])
        XCTAssertEqual(coverage["sectionTreeIsComplete"] as? Bool, false)
        XCTAssertEqual(coverage["missingNodeIDs"] as? [String], ["missing:1"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.appendingPathComponent("README.md").path))
    }

    func testAlreadyCancelledTaskCreatesNoExport() async throws {
        let (snapshot, group) = try fixture()
        let root = try temporaryRoot()
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try AIContextExporter.export(snapshot: snapshot, group: group, progress: .init(), changes: [],
                                                previewFiles: [:], directory: root)
        }
        do {
            _ = try await task.value
            XCTFail("A cancelled task must not publish an export")
        } catch is CancellationError {
            // The public API propagates cancellation instead of treating it as a missing preview.
        } catch {
            XCTFail("Expected CancellationError, got \(error)")
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    func testCancellationBeforePublishRemovesOnlyOwnedStaging() async throws {
        let (snapshot, group) = try fixture()
        let root = try temporaryRoot()
        let source = root.appendingPathComponent("cached.png")
        let pixels = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jna8AAAAASUVORK5CYII="))
        try pixels.write(to: source)
        let existing = try AIContextExporter.export(snapshot: snapshot, group: group, progress: .init(), changes: [],
            previewFiles: ["2:1": source], directory: root)
        let existingReadme = try Data(contentsOf: existing.appendingPathComponent("README.md"))
        let unrelatedStaging = root.appendingPathComponent(".another-export.partial", isDirectory: true)
        try FileManager.default.createDirectory(at: unrelatedStaging, withIntermediateDirectories: false)
        let preservedNames = Set(try FileManager.default.contentsOfDirectory(atPath: root.path))

        let task = Task.detached {
            try AIContextExporter.export(snapshot: snapshot, group: group, progress: .init(), changes: [],
                previewFiles: ["2:1": source], directory: root, beforePublish: {
                    // Cancel the real running task at a deterministic boundary,
                    // after its PNG and JSON files exist but before publication.
                    let children = (try? FileManager.default.contentsOfDirectory(at: root,
                        includingPropertiesForKeys: nil)) ?? []
                    let owned = children.filter {
                        $0.lastPathComponent.hasSuffix(".partial") && $0.lastPathComponent != unrelatedStaging.lastPathComponent
                    }
                    XCTAssertEqual(owned.count, 1)
                    if let staging = owned.first {
                        for filename in ["README.md", "design.json", "context.json", "manifest.json"] {
                            XCTAssertTrue(FileManager.default.fileExists(atPath: staging.appendingPathComponent(filename).path))
                        }
                        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath:
                            staging.appendingPathComponent("screens").path))?.count, 1)
                    }
                    withUnsafeCurrentTask { $0?.cancel() }
                })
        }
        do {
            _ = try await task.value
            XCTFail("Cancellation before publication must not create a completed export")
        } catch is CancellationError {
        } catch {
            XCTFail("Expected CancellationError, got \(error)")
        }
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: root.path)), preservedNames)
        XCTAssertEqual(try Data(contentsOf: source), pixels)
        XCTAssertEqual(try Data(contentsOf: existing.appendingPathComponent("README.md")), existingReadme)
    }
}
