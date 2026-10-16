import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class CoreTests: XCTestCase {
    private let sourceURL = URL(string: "https://www.figma.com/design/testFile/design?node-id=2-1")!

    private func leaf(_ id: String, name: String = "文字", characters: String = "初始", color: Double = 0.2) -> [String: Any] {
        ["id": id, "name": name, "type": "TEXT", "characters": characters,
         "fills": [["type": "SOLID", "color": ["r": color, "g": 0.2, "b": 0.3]]],
         "absoluteBoundingBox": ["x": 120, "y": 240, "width": 100, "height": 20]]
    }

    private func section(_ id: String = "2:1", name: String = "测试分区", children: [[String: Any]]) -> [String: Any] {
        ["id": id, "name": name, "type": "SECTION", "children": children,
         "absoluteBoundingBox": ["x": 100, "y": 200, "width": 800, "height": 900]]
    }

    private func rest(version: String? = "1", children: [[String: Any]], secondPage: [[String: Any]]? = nil) throws -> FileSnapshot {
        var pages: [[String: Any]] = [["id": "1:1", "name": "测试画布一", "type": "CANVAS", "children": children]]
        if let secondPage { pages.append(["id": "1:2", "name": "测试画布二", "type": "CANVAS", "children": secondPage]) }
        var object: [String: Any] = ["name": "测试文件", "document": ["id": "0:0", "name": "Document", "type": "DOCUMENT", "children": pages]]
        if let version { object["version"] = version }
        return try Importer.importData(JSONSerialization.data(withJSONObject: object), sourceURL: sourceURL)
    }

    private func inventory(nodes: [[String: Any]]? = nil) throws -> FileSnapshot {
        let base: [[String: Any]] = [
            ["id": "1:1", "name": "测试画布一", "type": "canvas", "parent": NSNull(), "page": 0, "children": [1, 3], "attributes": [:], "bounds": [:]],
            ["id": "2:1", "name": "测试分区", "type": "section", "parent": 0, "page": 0, "children": [2], "attributes": ["hidden": "true"], "bounds": ["x": "100"]],
            ["id": "3:1", "name": "单条设计说明", "type": "instance", "parent": 1, "page": 0, "children": [], "attributes": [:], "bounds": [:]],
            ["id": "4:1", "name": "孤立图形", "type": "vector", "parent": 0, "page": 0, "children": [], "attributes": [:], "bounds": [:]]
        ]
        let object: [String: Any] = ["fileKey": "testFile", "source": "Official Figma MCP", "generatedAt": "2026-10-13T12:00:00Z",
                                  "pages": [["id": "1:1", "name": "测试画布一"]], "nodes": nodes ?? base]
        return try Importer.importData(JSONSerialization.data(withJSONObject: object))
    }

    func testInventoryPreservesHiddenInstancesAndUnclassifiedRoots() throws {
        let snapshot = try inventory()
        XCTAssertFalse(snapshot.isComplete)
        XCTAssertNil(snapshot.version)
        XCTAssertEqual(snapshot.nodes.count, 4)
        XCTAssertEqual(snapshot.nodes.first { $0.id == "3:1" }?.type, "INSTANCE")
        let records = snapshot.records(includeUnclassified: true)
        XCTAssertEqual(records.count, 2)
        XCTAssertTrue(try XCTUnwrap(records.first { $0.nodeID == "2:1" }).isHidden)
        XCTAssertFalse(try XCTUnwrap(records.first { $0.nodeID == "4:1" }).isCandidate)
        XCTAssertEqual(snapshot.unclassifiedNodeIDs, ["4:1"])
    }

    func testNestedSectionsAndAllDescendantsAffectModuleHashes() throws {
        let before = try rest(children: [section(children: [section("2:2", name: "嵌套修改", children: [leaf("3:1")])])])
        let after = try rest(version: "2", children: [section(children: [section("2:2", name: "嵌套修改", children: [leaf("3:1", color: 0.9)])])])
        XCTAssertEqual(before.records().count, 2)
        XCTAssertNotEqual(before.records()[0].contentHash, after.records()[0].contentHash)
        XCTAssertNotEqual(before.records()[1].contentHash, after.records()[1].contentHash)
        XCTAssertTrue(try XCTUnwrap(after.nodes.first { $0.id == "3:1" }).properties["fills"]?.contains("0.9") == true)
        var state = WorkspaceState()
        try state.apply(snapshot: before)
        XCTAssertTrue(state.changes.isEmpty)
        try state.apply(snapshot: after)
        XCTAssertEqual(Set(state.changes.map(\.nodeID)), ["2:1", "2:2"])
        XCTAssertTrue(state.changes.allSatisfy { $0.kind == .modified })
    }

    func testPlatformCompletionAndReviewAreIndependentAndPersistentAcrossRename() throws {
        let before = try rest(children: [section(children: [leaf("3:1")])])
        var state = WorkspaceState()
        try state.apply(snapshot: before)
        let id = try XCTUnwrap(state.modules.first).id
        state.setStatus(moduleID: id, platform: .android, status: .done)
        state.setStatus(moduleID: id, platform: .ios, status: .inProgress)
        state.setNotes(moduleID: id, notes: "Android 验收记录")
        state.toggleStar(moduleID: id)
        let baseline = state.progress[id]?.platforms["android"]?.baselineHash
        let after = try rest(version: "2", children: [section(name: "更名后的分区", children: [leaf("3:1", characters: "已修改")])])
        try state.apply(snapshot: after)
        XCTAssertEqual(state.modules.first?.id, id)
        XCTAssertEqual(state.progress[id]?.platforms["android"]?.status, .done)
        XCTAssertEqual(state.progress[id]?.platforms["android"]?.baselineHash, baseline)
        XCTAssertEqual(state.progress[id]?.platforms["android"]?.needsReview, true)
        XCTAssertEqual(state.progress[id]?.platforms["ios"]?.status, .inProgress)
        XCTAssertEqual(state.progress[id]?.platforms["ios"]?.needsReview, true)
        XCTAssertEqual(state.progress[id]?.notes, "Android 验收记录")
        XCTAssertEqual(state.progress[id]?.starred, true)
        state.acknowledge(moduleID: id, platform: .android, needsWork: true)
        XCTAssertEqual(state.progress[id]?.platforms["android"]?.status, .inProgress)
        XCTAssertEqual(state.progress[id]?.platforms["android"]?.baselineHash, baseline)
        try state.apply(snapshot: after)
        XCTAssertEqual(state.progress[id]?.platforms["android"]?.needsReview, false, "同一已复核快照不能反复标为待复核")
        let third = try rest(version: "3", children: [section(name: "更名后的分区", children: [leaf("3:1", characters: "再次修改")])])
        try state.apply(snapshot: third)
        XCTAssertEqual(state.progress[id]?.platforms["android"]?.needsReview, true)
    }

    func testOverlappingGroupsWithDifferentBaselinesDoNotReplayReviewedRemoteVersion() throws {
        let first = try rest(version: "1", children: [section(children: [leaf("3:1", characters: "First")])])
        let second = try rest(version: "2", children: [section(children: [leaf("3:1", characters: "Second")])])
        let latest = try rest(version: "3", children: [section(children: [leaf("3:1", characters: "Latest")])])
        var state = WorkspaceState(); try state.apply(snapshot: first)
        let id = "testFile:2:1"
        state.setStatus(moduleID: id, platform: .general, status: .done)
        var otherGroup = WorkspaceState(); try otherGroup.apply(snapshot: second)

        try state.apply(snapshot: latest)
        XCTAssertEqual(state.changes.count, 1)
        let originalEvent = try XCTUnwrap(state.changes.first)
        XCTAssertEqual(originalEvent.beforeHash, first.records().first?.contentHash)
        state.acknowledge(moduleID: id, platform: .general, needsWork: false)

        // Group selection restores its observation while sharing acknowledged progress
        // and change history with the other groups.
        state.snapshots = otherGroup.snapshots
        state.lastCompleteSnapshots = otherGroup.lastCompleteSnapshots
        try state.apply(snapshot: latest)
        XCTAssertEqual(state.changes.count, 1)
        XCTAssertEqual(state.changes.first?.id, originalEvent.id)
        XCTAssertEqual(state.changes.first?.beforeHash, originalEvent.beforeHash)
        XCTAssertEqual(state.progress[id]?.platforms["general"]?.needsReview, false)
        XCTAssertEqual(state.progress[id]?.platforms["general"]?.status, .done)
    }

    func testPartialReadNeverDeletesAndNextCompleteDiffUsesLastComplete() throws {
        var state = WorkspaceState()
        try state.apply(snapshot: rest(children: [section(children: [leaf("3:1")]), section("2:2", name: "保留记录", children: [])]))
        let deletedID = "testFile:2:2"
        state.setStatus(moduleID: deletedID, platform: .web, status: .done)
        state.setNotes(moduleID: deletedID, notes: "删除后仍应保留")
        try state.apply(snapshot: rest(version: nil, children: []))
        XCTAssertEqual(state.modules.count, 2)
        XCTAssertTrue(state.changes.isEmpty)
        XCTAssertNotNil(state.incompleteSnapshots["testFile"])
        try state.apply(snapshot: rest(version: "2", children: [section(children: [leaf("3:1", characters: "新文案")])]))
        XCTAssertEqual(state.changes.filter { $0.kind == .removed }.map(\.nodeID), ["2:2"])
        XCTAssertEqual(state.changes.filter { $0.kind == .modified }.map(\.nodeID), ["2:1"])
        XCTAssertEqual(state.progress[deletedID]?.notes, "删除后仍应保留")
        XCTAssertEqual(state.progress[deletedID]?.platforms["web"]?.needsReview, true)
    }

    func testFirstRESTAfterMetadataDoesNotFabricateUpdates() throws {
        var state = WorkspaceState()
        try state.apply(snapshot: inventory())
        state.setStatus(moduleID: "testFile:2:1", platform: .android, status: .done)
        let baseline = state.progress["testFile:2:1"]?.platforms["android"]?.baselineHash
        try state.apply(snapshot: rest(children: [section(children: [leaf("3:1")])]))
        XCTAssertTrue(state.changes.isEmpty)
        XCTAssertEqual(state.progress["testFile:2:1"]?.platforms["android"]?.baselineHash, baseline)
        XCTAssertEqual(state.progress["testFile:2:1"]?.platforms["android"]?.needsReview, false)
    }

    func testLaterRESTChangeReviewsWorkCompletedAgainstMetadataAndPreservesNotes() throws {
        var state = WorkspaceState()
        try state.apply(snapshot: inventory())
        let id = "testFile:2:1"
        state.setStatus(moduleID: id, platform: .general, status: .done)
        state.setNotes(moduleID: id, notes: "离线开发验收记录")
        let originalCompletion = try XCTUnwrap(state.progress[id]?.platforms["general"])

        try state.apply(snapshot: rest(children: [section(children: [leaf("3:1")])]))
        XCTAssertTrue(state.changes.isEmpty)
        XCTAssertEqual(state.progress[id]?.platforms["general"]?.needsReview, false)
        XCTAssertNotNil(state.lastCompleteSnapshots["testFile"], "首次 REST 只记录以后可比较的来源基线")

        // Persisted state must retain the bridge; no second in-memory-only baseline is required.
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        state = try decoder.decode(WorkspaceState.self, from: encoder.encode(state))
        try state.apply(snapshot: rest(version: "2", children: [section(children: [leaf("3:1", characters: "真实修改")])]))
        XCTAssertEqual(state.progress[id]?.platforms["general"]?.needsReview, true)
        XCTAssertEqual(state.progress[id]?.platforms["general"]?.status, .done)
        XCTAssertEqual(state.progress[id]?.platforms["general"]?.baselineHash, originalCompletion.baselineHash)
        XCTAssertEqual(state.progress[id]?.notes, "离线开发验收记录")
        XCTAssertEqual(state.changes.map(\.nodeID), ["2:1"])

        state.acknowledge(moduleID: id, platform: .general, needsWork: false)
        try state.apply(snapshot: rest(version: "3", children: [section(children: [leaf("3:1", characters: "真实修改")])]))
        XCTAssertEqual(state.progress[id]?.platforms["general"]?.needsReview, false, "已复核的同一内容不重复报警")
        XCTAssertEqual(state.progress[id]?.notes, "离线开发验收记录")
    }

    func testMovingSameNodeBetweenPagesIsNotDeleteAndAdd() throws {
        var state = WorkspaceState()
        try state.apply(snapshot: rest(children: [section(children: [])], secondPage: []))
        let id = try XCTUnwrap(state.modules.first).id
        state.setStatus(moduleID: id, platform: .macos, status: .done)
        try state.apply(snapshot: rest(version: "2", children: [], secondPage: [section(children: [])]))
        XCTAssertEqual(state.modules.first?.id, id)
        XCTAssertEqual(state.modules.first?.pageID, "1:2")
        XCTAssertEqual(state.changes.count, 1)
        XCTAssertEqual(state.changes.first?.kind, .modified)
        XCTAssertEqual(state.progress[id]?.platforms["macos"]?.status, .done)
        XCTAssertEqual(state.progress[id]?.platforms["macos"]?.needsReview, true)
        XCTAssertEqual(state.changes.first?.beforeHash, state.changes.first?.afterHash, "跨页移动可能完全不改变内容指纹")
    }

    func testRepeatedNamesRemainSeparateSources() throws {
        let snapshot = try rest(children: [section("2:1", children: []), section("2:2", children: [])], secondPage: [section("2:3", children: [])])
        XCTAssertEqual(snapshot.records().count, 3)
        XCTAssertEqual(Set(snapshot.records().map(\.id)).count, 3)
    }

    func testCanvasTranslationDoesNotPretendContentChanged() throws {
        let before = try rest(children: [section(children: [leaf("3:1")])])
        var movedText = leaf("3:1")
        movedText["absoluteBoundingBox"] = ["x": 520, "y": 840, "width": 100, "height": 20]
        var movedSection = section(children: [movedText])
        movedSection["absoluteBoundingBox"] = ["x": 500, "y": 800, "width": 800, "height": 900]
        let after = try rest(version: "2", children: [movedSection])
        XCTAssertEqual(before.records().first?.contentHash, after.records().first?.contentHash)
    }

    func testMalformedTreeFailsAtomicallyAndTruncatedContainerIsPartial() throws {
        XCTAssertThrowsError(try rest(children: [section(children: [leaf("3:1"), leaf("3:1")])]))
        let truncated = try rest(children: [["id": "2:1", "name": "深度受限", "type": "FRAME"]])
        XCTAssertFalse(truncated.isComplete)
        XCTAssertFalse(truncated.coverageNotes.isEmpty)
        var state = WorkspaceState()
        try state.apply(snapshot: inventory())
        let ids = state.snapshots["testFile"]?.nodes.map(\.id)
        var bad = try inventory()
        bad.nodes[1].parentID = "missing"
        XCTAssertThrowsError(try state.apply(snapshot: bad))
        XCTAssertEqual(state.snapshots["testFile"]?.nodes.map(\.id), ids)
    }

    func testCorruptStoreIsNotSilentlyResetAndValidStateRoundTrips() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("figma-core-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(directory: directory)
        XCTAssertTrue(try store.load().snapshots.isEmpty)
        var state = WorkspaceState()
        try state.apply(snapshot: rest(children: [section(children: [])]))
        state.setStatus(moduleID: "testFile:2:1", platform: .ios, status: .done)
        state.setNotes(moduleID: "testFile:2:1", notes: "保留的备注")
        try store.save(state)
        let loaded = try store.load()
        XCTAssertEqual(loaded.progress["testFile:2:1"]?.notes, "保留的备注")
        XCTAssertEqual(loaded.progress["testFile:2:1"]?.platforms["ios"]?.status, .done)
        XCTAssertNotNil(loaded.lastCompleteSnapshots["testFile"])
        let corrupt = Data("{broken JSON".utf8)
        try corrupt.write(to: store.fileURL)
        XCTAssertThrowsError(try store.load())
        XCTAssertEqual(try Data(contentsOf: store.fileURL), corrupt)
    }

    func testAllActiveStatesReviewContentRenameMoveAndRemovalWithoutLosingWork() throws {
        let original = try rest(children: [section(children: [leaf("3:1")])], secondPage: [])
        let revisions = [
            try rest(version: "2", children: [section(children: [leaf("3:1", characters: "修改正文")])], secondPage: []),
            try rest(version: "2", children: [section(name: "修改名称", children: [leaf("3:1")])], secondPage: []),
            try rest(version: "2", children: [], secondPage: [section(children: [leaf("3:1")])]),
            try rest(version: "2", children: [], secondPage: [])
        ]
        let id = "testFile:2:1"
        for status in [WorkStatus.inProgress, .blocked, .done] {
            for revision in revisions {
                var state = WorkspaceState()
                try state.apply(snapshot: original)
                state.setStatus(moduleID: id, platform: .general, status: status)
                state.setNotes(moduleID: id, notes: "实现边界与待办")
                state.setPlatformTags(moduleID: id, tags: ["android", "ios"])
                state.toggleStar(moduleID: id)
                state.progress[id]?.platforms["web"] = PlatformProgress(status: .notStarted)
                let before = try XCTUnwrap(state.progress[id]?.platforms["general"])

                // Incomplete responses cannot remove nodes or trigger design review.
                try state.apply(snapshot: rest(version: nil, children: []))
                XCTAssertEqual(state.progress[id]?.platforms["general"]?.needsReview, false)
                XCTAssertTrue(state.changes.isEmpty)
                try state.apply(snapshot: revision)

                let after = try XCTUnwrap(state.progress[id]?.platforms["general"])
                XCTAssertEqual(after.status, status)
                XCTAssertTrue(after.needsReview, "\(status) 必须感知内容、改名、跨页与删除")
                XCTAssertEqual(after.baselineHash, before.baselineHash)
                XCTAssertEqual(after.baselineVersion, before.baselineVersion)
                XCTAssertEqual(after.reviewedHash, before.reviewedHash)
                XCTAssertEqual(state.progress[id]?.notes, "实现边界与待办")
                XCTAssertEqual(state.progress[id]?.platformTags, ["android", "ios"])
                XCTAssertEqual(state.progress[id]?.starred, true)
                XCTAssertEqual(state.progress[id]?.platforms["web"]?.needsReview, true, "设计更新与开发状态独立，未开始的平台也需要复核")
                XCTAssertEqual(state.changes.count, 1)
                let eventID = state.changes.first?.id
                try state.apply(snapshot: revision)
                XCTAssertEqual(state.changes.count, 1, "重复快照不应新增通知事件")
                XCTAssertEqual(state.changes.first?.id, eventID)
                XCTAssertEqual(state.progress[id]?.platforms["general"]?.needsReview, true)
            }
        }
    }

    func testReviewPersistsThroughReorderingStatusChangesRestartAndExplicitAcknowledgment() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("figma-review-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(directory: directory)
        let id = "testFile:2:1"
        var state = WorkspaceState()
        try state.apply(snapshot: rest(children: [section(children: [leaf("3:1")])]))
        state.setStatus(moduleID: id, platform: .general, status: .done)
        let completedHash = try XCTUnwrap(state.progress[id]?.platforms["general"]?.baselineHash)
        let revised = try rest(version: "2", children: [section(children: [leaf("3:1", characters: "修订内容")])])
        try state.apply(snapshot: revised)

        var board = BoardLayout(orders: ["done": [id, "anotherModule"]])
        board.move(id: id, toStatus: .done, beforeID: nil)
        state.setStatus(moduleID: id, platform: .general, status: .done)
        XCTAssertEqual(state.progress[id]?.platforms["general"]?.needsReview, true, "同状态操作不能视作完成当前版本")
        XCTAssertEqual(state.progress[id]?.platforms["general"]?.baselineHash, completedHash)
        for nextStatus in [WorkStatus.inProgress, .blocked, .notStarted, .inProgress] {
            state.setStatus(moduleID: id, platform: .general, status: nextStatus)
            XCTAssertEqual(state.progress[id]?.platforms["general"]?.needsReview, true, "更改状态不能代替显式复核")
        }
        state.setNotes(moduleID: id, notes: "重启后保留")
        state.setPlatformTags(moduleID: id, tags: ["web"])
        try store.save(state)
        state = try store.load()
        XCTAssertEqual(state.progress[id]?.platforms["general"]?.needsReview, true)
        XCTAssertEqual(state.progress[id]?.platforms["general"]?.baselineHash, completedHash)
        XCTAssertEqual(state.progress[id]?.notes, "重启后保留")
        XCTAssertEqual(state.progress[id]?.platformTags, ["web"])

        state.acknowledge(moduleID: id, platform: .general, needsWork: true)
        XCTAssertEqual(state.progress[id]?.platforms["general"]?.status, .inProgress)
        XCTAssertEqual(state.progress[id]?.platforms["general"]?.needsReview, false)
        XCTAssertEqual(state.progress[id]?.platforms["general"]?.baselineHash, completedHash)
        try store.save(state)
        state = try store.load()
        try state.apply(snapshot: revised)
        try state.apply(snapshot: rest(version: "3", children: [section(children: [leaf("3:1", characters: "修订内容")])]))
        XCTAssertEqual(state.progress[id]?.platforms["general"]?.needsReview, false, "复核后同内容换版本也不重复提醒")
        XCTAssertEqual(state.changes.count, 1)

        let newer = try rest(version: "4", children: [section(children: [leaf("3:1", characters: "第二次修订")])])
        try state.apply(snapshot: newer)
        XCTAssertEqual(state.progress[id]?.platforms["general"]?.needsReview, true)
        state.setStatus(moduleID: id, platform: .general, status: .done)
        XCTAssertEqual(state.progress[id]?.platforms["general"]?.needsReview, false, "完成当前版本是明确的清除动作")
        XCTAssertEqual(state.progress[id]?.platforms["general"]?.baselineVersion, "4")
        XCTAssertNotEqual(state.progress[id]?.platforms["general"]?.baselineHash, completedHash)
        try state.apply(snapshot: newer)
        XCTAssertEqual(state.progress[id]?.platforms["general"]?.needsReview, false)
    }

    func testLegacyActiveProgressWithoutHashesUsesCompleteBaselineAndReviewsLaterMoves() throws {
        for status in [WorkStatus.inProgress, .blocked] {
            var state = WorkspaceState()
            try state.apply(snapshot: inventory())
            let id = "testFile:2:1"
            let legacy = Data("{\"platforms\":{\"general\":{\"status\":\"\(status.rawValue)\",\"needsReview\":false}},\"notes\":\"旧记录\",\"starred\":false}".utf8)
            state.progress[id] = try JSONDecoder().decode(ModuleProgress.self, from: legacy)
            try state.apply(snapshot: rest(children: [section(children: [leaf("3:1")])], secondPage: []))
            XCTAssertTrue(state.changes.isEmpty)
            XCTAssertEqual(state.progress[id]?.platforms["general"]?.needsReview, false, "首次完整树只建立比较基线")
            XCTAssertNil(state.progress[id]?.platforms["general"]?.baselineHash)
            XCTAssertNil(state.progress[id]?.platforms["general"]?.reviewedHash)
            state = try JSONDecoder().decode(WorkspaceState.self, from: JSONEncoder().encode(state))

            let changed = try rest(version: "2", children: [section(children: [leaf("3:1", characters: "更改")])], secondPage: [])
            try state.apply(snapshot: changed)
            XCTAssertEqual(state.progress[id]?.platforms["general"]?.needsReview, true)
            XCTAssertEqual(state.progress[id]?.platforms["general"]?.status, status)
            state.acknowledge(moduleID: id, platform: .general, needsWork: false)
            XCTAssertNil(state.progress[id]?.platforms["general"]?.baselineHash, "复核进行中的工作不能制造完成记录")
            try state.apply(snapshot: changed)
            XCTAssertEqual(state.progress[id]?.platforms["general"]?.needsReview, false)

            let moved = try rest(version: "3", children: [], secondPage: [section(children: [leaf("3:1", characters: "更改")])])
            try state.apply(snapshot: moved)
            XCTAssertEqual(state.progress[id]?.platforms["general"]?.needsReview, true)
            XCTAssertEqual(state.changes.last?.beforeHash, state.changes.last?.afterHash)
            state.acknowledge(moduleID: id, platform: .general, needsWork: false)
            try state.apply(snapshot: moved)
            XCTAssertEqual(state.progress[id]?.platforms["general"]?.needsReview, false, "移动复核不能只依赖内容指纹")
            XCTAssertEqual(state.progress[id]?.notes, "旧记录")
        }
    }

    func testRemovedSourceCanBeReviewedWithoutRepeatedWarningsAndReappearanceIsNewChange() throws {
        var state = WorkspaceState()
        let id = "testFile:2:1"
        try state.apply(snapshot: rest(children: [section(children: [])]))
        state.setStatus(moduleID: id, platform: .general, status: .done)
        let baseline = state.progress[id]?.platforms["general"]?.baselineHash
        let removed = try rest(version: "2", children: [])
        try state.apply(snapshot: removed)
        XCTAssertEqual(state.progress[id]?.platforms["general"]?.needsReview, true)
        state.acknowledge(moduleID: id, platform: .general, needsWork: false)
        XCTAssertEqual(state.progress[id]?.platforms["general"]?.needsReview, false)
        XCTAssertEqual(state.progress[id]?.platforms["general"]?.status, .done)
        XCTAssertEqual(state.progress[id]?.platforms["general"]?.baselineHash, baseline)
        state = try JSONDecoder().decode(WorkspaceState.self, from: JSONEncoder().encode(state))
        try state.apply(snapshot: removed)
        try state.apply(snapshot: rest(version: "3", children: []))
        XCTAssertEqual(state.progress[id]?.platforms["general"]?.needsReview, false)
        XCTAssertEqual(state.changes.count, 1)
        try state.apply(snapshot: rest(version: "4", children: [section(children: [])]))
        XCTAssertEqual(state.progress[id]?.platforms["general"]?.needsReview, true)
        XCTAssertEqual(state.changes.last?.kind, .added)
        XCTAssertEqual(state.progress[id]?.platforms["general"]?.baselineHash, baseline)
    }

    func testSyntheticInventoryPreservesMultiplePagesHiddenAncestryAndLooseSubtrees() throws {
        let snapshot = try SyntheticFixture.inventory()
        XCTAssertFalse(snapshot.isComplete)
        XCTAssertNil(snapshot.version)
        XCTAssertEqual(snapshot.pages.map(\.id), ["100:1", "100:2", "100:3"])
        XCTAssertEqual(snapshot.nodes.count, 536)
        let modules = snapshot.records()
        XCTAssertEqual(Set(modules.filter { $0.type == "SECTION" }.map(\.nodeID)), ["200:1", "200:2", "200:3"])
        XCTAssertTrue(try XCTUnwrap(modules.first { $0.nodeID == "200:2" }).isHidden, "祖先隐藏不能遗漏内部 Section")
        XCTAssertFalse(try XCTUnwrap(modules.first { $0.nodeID == "200:3" }).isHidden)
        XCTAssertEqual(modules.filter { $0.name == "重复分区" }.count, 2, "跨页同名分区保留独立身份")
        XCTAssertEqual(snapshot.unclassifiedNodeIDs.count, 514)
        let wrapper = try XCTUnwrap(snapshot.nodes.first { $0.id == "300:3" })
        XCTAssertEqual(wrapper.children, ["300:4"])
        XCTAssertEqual(snapshot.nodes.first { $0.id == "300:4" }?.parentID, wrapper.id)
        XCTAssertEqual(snapshot.nodes.first { $0.id == "220:2" }?.type, "INSTANCE")
        XCTAssertEqual(snapshot.nodes.first { $0.id == "220:2" }?.children, ["220:3"])
    }
}
