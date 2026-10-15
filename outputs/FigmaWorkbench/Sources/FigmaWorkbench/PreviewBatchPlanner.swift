import Foundation

typealias PreviewQueuedRequest = (fileKey: String, nodeID: String, scale: Double, requestID: String)

/// A render batch counts unique Figma nodes, while retaining each view's completion identity.
/// When a card and its detail are both pending, the larger render satisfies both consumers.
enum PreviewBatchPlanner {
    struct Batch {
        let scale: Double
        let requests: [(key: String, value: PreviewQueuedRequest)]
    }

    static func plan(queue: [String: PreviewQueuedRequest], fileKey: String, batchSize: Int) -> Batch? {
        let candidates = queue.filter { $0.value.fileKey == fileKey }
        guard let scale = candidates.values.map(\.scale).max() else { return nil }
        let nodeIDs = Set(candidates.values.filter { $0.scale == scale }.map(\.nodeID))
            .sorted().prefix(max(1, batchSize))
        let selectedIDs = Set(nodeIDs)
        let requests = candidates.filter { selectedIDs.contains($0.value.nodeID) && $0.value.scale <= scale }
            .sorted { $0.key < $1.key }
        return Batch(scale: scale, requests: requests)
    }
}
