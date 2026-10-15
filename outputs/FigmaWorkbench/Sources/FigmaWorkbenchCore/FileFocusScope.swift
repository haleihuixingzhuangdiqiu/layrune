import Foundation

/// A file subscription is either the whole file, whole pages, or page-direct roots.
/// Root IDs remain source identities; names never decide inclusion.
public enum FileFocusScope: Codable, Equatable, Sendable {
    case all
    case selected(pageIDs: Set<String>, rootIDs: Set<String>)

    public var isAll: Bool { if case .all = self { return true }; return false }
    public var isEmpty: Bool { !isAll && selectedPageIDs.isEmpty && selectedRootIDs.isEmpty }
    public var selectedPageIDs: Set<String> {
        if case .selected(let ids, _) = self { return ids }; return []
    }
    public var selectedRootIDs: Set<String> {
        if case .selected(_, let ids) = self { return ids }; return []
    }
}

public extension FileSnapshot {
    /// Whether this observation already holds every requested subtree. Does not
    /// turn a partial network observation into a complete one.
    func canRestrict(to requested: FileFocusScope) -> Bool {
        if requested.isAll { return focusScope.isAll }
        let available = availableFocusScope(for: requested)
        if available.isAll { return true }
        guard requested.selectedPageIDs.isSubset(of: available.selectedPageIDs) else { return false }
        let rootPages = focusRootPages()
        return requested.selectedRootIDs.allSatisfy { id in
            guard let pageID = rootPages[id] else { return false }
            return available.selectedRootIDs.contains(id) || available.selectedPageIDs.contains(pageID)
        }
    }

    /// Intersection with the coverage held by this observation; useful when
    /// trimming an older comparison baseline alongside the displayed snapshot.
    func availableFocusScope(for requested: FileFocusScope) -> FileFocusScope {
        if requested.isAll { return focusScope }
        let pageIDs = Set(pages.map(\.id))
        let rootPages = focusRootPages()
        let wholePages = requested.selectedPageIDs.intersection(focusScope.isAll ? pageIDs : focusScope.selectedPageIDs)
        var roots: Set<String> = []
        for id in requested.selectedRootIDs {
            guard let pageID = rootPages[id] else { continue }
            if focusScope.isAll || focusScope.selectedPageIDs.contains(pageID) || focusScope.selectedRootIDs.contains(id) {
                if !wholePages.contains(pageID) { roots.insert(id) }
            }
        }
        if !focusScope.isAll {
            for id in focusScope.selectedRootIDs {
                guard let pageID = rootPages[id], requested.selectedPageIDs.contains(pageID), !wholePages.contains(pageID) else { continue }
                roots.insert(id)
            }
        }
        return .selected(pageIDs: wholePages, rootIDs: roots)
    }

    private func focusRootPages() -> [String: String] {
        let pageIDs = Set(pages.map(\.id))
        var roots: [String: String] = [:]
        for node in nodes {
            if node.parentID.map({ pageIDs.contains($0) }) == true { roots[node.id] = node.pageID }
        }
        return roots
    }

    /// Produces a closed source graph. Only DOCUMENT/CANVAS ancestors survive as
    /// skeletons; no partial Section/Frame ancestor can masquerade as a task.
    func restricted(to requested: FileFocusScope) throws -> FileSnapshot {
        try Task.checkCancellation()
        guard canRestrict(to: requested) else {
            throw WorkbenchCoreError.invalidImport(L10n.tr("新增关注范围尚未读取，请先同步后再保存。", "The additional loading scope has not been read. Sync it before saving."))
        }
        if requested.isAll { return self }
        let index = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let pageIDs = Set(pages.map(\.id))
        let scope = availableFocusScope(for: requested)
        var retained: Set<String> = []
        var selectedPages = scope.selectedPageIDs
        var queue = Array(scope.selectedRootIDs)
        for id in scope.selectedRootIDs {
            guard let node = index[id], node.parentID.map({ pageIDs.contains($0) }) == true else {
                throw WorkbenchCoreError.invalidImport(L10n.tr("关注分区必须是页面直属来源。", "Selected sections must be page-level sources."))
            }
            selectedPages.insert(node.pageID)
        }
        for id in scope.selectedPageIDs {
            guard let page = index[id], page.type == "CANVAS" else {
                throw WorkbenchCoreError.invalidImport(L10n.tr("关注页面的来源结构缺失。", "The selected page’s source structure is missing."))
            }
            queue.append(contentsOf: page.children)
        }
        while let id = queue.popLast() {
            try Task.checkCancellation()
            guard retained.insert(id).inserted else { continue }
            guard let node = index[id] else { throw WorkbenchCoreError.invalidImport(L10n.tr("关注来源的子节点缺失。", "A selected source is missing child nodes.")) }
            queue.append(contentsOf: node.children)
        }
        retained.formUnion(selectedPages)
        for node in nodes where node.type == "DOCUMENT" { retained.insert(node.id) }
        var result = self
        result.pages = pages.filter { selectedPages.contains($0.id) }
        result.nodes = try nodes.compactMap { node in
            try Task.checkCancellation()
            guard retained.contains(node.id) else { return nil }
            var copy = node
            copy.children = node.children.filter { retained.contains($0) }
            return copy
        }
        result.focusScope = scope
        result.isComplete = false
        result.isCompleteForScope = isCompleteForScope && (!focusScope.isAll || isComplete)
        try Importer.prepare(&result)
        return result
    }
}

/// Tests membership using the other observation's subscription, without requiring
/// the node to have existed in that older observation (new children are detectable).
struct FocusMembership {
    let scope: FileFocusScope
    private let includedNodeIDs: Set<String>

    init(scope: FileFocusScope, nodesByID: [String: SourceNode]) throws {
        self.scope = scope
        if scope.isAll || scope.selectedRootIDs.isEmpty { includedNodeIDs = []; return }
        var included: Set<String> = []
        var queue = Array(scope.selectedRootIDs)
        while let id = queue.popLast() {
            try Task.checkCancellation()
            guard let node = nodesByID[id], included.insert(id).inserted else { continue }
            queue.append(contentsOf: node.children)
        }
        includedNodeIDs = included
    }

    func contains(_ node: SourceNode) -> Bool {
        scope.isAll || scope.selectedPageIDs.contains(node.pageID) || includedNodeIDs.contains(node.id)
    }
}
