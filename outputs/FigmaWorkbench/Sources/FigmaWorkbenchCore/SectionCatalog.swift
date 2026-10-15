import Foundation

/// A task is an actual Figma SECTION. Its children are presentation/source material, not additional tasks.
public struct SectionGroup: Identifiable, Sendable {
    public var id: String { module.id }
    public var module: ModuleRecord
    /// Stable module IDs (`fileKey:nodeID`) so catalogs from different files can be combined safely.
    public var parentSectionID: String?
    public var childSectionIDs: [String]
    /// The first FRAME / COMPONENT / COMPONENT_SET along each branch; GROUP wrappers are transparent.
    /// These are container candidates, not a promise that every frame is a complete product screen.
    public var screens: [SourceNode]
    public var annotations: [SourceNode]
    /// Other source roots outside screens and nested sections. Their descendants remain in the snapshot.
    public var looseNodes: [SourceNode]
    /// Number of classified supporting roots, not a task or screen count.
    public var otherNodeCount: Int { annotations.count + looseNodes.count }
    public var otherNodes: [SourceNode] { looseNodes }
    public var classificationReasons: [String: String]

    public init(module: ModuleRecord, parentSectionID: String?, childSectionIDs: [String],
                screens: [SourceNode], annotations: [SourceNode], looseNodes: [SourceNode],
                classificationReasons: [String: String] = [:]) {
        self.module = module; self.parentSectionID = parentSectionID; self.childSectionIDs = childSectionIDs
        self.screens = screens; self.annotations = annotations; self.looseNodes = looseNodes
        self.classificationReasons = classificationReasons
    }
}

public struct SectionCatalog: Sendable {
    public var groups: [SectionGroup]
    /// Page-direct sources outside a SECTION, including text, instances, primitives, and ungrouped frames.
    public var looseByPage: [String: [SourceNode]]

    public init(snapshot: FileSnapshot) {
        let index = Dictionary(snapshot.nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let sectionRecords = snapshot.records().filter { $0.type == "SECTION" }
        let sectionIDs = Set(sectionRecords.map(\.nodeID))
        var parentSection: [String: String] = [:]
        var nearestCache: [String: String] = [:]
        var knownWithoutSection: Set<String> = []

        func nearestSectionAbove(_ id: String) -> String? {
            var cursor = index[id]?.parentID
            var walked: [String] = []
            var seen: Set<String> = []
            var result: String?
            while let current = cursor, seen.insert(current).inserted {
                if sectionIDs.contains(current) { result = current; break }
                if let cached = nearestCache[current] { result = cached; break }
                if knownWithoutSection.contains(current) { break }
                walked.append(current)
                cursor = index[current]?.parentID
            }
            for item in walked {
                if let result { nearestCache[item] = result } else { knownWithoutSection.insert(item) }
            }
            return result
        }
        for record in sectionRecords {
            if let parent = nearestSectionAbove(record.nodeID) { parentSection[record.nodeID] = parent }
        }
        var childrenBySection: [String: [String]] = [:]
        for record in sectionRecords {
            if let parent = parentSection[record.nodeID] { childrenBySection[parent, default: []].append(record.nodeID) }
        }
        let screenTypes: Set<String> = ["FRAME", "COMPONENT", "COMPONENT_SET"]
        groups = sectionRecords.map { module in
            var screens: [SourceNode] = []
            var annotations: [SourceNode] = []
            var loose: [SourceNode] = []
            var reasons: [String: String] = [:]
            var queue = Array((index[module.nodeID]?.children ?? []).reversed())
            var visited: Set<String> = []
            while let id = queue.popLast() {
                guard visited.insert(id).inserted, let node = index[id], node.type != "SECTION" else { continue }
                if screenTypes.contains(node.type) {
                    screens.append(node)
                    reasons[id] = L10n.tr("Section 内首层 \(node.type) 容器；其内部图层不拆成任务", "First-level \(node.type) container in the Section; internal layers are not split into tasks")
                    continue
                }
                if node.type == "TEXT" || Self.isNamedAnnotation(node) {
                    annotations.append(node)
                    reasons[id] = node.type == "TEXT" ? L10n.tr("页面容器之外的 TEXT 来源；保留原文和位置", "TEXT outside screen containers; original text and position are preserved") : L10n.tr("按名称识别的说明或标题 INSTANCE，待按原设计核对", "A note or title INSTANCE identified by name; verify against the original design")
                    continue
                }
                loose.append(node)
                if node.type == "GROUP" {
                    reasons[id] = L10n.tr("GROUP 包装节点；已继续识别其首层容器与说明，原结构保留", "GROUP wrapper; first-level containers and notes were identified inside it while preserving the original structure")
                    queue.append(contentsOf: node.children.reversed())
                } else {
                    reasons[id] = L10n.tr("未归入页面或说明的 \(node.type) 来源；其子树保留在原始来源树", "A \(node.type) source not classified as a screen or note; its subtree remains in the original source tree")
                }
            }
            return SectionGroup(module: module, parentSectionID: parentSection[module.nodeID].map { "\(snapshot.fileKey):\($0)" },
                                childSectionIDs: (childrenBySection[module.nodeID] ?? []).map { "\(snapshot.fileKey):\($0)" }, screens: screens,
                                annotations: annotations, looseNodes: loose, classificationReasons: reasons)
        }
        looseByPage = [:]
        for page in snapshot.pages {
            looseByPage[page.id] = (index[page.id]?.children ?? []).compactMap { index[$0] }.filter { $0.type != "SECTION" }
        }
    }

    private static func isNamedAnnotation(_ node: SourceNode) -> Bool {
        guard node.type == "INSTANCE" else { return false }
        let name = node.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // "通用注释弹层" is product UI, not automatically a designer annotation.
        return name.contains("设计说明") || name == "大标题" || name == "标题" || name == "备注" ||
            name == "说明" || name == "注释" || name.hasPrefix("annotation") || name.hasPrefix("design note")
    }
}
