import CryptoKit
import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class ImporterProcessingTests: XCTestCase {
    private let source = URL(string: "https://www.figma.com/design/syntheticProcessing/source")!

    private func flatFixture(leafCount: Int, duplicateLastID: Bool = false) throws -> Data {
        let leaves: [[String: Any]] = (0..<leafCount).map { index in
            ["id": duplicateLastID && index == leafCount - 1 ? "text-0" : "text-\(index)",
             "name": "合成正文", "type": "TEXT", "characters": "文字 / \(index)"]
        }
        let page: [String: Any] = ["id": "page", "name": "画布", "type": "CANVAS", "children": leaves]
        let document: [String: Any] = ["id": "document", "name": "文件", "type": "DOCUMENT", "children": [page]]
        return try JSONSerialization.data(withJSONObject: ["version": "synthetic-v1", "document": document])
    }

    private func fixture(translation: Double = 0, text: String = "合成正文 🧩", width: Double = 160) throws -> Data {
        func bounds(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> [String: Double] {
            ["x": x + translation, "y": y + translation, "width": w, "height": h]
        }
        let textNode: [String: Any] = [
            "id": "text", "type": "TEXT", "name": "正文", "characters": text,
            "absoluteBoundingBox": bounds(143, 265, width, 36),
            "absoluteRenderBounds": bounds(142, 264, width + 2, 38),
            "relativeTransform": [[1, 0, 13], [0, 1, 25]],
            "style": ["fontFamily": "Example", "fontSize": 16, "fontWeight": 500],
            "fills": [["type": "SOLID", "color": ["r": 0.15, "g": 0.2, "b": 0.3, "a": 1]]],
            "boundVariables": ["opacity": ["type": "VARIABLE_ALIAS", "id": "synthetic-variable"]],
            "visible": true, "optional": NSNull(), "literal": "{name}: a|b\n第二行"
        ]
        let vector: [String: Any] = [
            "id": "vector", "type": "VECTOR", "name": "路径", "absoluteBoundingBox": bounds(170, 290, 40, 30),
            "relativeTransform": [["unrecognized"]],
            "fillGeometry": [["windingRule": "NONZERO", "path": "M 0 0 L 40 30 Z"]]
        ]
        let frame: [String: Any] = [
            "id": "frame", "type": "FRAME", "name": "内容", "children": [textNode, vector],
            "absoluteBoundingBox": bounds(130, 240, 360, 720),
            "absoluteRenderBounds": bounds(125, 235, 370, 730),
            "relativeTransform": [[1, 0, 30], [0, 1, 40]], "clipsContent": false
        ]
        let section: [String: Any] = [
            "id": "section", "type": "SECTION", "name": "分区", "children": [frame],
            "absoluteBoundingBox": bounds(100, 200, 900, 1200),
            "absoluteRenderBounds": bounds(95, 195, 910, 1210),
            "relativeTransform": [[1, 0, 100 + translation], [0, 1, 200 + translation]],
            "unknownFutureField": ["array": [true, false], "string": "a/b"]
        ]
        let page: [String: Any] = ["id": "page", "type": "CANVAS", "name": "画布", "children": [section]]
        let document: [String: Any] = ["id": "document", "type": "DOCUMENT", "name": "文件", "children": [page]]
        return try JSONSerialization.data(withJSONObject: ["version": "synthetic-v1", "name": "合成文件", "document": document])
    }

    /// Compatibility oracle for the existing figma-rest-v1 baseline: normalize raw
    /// values first, then encode every property. Keep separate from the optimized path.
    private func legacyHashes(_ data: Data) throws -> [String: (own: String, subtree: String, properties: [String: String])] {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let document = try XCTUnwrap(object["document"] as? [String: Any])
        func canonical(_ object: Any) throws -> String {
            if let text = object as? String { return text }
            let bytes = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes])
            return try XCTUnwrap(String(data: bytes, encoding: .utf8))
        }
        func digest(_ string: String) -> String { SHA256.hash(data: Data(string.utf8)).map { String(format: "%02x", $0) }.joined() }
        var result: [String: (own: String, subtree: String, properties: [String: String])] = [:]
        func visit(_ raw: [String: Any], parent: [String: Any]?, depth: Int) throws -> String {
            let id = try XCTUnwrap(raw["id"] as? String), name = try XCTUnwrap(raw["name"] as? String)
            let type = try XCTUnwrap(raw["type"] as? String).uppercased()
            var original = raw
            for key in ["id", "name", "type", "children"] { original.removeValue(forKey: key) }
            let properties = try original.mapValues { try canonical($0) }
            var normalized = original
            for key in ["absoluteBoundingBox", "absoluteRenderBounds"] {
                if var bounds = normalized[key] as? [String: Any] {
                    if let x = bounds["x"] as? Double { bounds["x"] = depth <= 2 ? 0 : x - ((parent?["x"] as? Double) ?? 0) }
                    if let y = bounds["y"] as? Double { bounds["y"] = depth <= 2 ? 0 : y - ((parent?["y"] as? Double) ?? 0) }
                    normalized[key] = bounds
                }
            }
            if depth <= 2, var matrix = normalized["relativeTransform"] as? [[Double]], matrix.count == 2, matrix.allSatisfy({ $0.count == 3 }) {
                matrix[0][2] = 0; matrix[1][2] = 0; normalized["relativeTransform"] = matrix
            }
            let encoded = try normalized.mapValues { try canonical($0) }
            let own = digest(try canonical(["name": name, "type": type, "properties": encoded]))
            let children = raw["children"] as? [[String: Any]] ?? []
            let childHashes = try children.map { try visit($0, parent: raw["absoluteBoundingBox"] as? [String: Any], depth: depth + 1) }
            let subtree = digest(([own] + childHashes).joined(separator: "\n"))
            result[id] = (own, subtree, properties)
            return subtree
        }
        _ = try visit(document, parent: nil, depth: 0)
        return result
    }

    func testOptimizedEncodingMatchesExistingBaselineForEveryNodeAndRetainsOriginalProperties() throws {
        let data = try fixture()
        let snapshot = try Importer.importData(data, sourceURL: source)
        let legacy = try legacyHashes(data)
        XCTAssertEqual(snapshot.fingerprintFormat, "figma-rest-v1")
        XCTAssertTrue(snapshot.isComplete)
        XCTAssertEqual(snapshot.nodes.count, legacy.count)
        for node in snapshot.nodes {
            let expected = try XCTUnwrap(legacy[node.id])
            XCTAssertEqual(node.ownHash, expected.own, node.id)
            XCTAssertEqual(node.subtreeHash, expected.subtree, node.id)
            XCTAssertEqual(node.properties, expected.properties, "原始视觉和文本字段必须保留：" + node.id)
        }
    }

    func testTranslationKeepsBaselineButTextAndSizeChangesStillAffectAncestors() throws {
        let baseline = try Importer.importData(fixture(), sourceURL: source)
        let translated = try Importer.importData(fixture(translation: 1_000), sourceURL: source)
        XCTAssertEqual(baseline.nodes.map { $0.ownHash }, translated.nodes.map { $0.ownHash })
        XCTAssertEqual(baseline.nodes.map { $0.subtreeHash }, translated.nodes.map { $0.subtreeHash })
        for changed in [try fixture(text: "真实内容变化"), try fixture(width: 220)] {
            let snapshot = try Importer.importData(changed, sourceURL: source)
            XCTAssertNotEqual(snapshot.nodes.first { $0.id == "text" }?.ownHash, baseline.nodes.first { $0.id == "text" }?.ownHash)
            XCTAssertNotEqual(snapshot.nodes.first { $0.id == "section" }?.subtreeHash, baseline.nodes.first { $0.id == "section" }?.subtreeHash)
            let legacy = try legacyHashes(changed)
            for node in snapshot.nodes { XCTAssertEqual(node.subtreeHash, legacy[node.id]?.subtree, node.id) }
        }
    }

    func testDirectDataHashPreservesUnicodeAndEscapingBaseline() throws {
        let data = try fixture(text: "引号\" 反斜线\\ 路径/a/b\n\t\u{0000}\u{0008}\u{2028}\u{2029} é e\u{0301} 🧩")
        let snapshot = try Importer.importData(data, sourceURL: source)
        let legacy = try legacyHashes(data)
        for node in snapshot.nodes {
            let expected = try XCTUnwrap(legacy[node.id])
            XCTAssertEqual(node.ownHash, expected.own, node.id)
            XCTAssertEqual(node.subtreeHash, expected.subtree, node.id)
            XCTAssertEqual(node.properties, expected.properties, node.id)
        }
    }

    func testRESTProcessingProgressIsThrottledAndIncludesFinalRemainder() throws {
        for leafCount in [510, 1_025] {
            let recorder = ProcessingProgressRecorder()
            let snapshot = try Importer.importData(flatFixture(leafCount: leafCount), sourceURL: source,
                                                   progress: { recorder.append($0) })
            let count = leafCount + 2 // The document and page are source nodes too.
            var expected: [ImportProcessingProgress] = [.decoding, .encoding(processedNodes: 0)]
            for boundary in stride(from: 512, through: count, by: 512) {
                expected.append(.encoding(processedNodes: boundary))
            }
            if !count.isMultiple(of: 512) { expected.append(.encoding(processedNodes: count)) }
            expected += [.preparing(nodeCount: count), .complete(nodeCount: count)]
            XCTAssertEqual(recorder.values, expected)
            XCTAssertEqual(snapshot.nodes.count, count)
            XCTAssertTrue(snapshot.nodes.allSatisfy { !$0.ownHash.isEmpty && !$0.subtreeHash.isEmpty })
        }
    }

    func testInventoryProcessingReportsSamePhasesWithoutChangingHashes() throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "fileKey": "syntheticProcessing", "name": "合成清单", "pages": [["id": "page", "name": "画布"]],
            "nodes": [
                ["id": "page", "name": "画布", "type": "CANVAS", "page": 0, "children": [1]],
                ["id": "text", "name": "正文", "type": "TEXT", "page": 0, "parent": 0, "children": [],
                 "attributes": ["characters": "合成正文"]]
            ]
        ] as [String: Any])
        let baseline = try Importer.importData(data, sourceURL: source)
        let recorder = ProcessingProgressRecorder()
        let snapshot = try Importer.importData(data, sourceURL: source, progress: { recorder.append($0) })
        XCTAssertEqual(snapshot.nodes, baseline.nodes)
        XCTAssertEqual(recorder.values, [.decoding, .encoding(processedNodes: 0), .encoding(processedNodes: 2),
                                        .preparing(nodeCount: 2), .complete(nodeCount: 2)])
    }

    func testCancellationDuringEncodingDoesNotPublishPreparingOrComplete() async throws {
        let data = try flatFixture(leafCount: 1_025)
        let recorder = ProcessingProgressRecorder()
        let task = Task.detached { [source] in
            try Importer.importData(data, sourceURL: source, progress: { event in
                recorder.append(event)
                if event == .encoding(processedNodes: 512) { withUnsafeCurrentTask { $0?.cancel() } }
            })
        }
        switch await task.result {
        case .success: XCTFail("编码中取消后不得返回快照")
        case .failure(let error): XCTAssertTrue(error is CancellationError)
        }
        XCTAssertEqual(recorder.values, [.decoding, .encoding(processedNodes: 0), .encoding(processedNodes: 512)])
    }

    func testInvalidGraphNeverPublishesComplete() throws {
        let recorder = ProcessingProgressRecorder()
        XCTAssertThrowsError(try Importer.importData(flatFixture(leafCount: 2, duplicateLastID: true), sourceURL: source,
                                                     progress: { recorder.append($0) }))
        XCTAssertEqual(recorder.values, [.decoding, .encoding(processedNodes: 0), .encoding(processedNodes: 4),
                                        .preparing(nodeCount: 4)])
    }

    func testCancelledImportStopsBeforeParsingAndDoesNotReturnASnapshot() async throws {
        let validREST = try fixture()
        let invalidJSON = Data("not JSON".utf8)
        for data in [validREST, invalidJSON] {
            let task = Task.detached { [source] in
                withUnsafeCurrentTask { $0?.cancel() }
                return try Importer.importData(data, sourceURL: source)
            }
            switch await task.result {
            case .success: XCTFail("取消后不应返回可提交的快照")
            case .failure(let error): XCTAssertTrue(error is CancellationError, "取消应优先于解析错误：\(error)")
            }
        }
    }

    func testCancelledPrepareDoesNotStartHashMutationAndCancelledApplyPreservesWorkspace() async throws {
        let snapshot = try Importer.importData(fixture(), sourceURL: source)
        let result = await Task.detached { () -> (Bool, Bool) in
            var pending = snapshot
            for index in pending.nodes.indices { pending.nodes[index].ownHash = ""; pending.nodes[index].subtreeHash = "" }
            var workspace = WorkspaceState()
            withUnsafeCurrentTask { $0?.cancel() }
            var prepareCancelled = false, applyCancelled = false
            do { try Importer.prepare(&pending) }
            catch is CancellationError { prepareCancelled = pending.nodes.allSatisfy { $0.ownHash.isEmpty && $0.subtreeHash.isEmpty } }
            catch {}
            do { try workspace.apply(snapshot: snapshot) }
            catch is CancellationError { applyCancelled = workspace.snapshots.isEmpty && workspace.changes.isEmpty && workspace.progress.isEmpty }
            catch {}
            return (prepareCancelled, applyCancelled)
        }.value
        XCTAssertTrue(result.0, "已取消的 prepare 不能开始填入哈希")
        XCTAssertTrue(result.1, "取消必须传播到 apply，不能发布新工作台状态")
    }
}

/// The callback is Sendable even though these synchronous tests normally collect on one thread.
private final class ProcessingProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [ImportProcessingProgress] = []

    func append(_ event: ImportProcessingProgress) {
        lock.lock(); defer { lock.unlock() }
        events.append(event)
    }

    var values: [ImportProcessingProgress] {
        lock.lock(); defer { lock.unlock() }
        return events
    }
}
