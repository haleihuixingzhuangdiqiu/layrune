import XCTest
@testable import FigmaWorkbench

final class PreviewBatchPlannerTests: XCTestCase {
    func testSameNodeThumbnailAndDetailShareHigherScaleRenderAndKeepBothRequestIDs() throws {
        let queue = [
            "node-card": request("1", scale: 0.5, id: "card-attempt"),
            "node-detail": request("1", scale: 2, id: "detail-attempt")
        ]
        let batch = try XCTUnwrap(PreviewBatchPlanner.plan(queue: queue, fileKey: "file", batchSize: 1))
        XCTAssertEqual(batch.scale, 2)
        XCTAssertEqual(Set(batch.requests.map { $0.value.nodeID }), ["1"])
        XCTAssertEqual(Set(batch.requests.map { $0.value.requestID }), ["card-attempt", "detail-attempt"])
    }

    func testDifferentNodesAtSameScaleRemainInOneBatch() throws {
        let queue = ["one": request("1", scale: 0.5), "two": request("2", scale: 0.5)]
        let batch = try XCTUnwrap(PreviewBatchPlanner.plan(queue: queue, fileKey: "file", batchSize: 24))
        XCTAssertEqual(batch.scale, 0.5)
        XCTAssertEqual(Set(batch.requests.map { $0.value.nodeID }), ["1", "2"])
    }

    func testBatchLimitCountsNodesRatherThanCardAndDetailConsumers() throws {
        let queue = [
            "one-card": request("1", scale: 1), "one-detail": request("1", scale: 2),
            "two-card": request("2", scale: 1), "two-detail": request("2", scale: 2),
            "three-detail": request("3", scale: 2)
        ]
        let batch = try XCTUnwrap(PreviewBatchPlanner.plan(queue: queue, fileKey: "file", batchSize: 2))
        XCTAssertEqual(Set(batch.requests.map { $0.value.nodeID }), ["1", "2"])
        XCTAssertEqual(batch.requests.count, 4)
        XCTAssertFalse(batch.requests.contains { $0.key == "three-detail" })
    }

    func testSameNodeIDInAnotherFileCannotBeCombinedOrChangeScale() throws {
        let queue = [
            "local": request("1", scale: 0.5),
            "remote": request("1", scale: 2, fileKey: "other-file")
        ]
        let batch = try XCTUnwrap(PreviewBatchPlanner.plan(queue: queue, fileKey: "file", batchSize: 24))
        XCTAssertEqual(batch.scale, 0.5)
        XCTAssertEqual(batch.requests.map(\.key), ["local"])
        XCTAssertNil(PreviewBatchPlanner.plan(queue: queue, fileKey: "missing-file", batchSize: 24))
    }

    func testLowerScaleDifferentNodeIsNotUpgradedJustToFillBatch() throws {
        let queue = [
            "one-card": request("1", scale: 0.5), "one-detail": request("1", scale: 2),
            "two-card": request("2", scale: 0.5)
        ]
        let first = try XCTUnwrap(PreviewBatchPlanner.plan(queue: queue, fileKey: "file", batchSize: 24))
        XCTAssertEqual(first.scale, 2)
        XCTAssertEqual(Set(first.requests.map(\.key)), ["one-card", "one-detail"])
        let selectedKeys = Set(first.requests.map(\.key))
        let remaining = queue.filter { !selectedKeys.contains($0.key) }
        let second = try XCTUnwrap(PreviewBatchPlanner.plan(queue: remaining, fileKey: "file", batchSize: 24))
        XCTAssertEqual(second.scale, 0.5)
        XCTAssertEqual(second.requests.map(\.key), ["two-card"])
    }

    func testBatchSnapshotPreservesCompletionIdentityAfterQueueReplacement() throws {
        var queue = ["detail": request("1", scale: 2, id: "old-attempt")]
        let batch = try XCTUnwrap(PreviewBatchPlanner.plan(queue: queue, fileKey: "file", batchSize: 1))
        queue["detail"] = request("1", scale: 2, id: "new-attempt")
        for (key, item) in batch.requests where queue[key]?.requestID == item.requestID {
            queue.removeValue(forKey: key)
        }
        XCTAssertEqual(batch.requests.first?.value.requestID, "old-attempt")
        XCTAssertEqual(queue["detail"]?.requestID, "new-attempt")
    }

    private func request(_ nodeID: String, scale: Double, id: String = "attempt",
                         fileKey: String = "file") -> PreviewQueuedRequest {
        (fileKey: fileKey, nodeID: nodeID, scale: scale, requestID: id)
    }
}
