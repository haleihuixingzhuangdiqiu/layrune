import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class SectionCatalogTests: XCTestCase {
    private func fixture(fileKey: String = "sectionFile") throws -> FileSnapshot {
        func node(_ id: String, _ type: String, _ name: String, parent: String? = nil, children: [String] = []) -> SourceNode {
            SourceNode(id: id, name: name, type: type, pageID: "0:1", parentID: parent, children: children)
        }
        var snapshot = FileSnapshot(fileKey: fileKey, name: "目录", version: "1", pages: [.init(id: "0:1", name: "APP")], nodes: [
            node("0:1", "CANVAS", "APP", children: ["1:1", "8:1", "8:2", "8:3", "8:4"]),
            node("1:1", "SECTION", "测试分区", parent: "0:1", children: ["2:1", "3:1", "4:1", "4:2", "4:3"]),
            node("2:1", "FRAME", "主页面", parent: "1:1", children: ["2:2", "2:3"]),
            node("2:2", "FRAME", "页面内部容器", parent: "2:1"),
            node("2:3", "TEXT", "页面内部正文", parent: "2:1"),
            node("3:1", "GROUP", "流程包装", parent: "1:1", children: ["3:2", "3:3", "3:4", "5:1"]),
            node("3:2", "TEXT", "边界外描述", parent: "3:1"),
            node("3:3", "FRAME", "搜索页", parent: "3:1"),
            node("3:4", "VECTOR", "箭头", parent: "3:1"),
            node("4:1", "INSTANCE", "单条设计说明", parent: "1:1", children: ["4:4"]),
            node("4:4", "TEXT", "说明正文", parent: "4:1"),
            node("4:2", "INSTANCE", "通用注释弹层", parent: "1:1"),
            node("4:3", "COMPONENT_SET", "组件状态", parent: "1:1", children: ["4:5"]),
            node("4:5", "COMPONENT", "组件子变体", parent: "4:3"),
            node("5:1", "SECTION", "嵌套查询", parent: "3:1", children: ["5:2", "5:3"]),
            node("5:2", "FRAME", "嵌套子页面", parent: "5:1"),
            node("5:3", "TEXT", "查询说明", parent: "5:1"),
            node("8:1", "FRAME", "散落页面", parent: "0:1", children: ["8:5"]),
            node("8:5", "TEXT", "散落页面正文", parent: "8:1"),
            node("8:2", "TEXT", "版本标题", parent: "0:1"),
            node("8:3", "INSTANCE", "大标题", parent: "0:1"),
            node("8:4", "VECTOR", "零碎元素", parent: "0:1")
        ], isComplete: true, origin: "Figma REST /v1/files")
        try Importer.prepare(&snapshot)
        return snapshot
    }

    func testOnlySectionsBecomeTasksAndFramesRemainChildMaterial() throws {
        let snapshot = try fixture()
        let catalog = SectionCatalog(snapshot: snapshot)
        XCTAssertEqual(catalog.groups.count, 2)
        XCTAssertTrue(catalog.groups.allSatisfy { $0.module.type == "SECTION" })
        let outer = try XCTUnwrap(catalog.groups.first { $0.module.nodeID == "1:1" })
        let inner = try XCTUnwrap(catalog.groups.first { $0.module.nodeID == "5:1" })
        XCTAssertNil(outer.parentSectionID)
        XCTAssertEqual(outer.childSectionIDs, ["sectionFile:5:1"])
        XCTAssertEqual(inner.parentSectionID, "sectionFile:1:1")
        XCTAssertEqual(outer.screens.map(\.id), ["2:1", "3:3", "4:3"])
        XCTAssertEqual(inner.screens.map(\.id), ["5:2"])
        XCTAssertFalse(outer.screens.contains { $0.id == "2:2" || $0.id == "4:5" || $0.id == "5:2" })
        XCTAssertEqual(snapshot.nodes.count, 22, "归类不得删减原始节点")
    }

    func testDescriptionsLooseSourcesAndPageBoundariesRemainVisible() throws {
        let catalog = SectionCatalog(snapshot: try fixture())
        let outer = try XCTUnwrap(catalog.groups.first { $0.module.nodeID == "1:1" })
        XCTAssertEqual(outer.annotations.map(\.id), ["3:2", "4:1"])
        XCTAssertEqual(outer.looseNodes.map(\.id), ["3:1", "3:4", "4:2"])
        XCTAssertFalse(outer.annotations.contains { $0.id == "4:2" }, "业务注释弹层不能被误当设计师说明")
        XCTAssertEqual(outer.otherNodeCount, 5)
        XCTAssertEqual(outer.classificationReasons.count, 8)
        XCTAssertEqual(catalog.looseByPage["0:1"]?.map(\.id), ["8:1", "8:2", "8:3", "8:4"])
        XCTAssertFalse(catalog.looseByPage["0:1"]?.contains { $0.id == "8:5" } ?? true, "顶层登记不把子树重复展开为任务")
    }

    func testSectionLinksRemainDistinctAcrossFilesWithSameNodeIDs() throws {
        let first = SectionCatalog(snapshot: try fixture(fileKey: "firstFile"))
        let second = SectionCatalog(snapshot: try fixture(fileKey: "secondFile"))
        let parents = (first.groups + second.groups).compactMap(\.parentSectionID)
        XCTAssertEqual(Set(parents), ["firstFile:1:1", "secondFile:1:1"])
        XCTAssertEqual(Set((first.groups + second.groups).map(\.id)).count, 4)
    }

    func testFileWithoutSectionsProducesNoArtificialTasks() throws {
        let nodes = [SourceNode(id: "0:1", name: "画布", type: "CANVAS", pageID: "0:1", children: ["1:1", "1:2"]),
                     SourceNode(id: "1:1", name: "散落Frame", type: "FRAME", pageID: "0:1", parentID: "0:1"),
                     SourceNode(id: "1:2", name: "散落图片", type: "RECTANGLE", pageID: "0:1", parentID: "0:1")]
        let snapshot = FileSnapshot(fileKey: "file", name: "画布", pages: [.init(id: "0:1", name: "画布")], nodes: nodes, isComplete: false, origin: "测试")
        let catalog = SectionCatalog(snapshot: snapshot)
        XCTAssertTrue(catalog.groups.isEmpty)
        XCTAssertEqual(catalog.looseByPage["0:1"]?.count, 2)
    }

    func testLegacyProgressDecodesWithoutTagsAndKeepsPlatformHistory() throws {
        let oldJSON = Data(#"{"platforms":{"android":{"status":"done","baselineHash":"old","needsReview":true}},"notes":"已验收","starred":true}"#.utf8)
        let old = try JSONDecoder().decode(ModuleProgress.self, from: oldJSON)
        XCTAssertEqual(old.platformTags, [])
        XCTAssertEqual(old.platforms["android"]?.status, .done)
        XCTAssertEqual(old.platforms["android"]?.baselineHash, "old")
        XCTAssertEqual(old.platforms["android"]?.needsReview, true)
        XCTAssertNil(old.platforms["general"], "迁移不能猜测整体状态")
        XCTAssertTrue(old.starred)
        XCTAssertEqual(old.notes, "已验收")
        XCTAssertEqual(DevPlatform.tagCases.map(\.rawValue), ["android", "ios", "web", "macos"])
    }

    func testPlatformTagsRoundTripWithoutChangingSharedStatus() throws {
        var state = WorkspaceState()
        try state.apply(snapshot: fixture())
        let id = "sectionFile:1:1"
        state.setStatus(moduleID: id, platform: .android, status: .done)
        state.setStatus(moduleID: id, platform: .general, status: .inProgress)
        state.setPlatformTags(moduleID: id, tags: ["Android", "ios", "android", "", "general", " web "])
        let decoded = try JSONDecoder().decode(WorkspaceState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(decoded.progress[id]?.platformTags, ["android", "ios", "web"])
        XCTAssertEqual(decoded.progress[id]?.platforms["general"]?.status, .inProgress)
        XCTAssertEqual(decoded.progress[id]?.platforms["android"]?.status, .done)
        state.setPlatformTags(moduleID: id, tags: [])
        XCTAssertEqual(state.progress[id]?.platforms["general"]?.status, .inProgress)
    }

    func testSyntheticInventoryCreatesOnlySectionsWhileRetainingAllSupportingSources() throws {
        let snapshot = try SyntheticFixture.inventory()
        let catalog = SectionCatalog(snapshot: snapshot)
        XCTAssertEqual(catalog.groups.count, 3, "数百个松散材料及页面内部图层不能膨胀为任务")
        XCTAssertTrue(catalog.groups.allSatisfy { $0.module.type == "SECTION" })
        let outer = try XCTUnwrap(catalog.groups.first { $0.module.nodeID == "200:1" })
        let nested = try XCTUnwrap(catalog.groups.first { $0.module.nodeID == "200:2" })
        XCTAssertEqual(outer.childSectionIDs, ["syntheticInventory:200:2"])
        XCTAssertEqual(nested.parentSectionID, outer.id)
        XCTAssertTrue(nested.module.isHidden)
        XCTAssertEqual(outer.screens.map(\.id), ["210:1"])
        XCTAssertEqual(outer.annotations.map(\.id), ["230:1"])
        XCTAssertEqual(nested.screens.map(\.id), ["220:1"])
        XCTAssertEqual(nested.annotations.map(\.id), ["220:2"])
        XCTAssertEqual(catalog.looseByPage["100:1"]?.count, 515)
        XCTAssertEqual(catalog.looseByPage["100:2"]?.map(\.id), ["300:6"])
        XCTAssertEqual(catalog.looseByPage["100:3"]?.count, 0, "空页面仍登记在目录")
        let looseGroup = try XCTUnwrap(catalog.looseByPage["100:1"]?.first { $0.id == "300:3" })
        XCTAssertEqual(looseGroup.children, ["300:4"])
        XCTAssertNotNil(snapshot.nodes.first { $0.id == "300:4" }, "Section 外包装的说明仍可从完整来源树访问")
        XCTAssertEqual(snapshot.nodes.count, 536)
    }
}

final class BoardLayoutTests: XCTestCase {
    func testPreferredVisualOrderSeedsNewCardsWithoutOverwritingManualHistory() {
        var board = BoardLayout(orders: ["notStarted": ["manual-right", "manual-left", "removed"]])
        let statuses: [String: WorkStatus] = ["manual-right": .notStarted, "manual-left": .notStarted,
                                            "new-left": .notStarted, "new-right": .notStarted]
        board.reconcile(statusByID: statuses, preferredOrder: ["manual-left", "new-left", "manual-right", "new-right", "new-left", "absent"])
        XCTAssertEqual(board.orderedIDs(for: .notStarted), ["manual-right", "manual-left", "removed", "new-left", "new-right"])
        let saved = board
        board.reconcile(statusByID: statuses, preferredOrder: ["new-right", "new-left", "manual-left", "manual-right"])
        XCTAssertEqual(board, saved)
    }

    func testMoveAcrossColumnsAndInsertBeforeDeduplicates() {
        var board = BoardLayout(orders: ["notStarted": ["a", "b", "a"], "done": ["c", "a"]])
        XCTAssertEqual(board.orderedIDs(for: .notStarted), ["a", "b"])
        XCTAssertEqual(board.orderedIDs(for: .done), ["c"])
        board.move(id: "b", toStatus: .done, beforeID: "c")
        XCTAssertEqual(board.orderedIDs(for: .notStarted), ["a"])
        XCTAssertEqual(board.orderedIDs(for: .done), ["b", "c"])
        board.move(id: "c", toStatus: .done, beforeID: "b")
        XCTAssertEqual(board.orderedIDs(for: .done), ["c", "b"])
        board.move(id: "c", toStatus: .done, beforeID: "c")
        XCTAssertEqual(board.orderedIDs(for: .done), ["c", "b"])
    }

    func testReconcileRetainsUnknownAndRemovedHistoryWithoutDuplicates() throws {
        var board = BoardLayout(orders: ["notStarted": ["a", "removed"], "done": ["b"], "futureStatus": ["unknown"]])
        board.reconcile(statusByID: ["a": .done, "b": .done, "new": .blocked])
        XCTAssertEqual(board.orderedIDs(for: .notStarted), ["removed"])
        XCTAssertEqual(board.orderedIDs(for: .done), ["b", "a"])
        XCTAssertEqual(board.orderedIDs(for: .blocked), ["new"])
        XCTAssertEqual(board.orders["futureStatus"], ["unknown"])
        let before = board
        board.reconcile(statusByID: ["a": .done, "b": .done, "new": .blocked])
        XCTAssertEqual(board, before)
        XCTAssertEqual(try JSONDecoder().decode(BoardLayout.self, from: JSONEncoder().encode(board)), board)
    }

    func testBoardDefaultsDecodeAndHistoricalDuplicatesNormalize() throws {
        XCTAssertEqual(try JSONDecoder().decode(BoardLayout.self, from: Data("{}".utf8)), BoardLayout())
        let legacy = Data(#"{"orders":{"notStarted":["x","x",""],"inProgress":["x","y"],"legacy":["z","y"]}}"#.utf8)
        let board = try JSONDecoder().decode(BoardLayout.self, from: legacy)
        XCTAssertEqual(board.orderedIDs(for: .notStarted), ["x"])
        XCTAssertEqual(board.orderedIDs(for: .inProgress), ["y"])
        XCTAssertEqual(board.orders["legacy"], ["z"])
    }
}
