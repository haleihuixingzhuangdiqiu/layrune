import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class FileFocusLoaderTests: XCTestCase {
    func testOutlineKeepsEveryDirectSourceTypeWithoutExpandingDescendants() throws {
        let outline = try FileFocusOutline.parse(manifest(), fileKey: "FixtureKey")
        XCTAssertEqual(outline.name, "Focus fixture")
        XCTAssertEqual(outline.pages.map(\.id), ["1:0", "2:0"])
        XCTAssertEqual(outline.pages[0].roots.map(\.type), ["SECTION", "FRAME", "TEXT"])
        XCTAssertEqual(outline.pages[0].roots.map(\.name), ["Section A", "Frame B", "Page note"])
        XCTAssertFalse(outline.pages.flatMap(\.roots).contains { $0.id == "1:11" })
        XCTAssertEqual(try JSONDecoder().decode(FileFocusOutline.self, from: JSONEncoder().encode(outline)), outline)
    }

    func testSelectedRootFetchesOnlyThatCompleteSubtreeWithCanvasContext() async throws {
        var requests: [[String]] = []
        let scope = FileFocusScope.selected(pageIDs: [], rootIDs: ["1:10"])
        let data = try await FigmaFileLoader.load(scope: scope, fileKey: "FixtureKey", fetchManifest: { try self.manifest() }, fetchNodes: { ids, version, _, _, _ in
            requests.append(ids)
            XCTAssertEqual(version, "v1")
            XCTAssertEqual(ids, ["1:10"])
            return try self.reply([self.section()], version: version)
        })
        XCTAssertEqual(requests, [["1:10"]])
        let file = try object(data)
        let pages = try children(file["document"])
        XCTAssertEqual(pages.count, 1)
        XCTAssertEqual(pages[0]["type"] as? String, "CANVAS")
        XCTAssertEqual(pages[0]["id"] as? String, "1:0")
        XCTAssertEqual(pages[0]["name"] as? String, "Page A")
        let roots = try children(pages[0])
        XCTAssertEqual(roots.map { $0["id"] as? String }, ["1:10"])
        XCTAssertEqual(try children(roots[0]).map { $0["id"] as? String }, ["1:11"])
        XCTAssertFalse(String(data: data, encoding: .utf8)!.contains("unselected-secret-registry"))
        XCTAssertEqual(file["figmanScopeComplete"] as? Bool, true)
        XCTAssertEqual(file["wholefileComplete"] as? Bool, false)
        let encodedScope = try JSONSerialization.data(withJSONObject: XCTUnwrap(file["figmanFocusScope"]))
        XCTAssertEqual(try JSONDecoder().decode(FileFocusScope.self, from: encodedScope), scope)

        let sourceURL = try XCTUnwrap(URL(string: "https://www.figma.com/design/FixtureKey/"))
        let imported = try Importer.importData(data, sourceURL: sourceURL)
        XCTAssertTrue(imported.isCompleteForScope)
        XCTAssertFalse(imported.isComplete)
        XCTAssertEqual(imported.focusScope, scope)
        var workspace = WorkspaceState()
        try workspace.apply(snapshot: imported)
        let saved = try XCTUnwrap(workspace.snapshots["FixtureKey"])
        XCTAssertTrue(saved.isCompleteForScope)
        XCTAssertFalse(saved.isComplete)
        XCTAssertEqual(saved.focusScope, scope)
        XCTAssertEqual(Set(saved.nodes.map(\.id)), ["0:0", "1:0", "1:10", "1:11", "1:12"])
        XCTAssertEqual(saved.nodes.first { $0.id == "1:10" }?.children, ["1:11"])
        XCTAssertEqual(saved.nodes.first { $0.id == "1:11" }?.children, ["1:12"])
        XCTAssertEqual(saved.nodes.first { $0.id == "1:12" }?.properties["characters"], "Hidden selected descendant")
        XCTAssertEqual(saved.nodes.first { $0.id == "1:12" }?.properties["visible"], "false")
        XCTAssertEqual(workspace.lastCompleteSnapshots["FixtureKey"]?.focusScope, scope)
        XCTAssertNil(workspace.incompleteSnapshots["FixtureKey"])
        XCTAssertTrue(workspace.changes.isEmpty, "Initial scoped import establishes a baseline")
    }

    func testSelectedPageFetchesWholePageWhileOtherPageRootRemainsSelectable() async throws {
        var requests: [[String]] = []
        let scope = FileFocusScope.selected(pageIDs: ["1:0"], rootIDs: ["2:10"])
        let data = try await FigmaFileLoader.load(scope: scope, fetchManifest: { try self.manifest() }, fetchNodes: { ids, version, _, _, _ in
            requests.append(ids)
            if ids == ["1:0"] { return try self.reply([self.pageA()], version: version) }
            XCTAssertEqual(ids, ["2:10"])
            return try self.reply([self.rectangle()], version: version)
        })
        XCTAssertEqual(requests, [["1:0"], ["2:10"]])
        let pages = try children(object(data)["document"])
        XCTAssertEqual(pages.count, 2)
        XCTAssertEqual(try children(pages[0]).count, 3)
        XCTAssertEqual(try children(pages[1]).first?["type"] as? String, "RECTANGLE")
    }

    func testMissingOrDeepSelectionFailsBeforeAnyNodeRequests() async throws {
        for scope in [FileFocusScope.selected(pageIDs: ["missing-page"], rootIDs: []),
                      .selected(pageIDs: [], rootIDs: ["missing-root"]),
                      .selected(pageIDs: [], rootIDs: ["1:11"])] {
            do {
                _ = try await FigmaFileLoader.load(scope: scope, fetchManifest: { try self.manifest() }, fetchNodes: { _, _, _, _, _ in
                    XCTFail("A missing selection must not trigger subtree downloads")
                    return Data()
                })
                XCTFail("Missing/direct-child-invalid scope must fail")
            } catch let error as FigmaFileLoadError {
                guard case .focusNodeMissing = error else { return XCTFail("Expected a missing-selection error") }
            }
        }
    }

    func testDirectoryChangeAfterDiscoveryFailsButNewVersionWithSameDirectoryIsRead() async throws {
        let original = try FileFocusOutline.parse(manifest(), fileKey: "FixtureKey")
        let changed = FileFocusOutline(fileKey: original.fileKey, name: original.name, version: original.version,
            pages: [FileFocusOutline.Page(id: "1:0", name: "Renamed since discovery", roots: original.pages[0].roots)] + Array(original.pages.dropFirst()))
        do {
            _ = try await FigmaFileLoader.load(scope: .selected(pageIDs: [], rootIDs: ["1:10"]), fileKey: "FixtureKey", expectedOutline: changed,
                fetchManifest: { try self.manifest() }, fetchNodes: { _, _, _, _, _ in XCTFail("Changed directory must be reviewed"); return Data() })
            XCTFail("Directory differences cannot be silently accepted")
        } catch let error as FigmaFileLoadError { XCTAssertEqual(error, .outlineChanged) }

        let data = try await FigmaFileLoader.load(scope: .selected(pageIDs: [], rootIDs: ["1:10"]), fileKey: "FixtureKey", expectedOutline: original,
            fetchManifest: { try self.manifest(version: "v2") }, fetchNodes: { ids, version, _, _, _ in
                XCTAssertEqual(ids, ["1:10"]); XCTAssertEqual(version, "v2")
                return try self.reply([self.section()], version: version)
            })
        let file = try object(data)
        XCTAssertEqual(file["version"] as? String, "v2")
        XCTAssertEqual((file["figmanImportWarnings"] as? [String])?.count, 1)
    }

    func testEmptyScopeReturnsExplicitEmptyCoverageWithoutNodeRequests() async throws {
        let data = try await FigmaFileLoader.load(scope: .selected(pageIDs: [], rootIDs: []), fetchManifest: { try self.manifest() },
            fetchNodes: { _, _, _, _, _ in XCTFail("Paused focus needs no node requests"); return Data() })
        let file = try object(data)
        XCTAssertTrue(try children(file["document"]).isEmpty)
        XCTAssertEqual(file["figmanScopeComplete"] as? Bool, true)
        XCTAssertEqual(file["wholefileComplete"] as? Bool, false)
    }

    func testUnselectedPageAndSiblingChangesDoNotBlockSelectedRootRead() async throws {
        let original = try FileFocusOutline.parse(manifest(), fileKey: "FixtureKey")
        var changed = try object(manifest(version: "v2"))
        var document = try XCTUnwrap(changed["document"] as? [String: Any])
        var pages = try children(document)
        var roots = try children(pages[0])
        roots[1] = ["id": "1:99", "name": "New unrelated group", "type": "GROUP"]
        pages[0]["children"] = roots
        pages[1]["name"] = "Renamed unrelated page"
        pages[1]["children"] = [["id": "2:99", "type": "TEXT", "name": "Unrelated replacement"]]
        document["children"] = pages; changed["document"] = document
        let changedData = try JSONSerialization.data(withJSONObject: changed)
        var requests = 0
        let data = try await FigmaFileLoader.load(scope: .selected(pageIDs: [], rootIDs: ["1:10"]), fileKey: "FixtureKey", expectedOutline: original,
            fetchManifest: { changedData }, fetchNodes: { ids, version, _, _, _ in
                requests += 1
                XCTAssertEqual(ids, ["1:10"]); XCTAssertEqual(version, "v2")
                return try self.reply([self.section()], version: version)
            })
        XCTAssertEqual(requests, 1)
        let loadedPages = try children(object(data)["document"])
        XCTAssertEqual(try children(loadedPages.first).map { $0["id"] as? String }, ["1:10"])
        let actual = try FileFocusOutline.parse(changedData, fileKey: "FixtureKey")
        XCTAssertFalse(actual.hasSameDirectory(as: original, scope: .all))
        XCTAssertFalse(actual.hasSameDirectory(as: original, scope: .selected(pageIDs: ["1:0"], rootIDs: [])), "Whole-page selection still tracks all sibling roots")
        let onlyOtherPageChanged = FileFocusOutline(fileKey: original.fileKey, name: original.name, version: "v2",
            pages: [original.pages[0], actual.pages[1]])
        XCTAssertTrue(onlyOtherPageChanged.hasSameDirectory(as: original, scope: .selected(pageIDs: ["1:0"], rootIDs: [])), "Whole-page choices ignore other pages")
    }

    func testSelectedRootNameTypeAndParentChangesRequireReselection() async throws {
        let original = try FileFocusOutline.parse(manifest(), fileKey: "FixtureKey")
        let selected = original.pages[0].roots[0]
        let cases = [
            FileFocusOutline.Page(id: "1:0", name: "Page A", roots: [.init(id: selected.id, name: "Renamed selected root", type: selected.type)]),
            FileFocusOutline.Page(id: "1:0", name: "Page A", roots: [.init(id: selected.id, name: selected.name, type: "FRAME")]),
            FileFocusOutline.Page(id: "9:0", name: "Page A", roots: [selected]),
            FileFocusOutline.Page(id: "1:0", name: "Renamed parent page", roots: [selected])
        ]
        for page in cases {
            let changed = FileFocusOutline(fileKey: "FixtureKey", name: original.name, version: "v1", pages: [page])
            do {
                _ = try await FigmaFileLoader.load(scope: .selected(pageIDs: [], rootIDs: [selected.id]), fileKey: "FixtureKey", expectedOutline: changed,
                    fetchManifest: { try self.manifest() }, fetchNodes: { _, _, _, _, _ in XCTFail("Selected directory changes must be reviewed before download"); return Data() })
                XCTFail("Selected root name/type/parent changes cannot be ignored")
            } catch let error as FigmaFileLoadError { XCTAssertEqual(error, .outlineChanged) }
        }
        let wrongFile = FileFocusOutline(fileKey: "DifferentFile", name: original.name, version: original.version, pages: original.pages)
        XCTAssertFalse(original.hasSameDirectory(as: wrongFile, scope: .selected(pageIDs: [], rootIDs: [selected.id])))
        XCTAssertFalse(original.hasSameDirectory(as: wrongFile, scope: .selected(pageIDs: [], rootIDs: [])))
    }

    func testAllScopeCannotInheritForgedPartialCoverageFromManifest() async throws {
        var supplied = try object(manifest())
        supplied["figmanFocusScope"] = ["selected": ["pageIDs": [], "rootIDs": []]]
        supplied["figmanScopeComplete"] = true
        supplied["wholefileComplete"] = false
        let fixture = try JSONSerialization.data(withJSONObject: supplied)
        let data = try await FigmaFileLoader.load(fetchManifest: { fixture }, fetchNodes: { ids, version, _, _, _ in
            try self.reply(ids == ["1:0"] ? [self.pageA()] : [self.pageB()], version: version)
        })
        let file = try object(data)
        XCTAssertNil(file["figmanFocusScope"])
        XCTAssertNil(file["figmanScopeComplete"])
        XCTAssertNil(file["wholefileComplete"])
        XCTAssertEqual(try children(file["document"]).count, 2)
    }

    func testSelectedResponseFailureNeverReturnsACompletePartialResult() async throws {
        do {
            _ = try await FigmaFileLoader.load(scope: .selected(pageIDs: [], rootIDs: ["1:10", "1:20"]),
                fetchManifest: { try self.manifest() }, fetchNodes: { ids, version, _, _, _ in
                    XCTAssertEqual(ids, ["1:10", "1:20"])
                    return try self.reply([self.section()], version: version)
                })
            XCTFail("One missing selected root invalidates the entire scoped read")
        } catch let error as FigmaFileLoadError { XCTAssertEqual(error, .missingNode("1:20")) }
    }

    private func manifest(version: String = "v1") throws -> Data {
        var first = pageA(), second = pageB()
        first["children"] = (first["children"] as! [[String: Any]]).map { item in var node = item; node.removeValue(forKey: "children"); return node }
        second["children"] = (second["children"] as! [[String: Any]]).map { item in var node = item; node.removeValue(forKey: "children"); return node }
        return try JSONSerialization.data(withJSONObject: ["name": "Focus fixture", "version": version,
            "components": ["unselected-secret-registry": ["name": "unselected-secret-registry"]],
            "document": ["id": "0:0", "type": "DOCUMENT", "children": [first, second]]])
    }
    private func section() -> [String: Any] {
        ["id": "1:10", "type": "SECTION", "name": "Section A", "children": [
            ["id": "1:11", "type": "FRAME", "name": "Deep screen", "children": [
                ["id": "1:12", "type": "TEXT", "name": "Nested text", "characters": "Hidden selected descendant", "visible": false]
            ]] as [String: Any]]]
    }
    private func frame() -> [String: Any] { ["id": "1:20", "type": "FRAME", "name": "Frame B", "children": []] }
    private func rectangle() -> [String: Any] { ["id": "2:10", "type": "RECTANGLE", "name": "Loose shape"] }
    private func pageA() -> [String: Any] {
        ["id": "1:0", "type": "CANVAS", "name": "Page A", "children": [section(), frame(), ["id": "1:30", "type": "TEXT", "name": "Page note", "characters": "Source note"]]]
    }
    private func pageB() -> [String: Any] { ["id": "2:0", "type": "CANVAS", "name": "Page B", "children": [rectangle()]] }
    private func reply(_ nodes: [[String: Any]], version: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["version": version, "nodes": Dictionary(uniqueKeysWithValues: nodes.map { ($0["id"] as! String, ["document": $0]) })])
    }
    private func object(_ data: Data) throws -> [String: Any] { try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]) }
    private func children(_ node: Any?) throws -> [[String: Any]] { try XCTUnwrap((node as? [String: Any])?["children"] as? [[String: Any]]) }
}
