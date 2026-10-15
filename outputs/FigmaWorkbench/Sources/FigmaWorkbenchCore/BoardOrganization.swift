import Foundation

/// User-owned board ordering. Unknown and removed source IDs stay here for a future reappearance.
public struct BoardLayout: Codable, Equatable, Sendable {
    public var orders: [String: [String]]

    public init(orders: [String: [String]] = [:]) {
        self.orders = orders
        deduplicate()
    }

    private enum CodingKeys: String, CodingKey { case orders }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        orders = try values.decodeIfPresent([String: [String]].self, forKey: .orders) ?? [:]
        deduplicate()
    }

    public func orderedIDs(for status: WorkStatus) -> [String] { orders[status.rawValue] ?? [] }

    public mutating func move(id: String, toStatus status: WorkStatus, beforeID: String? = nil) {
        guard !id.isEmpty else { return }
        deduplicate()
        if beforeID == id, orders[status.rawValue]?.contains(id) == true { return }
        for key in Array(orders.keys) { orders[key]?.removeAll { $0 == id } }
        var column = orders[status.rawValue] ?? []
        if let beforeID, let position = column.firstIndex(of: beforeID) { column.insert(id, at: position) }
        else { column.append(id) }
        orders[status.rawValue] = column
    }

    /// Reconcile known current tasks without erasing unknown/history entries or reordering unchanged cards.
    public mutating func reconcile(statusByID: [String: WorkStatus], preferredOrder: [String] = []) {
        deduplicate()
        var placement: [String: String] = [:]
        for key in orderedKeys { for id in orders[key] ?? [] { placement[id] = key } }
        var seen: Set<String> = []
        let candidates = (preferredOrder + statusByID.keys.sorted()).filter { seen.insert($0).inserted }
        for id in candidates {
            guard let status = statusByID[id], !id.isEmpty else { continue }
            if placement[id] != status.rawValue { move(id: id, toStatus: status) }
        }
    }

    private var orderedKeys: [String] {
        let known = WorkStatus.allCases.map(\.rawValue)
        return known + orders.keys.filter { !known.contains($0) }.sorted()
    }

    private mutating func deduplicate() {
        var seen: Set<String> = []
        for key in orderedKeys {
            guard let ids = orders[key] else { continue }
            orders[key] = ids.filter { !$0.isEmpty && seen.insert($0).inserted }
        }
    }
}

public extension WorkspaceState {
    /// Labels never change the shared status or migrate/delete historical per-platform progress.
    mutating func setPlatformTags(moduleID: String, tags: [String]) {
        var item = progress[moduleID] ?? ModuleProgress()
        item.platformTags = ModuleProgress.normalizedTags(tags)
        progress[moduleID] = item
    }
}
