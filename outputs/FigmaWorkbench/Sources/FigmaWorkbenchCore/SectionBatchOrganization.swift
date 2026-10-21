import Foundation

/// Local project organization; Figma hierarchy and source coordinates stay untouched.
public struct SectionOrganizationState: Codable, Equatable, Sendable {
    public var manualOrder: [String]
    public var boardLayout: BoardLayout
    public init(manualOrder: [String] = [], boardLayout: BoardLayout = BoardLayout()) {
        self.manualOrder = Self.unique(manualOrder); self.boardLayout = boardLayout
    }
    public func orderedIDs(fallback: [String]) -> [String] { Self.unique(manualOrder + fallback) }
    fileprivate static func unique(_ ids: [String]) -> [String] {
        var seen: Set<String> = []
        return ids.filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

public enum SectionBatchOperation: Sendable {
    case status(WorkStatus), starred(Bool), platformTag(String, Bool)
    case acknowledge(needsWork: Bool)
    case reorder(beforeID: String?)
    case move(WorkStatus, beforeID: String?)
}

public enum SectionBatchError: LocalizedError {
    case stale, invalidTarget
    public var errorDescription: String? {
        switch self {
        case .stale: return L10n.tr("这些分区在操作后又有变化，已停止撤销，避免覆盖新的记录。", "These sections changed after the operation. Undo stopped to protect newer records.")
        case .invalidTarget: return L10n.tr("拖放目标已不在当前列表，请重新选择位置。", "The drop target is no longer in the current list. Choose another position.")
        }
    }
}

/// Captures just the records this command owns, including whether a record existed.
/// Undo does not replace the workspace, so unrelated progress and source data survive.
public struct SectionBatchUndo: Sendable {
    fileprivate var ids: [String]
    fileprivate var before: [String: ModuleProgress]
    fileprivate var after: [String: ModuleProgress]
    fileprivate var absentBefore: Set<String>
    fileprivate var sourceHashes: [String: String]
    fileprivate var beforeOrganization: SectionOrganizationState?
    fileprivate var afterOrganization: SectionOrganizationState?
    fileprivate var organizationChanged: Bool
}

public enum SectionBatchOrganization {
    /// Stable block move: only selected items move. Hidden/filtered/unknown IDs keep
    /// their relative order, and selection order follows the displayed list.
    public static func moving(_ selected: [String], in order: [String], beforeID: String?) -> [String] {
        let ids = SectionOrganizationState.unique(selected)
        let selectedSet = Set(ids)
        let original = SectionOrganizationState.unique(order + ids)
        guard !ids.isEmpty, beforeID.map({ !selectedSet.contains($0) }) ?? true else { return original }
        var result = original.filter { !selectedSet.contains($0) }
        let offset = beforeID.flatMap { result.firstIndex(of: $0) } ?? result.endIndex
        result.insert(contentsOf: ids, at: offset)
        return result
    }

    /// `visibleIDs` is the current interaction scope, not a client-provided payload.
    /// Every ID and drop target must still exist in it when the transaction starts.
    @discardableResult
    public static func apply(_ operation: SectionBatchOperation, ids: [String], visibleIDs: [String],
                             fallbackOrder: [String], legacyBoard: BoardLayout = BoardLayout(),
                             to state: inout WorkspaceState) throws -> SectionBatchUndo? {
        let records = Dictionary(state.modules.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let requested = Set(ids)
        let selected = SectionOrganizationState.unique(visibleIDs).filter { id in
            guard requested.contains(id), records[id] != nil else { return false }
            if case .acknowledge = operation { return state.progress[id]?.platforms[DevPlatform.general.rawValue]?.needsReview == true }
            return true
        }
        guard !selected.isEmpty else { return nil }
        let selectedSet = Set(selected)
        let beforeProgress = state.progress.filter { selectedSet.contains($0.key) }
        let beforeOrganization = state.sectionOrganization
        var organization = state.sectionOrganization ?? SectionOrganizationState(boardLayout: legacyBoard)
        switch operation {
        case .acknowledge(let needsWork):
            for id in selected { state.acknowledge(moduleID: id, platform: .general, needsWork: needsWork) }
        case .status(let status):
            for id in selected { if let record = records[id] { state.setStatus(module: record, platform: .general, status: status) } }
        case .starred(let starred):
            for id in selected {
                var record = state.progress[id] ?? ModuleProgress()
                guard record.starred != starred else { continue }
                record.starred = starred; state.progress[id] = record
            }
        case .platformTag(let tag, let enabled):
            guard DevPlatform.tagCases.contains(where: { $0.rawValue == tag }) else { return nil }
            for id in selected {
                var record = state.progress[id] ?? ModuleProgress()
                guard record.platformTags.contains(tag) != enabled else { continue }
                if enabled { record.platformTags.append(tag) } else { record.platformTags.removeAll { $0 == tag } }
                record.platformTags = ModuleProgress.normalizedTags(record.platformTags)
                state.progress[id] = record
            }
        case .reorder(let beforeID):
            if let beforeID {
                guard visibleIDs.contains(beforeID), records[beforeID] != nil else { throw SectionBatchError.invalidTarget }
                if selectedSet.contains(beforeID) { return nil }
            }
            // Seed the custom layout from what the user currently sees, even if
            // the view is sorted by name/status. Keep filtered-out slots and all
            // their relative ordering; only the visible slots adopt view order.
            let storedOrder = organization.orderedIDs(fallback: fallbackOrder)
            let currentVisible = SectionOrganizationState.unique(visibleIDs).filter { records[$0] != nil }
            let visibleSet = Set(currentVisible)
            var iterator = currentVisible.makeIterator()
            var oldOrder = storedOrder.map { visibleSet.contains($0) ? (iterator.next() ?? $0) : $0 }
            while let remaining = iterator.next() { oldOrder.append(remaining) }
            let nextOrder = moving(selected, in: oldOrder, beforeID: beforeID)
            guard nextOrder != oldOrder else { return nil }
            organization.manualOrder = nextOrder; state.sectionOrganization = organization
        case .move(let status, let beforeID):
            if let beforeID {
                guard visibleIDs.contains(beforeID), records[beforeID] != nil,
                      (state.progress[beforeID]?.platforms[DevPlatform.general.rawValue]?.status ?? .notStarted) == status else { throw SectionBatchError.invalidTarget }
                if selectedSet.contains(beforeID) { return nil }
            }
            let statuses = Dictionary(records.keys.map { ($0, state.progress[$0]?.platforms[DevPlatform.general.rawValue]?.status ?? .notStarted) }, uniquingKeysWith: { a, _ in a })
            organization.boardLayout.reconcile(statusByID: statuses, preferredOrder: fallbackOrder)
            for id in selected { if let record = records[id] { state.setStatus(module: record, platform: .general, status: status) } }
            let destination = organization.boardLayout.orderedIDs(for: status)
            for key in Array(organization.boardLayout.orders.keys) {
                organization.boardLayout.orders[key]?.removeAll { selectedSet.contains($0) }
            }
            organization.boardLayout.orders[status.rawValue] = moving(selected, in: destination, beforeID: beforeID)
            state.sectionOrganization = organization
        }
        let afterProgress = state.progress.filter { selectedSet.contains($0.key) }
        guard beforeProgress != afterProgress || beforeOrganization != state.sectionOrganization else { return nil }
        return SectionBatchUndo(ids: selected, before: beforeProgress, after: afterProgress,
                                absentBefore: selectedSet.subtracting(beforeProgress.keys),
                                sourceHashes: Dictionary(selected.compactMap { id in records[id].map { (id, $0.contentHash) } }, uniquingKeysWith: { a, _ in a }),
                                beforeOrganization: beforeOrganization, afterOrganization: state.sectionOrganization,
                                organizationChanged: beforeOrganization != state.sectionOrganization)
    }

    public static func undo(_ undo: SectionBatchUndo, in state: inout WorkspaceState) throws {
        let records = Dictionary(state.modules.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for id in undo.ids {
            guard state.progress[id] == undo.after[id], records[id]?.contentHash == undo.sourceHashes[id] else { throw SectionBatchError.stale }
        }
        if undo.organizationChanged {
            guard state.sectionOrganization == undo.afterOrganization else { throw SectionBatchError.stale }
        }
        for id in undo.ids {
            if undo.absentBefore.contains(id) { state.progress.removeValue(forKey: id) }
            else { state.progress[id] = undo.before[id] }
        }
        if undo.organizationChanged { state.sectionOrganization = undo.beforeOrganization }
    }
}
