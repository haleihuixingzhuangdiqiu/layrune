import Foundation

/// Export scope follows source containment, independently of current browsing filters.
/// Overlapping explicit members become one source subtree, never duplicate bundles.
public struct AIExportScope: Sendable {
    public let roots: [SectionGroup]
    public let sections: [SectionGroup]
    public let missingSectionIDs: [String]
    public let nodeIDsByFile: [String: Set<String>]
    public let missingNodeIDsByFile: [String: [String]]
    public let incompleteFileKeys: [String]

    public init(sectionIDs: [String], snapshots: [String: FileSnapshot]) throws {
        let groups = snapshots.keys.sorted().flatMap { SectionCatalog(snapshot: snapshots[$0]!).groups }
        let byID = Dictionary(groups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        let requested = sectionIDs.filter { seen.insert($0).inserted }
        missingSectionIDs = requested.filter { byID[$0] == nil }
        let selected = Set(requested)
        roots = try requested.compactMap { id in
            try Task.checkCancellation()
            guard let group = byID[id] else { return nil }
            var cursor = group.parentSectionID, visited: Set<String> = [id]
            while let parent = cursor {
                guard visited.insert(parent).inserted else { throw AIContextExportError.invalidTree }
                if selected.contains(parent) { return nil }
                cursor = byID[parent]?.parentSectionID
            }
            return group
        }
        var nodes: [String: Set<String>] = [:]
        var missing: [String: Set<String>] = [:]
        for root in roots {
            try Task.checkCancellation()
            let key = root.module.fileKey
            let index = Dictionary(snapshots[key]!.nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var pending = [root.module.nodeID]
            while let id = pending.popLast() {
                try Task.checkCancellation()
                guard nodes[key, default: []].insert(id).inserted else { continue }
                if index[id] == nil { missing[key, default: []].insert(id) }
                pending.append(contentsOf: index[id]?.children ?? [])
            }
        }
        nodeIDsByFile = nodes
        missingNodeIDsByFile = missing.mapValues { $0.sorted() }
        incompleteFileKeys = nodes.keys.filter { snapshots[$0]?.isCompleteForScope != true }.sorted()
        sections = groups.filter { nodes[$0.module.fileKey]?.contains($0.module.nodeID) == true }
    }

    public func screenshotIDs(fileKey: String) -> [String] {
        let related = sections.filter { $0.module.fileKey == fileKey }
        return Array(Set(related.flatMap { [$0.module.nodeID] + $0.screens.map(\.id) + $0.annotations.map(\.id) + $0.looseNodes.filter { $0.type != "TEXT" }.map(\.id) })).sorted()
    }
}
