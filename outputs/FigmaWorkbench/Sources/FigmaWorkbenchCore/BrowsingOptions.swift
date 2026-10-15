import Foundation

public enum SourceVisibilityFilter: String, CaseIterable, Identifiable, Sendable {
    case all, visible, hidden
    public var id: String { rawValue }
    public var title: String {
        switch self { case .all: return L10n.tr("全部（含隐藏）", "All (including source-hidden)"); case .visible: return L10n.tr("仅可见", "Visible only"); case .hidden: return L10n.tr("仅隐藏", "Source-hidden only") }
    }
}

public enum SectionSort: String, CaseIterable, Identifiable, Sendable {
    case visual, manual, original, name, recentChanges, status
    public var id: String { rawValue }
    public var title: String {
        switch self { case .visual: return L10n.tr("视觉顺序（左→右，上→下）", "Visual order (left to right, top to bottom)"); case .manual: return L10n.tr("手动排序", "Manual order"); case .original: return L10n.tr("图层顺序", "Layer order"); case .name: return L10n.tr("名称 A–Z", "Name A–Z"); case .recentChanges: return L10n.tr("最近设计变更", "Latest design changes"); case .status: return L10n.tr("开发状态", "Development status") }
    }
}

public enum SectionUserEditFilter: String, CaseIterable, Identifiable, Sendable {
    case all, edited, unedited
    public var id: String { rawValue }
    public var title: String {
        switch self { case .all: return L10n.tr("全部", "All"); case .edited: return L10n.tr("已自定义", "Customized"); case .unedited: return L10n.tr("未自定义", "Not customized") }
    }
    public var help: String { L10n.tr("按本地标题、资料摘要、开发备注或平台标签筛选；不含状态、关注和排序。", "Filter local titles, summaries, development notes or platform tags; status, stars and ordering do not count.") }
    public func includes(_ progress: ModuleProgress, pendingNotes: String? = nil) -> Bool {
        let texts = [progress.localTitle, progress.materialSummary, pendingNotes ?? progress.notes]
        let edited = texts.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } || !progress.platformTags.isEmpty
        return self == .all || (self == .edited ? edited : !edited)
    }
}

public enum ScreenTypeFilter: String, CaseIterable, Identifiable, Sendable {
    case all, frame, component, componentSet
    public var id: String { rawValue }
    public var title: String {
        switch self { case .all: return L10n.tr("全部类型", "All types"); case .frame: return L10n.tr("画板 Frame", "Frame"); case .component: return L10n.tr("组件 Component", "Component"); case .componentSet: return L10n.tr("组件集合", "Component set") }
    }
    var nodeType: String? {
        switch self { case .all: return nil; case .frame: return "FRAME"; case .component: return "COMPONENT"; case .componentSet: return "COMPONENT_SET" }
    }
}

public enum PreviewAvailabilityFilter: String, CaseIterable, Identifiable, Sendable {
    case all, available, missing
    public var id: String { rawValue }
    public var title: String {
        switch self { case .all: return L10n.tr("全部预览", "All previews"); case .available: return L10n.tr("已缓存预览", "Cached previews"); case .missing: return L10n.tr("未缓存预览", "Uncached previews") }
    }
}

public enum ScreenSort: String, CaseIterable, Identifiable, Sendable {
    case visual, original, name, widthDescending, heightDescending
    public var id: String { rawValue }
    public var title: String {
        switch self { case .visual: return L10n.tr("视觉顺序（左→右，上→下）", "Visual order (left to right, top to bottom)"); case .original: return L10n.tr("图层顺序", "Layer order"); case .name: return L10n.tr("名称 A–Z", "Name A–Z"); case .widthDescending: return L10n.tr("宽度从大到小", "Width, largest first"); case .heightDescending: return L10n.tr("高度从大到小", "Height, largest first") }
    }
}

/// Browsing only: these operations neither create tasks nor modify source nodes.
public enum SourceBrowser {
    public static func screens(_ items: [SourceNode], query: String, type: ScreenTypeFilter,
                               visibility: SourceVisibilityFilter, preview: PreviewAvailabilityFilter,
                               availablePreviewIDs: Set<String>, hiddenIDs: Set<String>, sort: ScreenSort) -> [SourceNode] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // Build rows before filtering. Hiding a row's anchor must not regroup the remaining
        // screens and reverse their order when search/type/visibility/cache filters change.
        let ordered = sort == .visual ? VisualOrder.sorted(items) : items
        let filtered = ordered.enumerated().filter { _, node in
            let hidden = node.isHidden || hiddenIDs.contains(node.id)
            guard term.isEmpty || node.name.localizedCaseInsensitiveContains(term) || node.id.localizedCaseInsensitiveContains(term) else { return false }
            guard type.nodeType == nil || node.type == type.nodeType else { return false }
            guard visibility == .all || (visibility == .hidden ? hidden : !hidden) else { return false }
            guard preview == .all || (preview == .available ? availablePreviewIDs.contains(node.id) : !availablePreviewIDs.contains(node.id)) else { return false }
            return true
        }
        if sort == .visual || sort == .original { return filtered.map(\.element) }
        if sort == .widthDescending || sort == .heightDescending {
            let axis = sort == .widthDescending ? "width" : "height"
            // Decoding bounds inside the comparator repeats JSON work O(n log n) times.
            // Decorate once, preserving input offsets for equal/missing dimensions.
            var decorated: [(offset: Int, node: SourceNode, size: Double)] = []
            decorated.reserveCapacity(filtered.count)
            for item in filtered {
                let size = dimension(item.element, axis: axis) ?? -Double.infinity
                decorated.append((offset: item.offset, node: item.element, size: size))
            }
            decorated.sort { first, second in
                first.size == second.size ? first.offset < second.offset : first.size > second.size
            }
            return decorated.map { $0.node }
        }
        return filtered.sorted { lhs, rhs in
            switch sort {
            case .visual, .original: return lhs.offset < rhs.offset
            case .name:
                let order = lhs.element.name.localizedStandardCompare(rhs.element.name)
                return order == .orderedSame ? lhs.offset < rhs.offset : order == .orderedAscending
            case .widthDescending, .heightDescending: return lhs.offset < rhs.offset
            }
        }.map(\.element)
    }

    public static func dimension(_ node: SourceNode, axis: String) -> Double? {
        guard axis == "width" || axis == "height" else { return nil }
        if let raw = node.properties[axis], let value = Double(decodedText(raw)), value.isFinite, value >= 0 { return value }
        if let raw = node.properties["absoluteBoundingBox"], let data = raw.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let value = object[axis] as? Double, value.isFinite, value >= 0 { return value }
        return nil
    }

    /// Display actual acquired text inside a description instance, in original child order.
    /// Do not use node names as a replacement for missing body text.
    public static func descriptionText(node: SourceNode, lookup: (String) -> SourceNode?) -> String {
        var pending = [node]
        var seen: Set<String> = []
        var paragraphs: [String] = []
        while let current = pending.popLast(), seen.count < 100_000 {
            guard seen.insert(current.id).inserted else { continue }
            if let raw = current.properties["characters"] ?? current.properties["text"] {
                let text = decodedText(raw)
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { paragraphs.append(text) }
            }
            pending.append(contentsOf: current.children.reversed().compactMap(lookup))
        }
        return paragraphs.joined(separator: "\n\n")
    }

    private static func decodedText(_ raw: String) -> String {
        guard let data = raw.data(using: .utf8), let decoded = try? JSONDecoder().decode(String.self, from: data) else { return raw }
        return decoded
    }
}
