import Foundation

public enum DevPlatform: String, Codable, CaseIterable, Identifiable, Sendable {
    case general, android, ios, web, macos
    public var id: String { rawValue }
    /// Platform labels are filters. `general` is the single development status, not a platform tag.
    public static var tagCases: [DevPlatform] { [.android, .ios, .web, .macos] }
    public var title: String {
        switch self { case .general: return L10n.tr("整体", "Overall"); case .android: return "Android"; case .ios: return "iOS"; case .web: return "Web"; case .macos: return "macOS" }
    }
}

public enum WorkStatus: String, Codable, CaseIterable, Identifiable, Sendable {
    case notStarted, planned, inProgress, blocked, done
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .notStarted: return L10n.tr("未开始", "Not started")
        case .planned: return L10n.tr("待排期", "Awaiting schedule")
        case .inProgress: return L10n.tr("进行中", "In progress")
        case .blocked: return L10n.tr("受阻", "Blocked")
        case .done: return L10n.tr("已完成", "Done")
        }
    }
}

public struct SourcePage: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}

public struct SourceNode: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var type: String
    public var pageID: String
    public var parentID: String?
    public var children: [String]
    /// Original metadata attributes, or canonical JSON for each REST property.
    public var properties: [String: String]
    public var ownHash: String
    public var subtreeHash: String

    public init(id: String, name: String, type: String, pageID: String, parentID: String? = nil,
                children: [String] = [], properties: [String: String] = [:], ownHash: String = "", subtreeHash: String = "") {
        self.id = id; self.name = name; self.type = type.uppercased(); self.pageID = pageID
        self.parentID = parentID; self.children = children; self.properties = properties
        self.ownHash = ownHash; self.subtreeHash = subtreeHash
    }

    public var isHidden: Bool {
        properties["hidden"] == "true" || properties["visible"] == "false" || properties["ancestorHidden"] == "true"
    }
}

public struct FileSnapshot: Codable, Identifiable, Equatable, Sendable {
    public var id: String { fileKey }
    public var fileKey: String
    public var name: String
    public var version: String?
    public var capturedAt: Date
    public var pages: [SourcePage]
    public var nodes: [SourceNode]
    public var isComplete: Bool
    public var focusScope: FileFocusScope
    /// Complete for the explicitly selected subscription, not necessarily the whole file.
    public var isCompleteForScope: Bool
    public var origin: String
    public var sourceURL: URL?
    public var coverageNotes: [String]
    /// Separate formats prevent a metadata-only import looking like a visual design change.
    public var fingerprintFormat: String

    public init(fileKey: String, name: String, version: String? = nil, capturedAt: Date = Date(),
                pages: [SourcePage], nodes: [SourceNode], isComplete: Bool, origin: String,
                sourceURL: URL? = nil, coverageNotes: [String] = [], fingerprintFormat: String = "figma-rest-v1",
                focusScope: FileFocusScope = .all, isCompleteForScope: Bool? = nil) {
        self.fileKey = fileKey; self.name = name; self.version = version; self.capturedAt = capturedAt
        self.pages = pages; self.nodes = nodes; self.isComplete = isComplete; self.origin = origin
        self.sourceURL = sourceURL; self.coverageNotes = coverageNotes; self.fingerprintFormat = fingerprintFormat
        self.focusScope = focusScope
        self.isCompleteForScope = isCompleteForScope ?? isComplete
        if !focusScope.isAll { self.isComplete = false }
    }

    private enum CodingKeys: String, CodingKey {
        case fileKey, name, version, capturedAt, pages, nodes, isComplete, origin, sourceURL, coverageNotes, fingerprintFormat
        case focusScope, isCompleteForScope
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        fileKey = try values.decode(String.self, forKey: .fileKey)
        name = try values.decode(String.self, forKey: .name)
        version = try values.decodeIfPresent(String.self, forKey: .version)
        capturedAt = try values.decode(Date.self, forKey: .capturedAt)
        pages = try values.decode([SourcePage].self, forKey: .pages)
        nodes = try values.decode([SourceNode].self, forKey: .nodes)
        isComplete = try values.decode(Bool.self, forKey: .isComplete)
        origin = try values.decode(String.self, forKey: .origin)
        sourceURL = try values.decodeIfPresent(URL.self, forKey: .sourceURL)
        coverageNotes = try values.decode([String].self, forKey: .coverageNotes)
        fingerprintFormat = try values.decode(String.self, forKey: .fingerprintFormat)
        focusScope = try values.decodeIfPresent(FileFocusScope.self, forKey: .focusScope) ?? .all
        isCompleteForScope = try values.decodeIfPresent(Bool.self, forKey: .isCompleteForScope) ?? isComplete
    }

    public var unclassifiedNodeIDs: [String] { records(includeUnclassified: true).filter { !$0.isCandidate }.map(\.nodeID) }

    public func records(includeUnclassified: Bool = false) -> [ModuleRecord] {
        let byID = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let pageNames = Dictionary(pages.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let pageIDs = Set(pages.map(\.id))
        let candidateTypes: Set<String> = ["FRAME", "INSTANCE", "COMPONENT", "COMPONENT_SET", "SYMBOL", "GROUP"]
        // Cache ancestry once. Sorting all modules never recursively scans all source nodes.
        var pathCache: [String: [String]] = [:]
        var hiddenCache: [String: Bool] = [:]
        func ancestry(_ node: SourceNode) -> ([String], Bool) {
            if let path = pathCache[node.id] { return (path, hiddenCache[node.id] ?? node.isHidden) }
            var chain: [SourceNode] = []
            var cursor: SourceNode? = node
            var visited: Set<String> = []
            while let n = cursor, pathCache[n.id] == nil, visited.insert(n.id).inserted {
                chain.append(n)
                cursor = n.parentID.flatMap { byID[$0] }
            }
            var path = cursor.flatMap { pathCache[$0.id] } ?? []
            var hidden = cursor.flatMap { hiddenCache[$0.id] } ?? false
            for n in chain.reversed() {
                if n.type != "DOCUMENT" { path.append(n.name) }
                hidden = hidden || n.isHidden
                pathCache[n.id] = path; hiddenCache[n.id] = hidden
            }
            return (pathCache[node.id] ?? [node.name], hiddenCache[node.id] ?? node.isHidden)
        }
        var descendantCounts: [String: Int] = [:]
        // The importer emits preorder. Also handle callers supplying arbitrary node order.
        var pending = nodes.filter { $0.children.isEmpty }.map(\.id)
        var outstanding = Dictionary(nodes.map { ($0.id, $0.children.count) }, uniquingKeysWith: { first, _ in first })
        for n in nodes { descendantCounts[n.id] = 0 }
        var cursor = 0
        while cursor < pending.count {
            let id = pending[cursor]; cursor += 1
            guard let n = byID[id], let parent = n.parentID, byID[parent] != nil else { continue }
            descendantCounts[parent, default: 0] += 1 + (descendantCounts[id] ?? 0)
            outstanding[parent, default: 0] -= 1
            if outstanding[parent] == 0 { pending.append(parent) }
        }
        return nodes.compactMap { node in
            guard node.type != "CANVAS", node.type != "DOCUMENT" else { return nil }
            let isTopLevel = node.parentID.map { pageIDs.contains($0) } ?? false
            let candidate = node.type == "SECTION" || (isTopLevel && candidateTypes.contains(node.type))
            guard candidate || (includeUnclassified && isTopLevel) else { return nil }
            let (path, hidden) = ancestry(node)
            let hash = Importer.digest([fingerprintFormat, node.subtreeHash, hidden ? "hidden" : "visible"].joined(separator: "\n"))
            var components = URLComponents(string: "https://www.figma.com/design/\(fileKey)")!
            components.queryItems = [URLQueryItem(name: "node-id", value: node.id.replacingOccurrences(of: ":", with: "-"))]
            return ModuleRecord(id: "\(fileKey):\(node.id)", fileKey: fileKey, nodeID: node.id, name: node.name,
                                pageID: node.pageID, pageName: pageNames[node.pageID] ?? node.pageID,
                                type: node.type, path: path.joined(separator: " / "), contentHash: hash,
                                descendantCount: descendantCounts[node.id] ?? 0, isHidden: hidden,
                                sourceURL: components.url!, isCandidate: candidate)
        }
    }
}

public struct ModuleRecord: Identifiable, Equatable, Sendable {
    public var id: String
    public var fileKey: String
    public var nodeID: String
    public var name: String
    public var pageID: String
    public var pageName: String
    public var type: String
    public var path: String
    public var contentHash: String
    public var descendantCount: Int
    public var isHidden: Bool
    public var sourceURL: URL
    public var isCandidate: Bool
    public init(id: String, fileKey: String, nodeID: String, name: String, pageID: String, pageName: String,
                type: String, path: String, contentHash: String, descendantCount: Int, isHidden: Bool,
                sourceURL: URL, isCandidate: Bool = true) {
        self.id = id; self.fileKey = fileKey; self.nodeID = nodeID; self.name = name; self.pageID = pageID
        self.pageName = pageName; self.type = type; self.path = path; self.contentHash = contentHash
        self.descendantCount = descendantCount; self.isHidden = isHidden; self.sourceURL = sourceURL; self.isCandidate = isCandidate
    }
}

public struct PlatformProgress: Codable, Equatable, Sendable {
    public var status: WorkStatus
    public var baselineHash: String?
    public var needsReview: Bool
    public var baselineFingerprintFormat: String?
    public var baselineVersion: String?
    public var reviewedHash: String?
    public var reviewedFingerprintFormat: String?
    public init(status: WorkStatus = .notStarted, baselineHash: String? = nil, needsReview: Bool = false,
                baselineFingerprintFormat: String? = nil, baselineVersion: String? = nil,
                reviewedHash: String? = nil, reviewedFingerprintFormat: String? = nil) {
        self.status = status; self.baselineHash = baselineHash; self.needsReview = needsReview
        self.baselineFingerprintFormat = baselineFingerprintFormat; self.baselineVersion = baselineVersion
        self.reviewedHash = reviewedHash; self.reviewedFingerprintFormat = reviewedFingerprintFormat
    }
}

public struct ModuleProgress: Codable, Equatable, Sendable {
    public var platforms: [String: PlatformProgress]
    public var notes: String
    public var starred: Bool
    public var platformTags: [String]
    /// Developer-owned metadata; never overwrites Figma source nodes.
    public var localTitle: String
    public var materialSummary: String
    public init(platforms: [String: PlatformProgress] = [:], notes: String = "", starred: Bool = false, platformTags: [String] = [], localTitle: String = "", materialSummary: String = "") {
        self.platforms = platforms; self.notes = notes; self.starred = starred
        self.platformTags = Self.normalizedTags(platformTags)
        self.localTitle = localTitle; self.materialSummary = materialSummary
    }

    private enum CodingKeys: String, CodingKey { case platforms, notes, starred, platformTags, localTitle, materialSummary }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        platforms = try values.decodeIfPresent([String: PlatformProgress].self, forKey: .platforms) ?? [:]
        notes = try values.decodeIfPresent(String.self, forKey: .notes) ?? ""
        starred = try values.decodeIfPresent(Bool.self, forKey: .starred) ?? false
        localTitle = try values.decodeIfPresent(String.self, forKey: .localTitle) ?? ""
        materialSummary = try values.decodeIfPresent(String.self, forKey: .materialSummary) ?? ""
        platformTags = Self.normalizedTags(try values.decodeIfPresent([String].self, forKey: .platformTags) ?? [])
    }

    static func normalizedTags(_ input: [String]) -> [String] {
        var seen: Set<String> = []
        return input.compactMap { item in
            let tag = item.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !tag.isEmpty, tag != DevPlatform.general.rawValue, seen.insert(tag).inserted else { return nil }
            return tag
        }
    }
}

public enum ChangeKind: String, Codable, Sendable {
    case added, modified, removed
    public var title: String { switch self { case .added: return L10n.tr("新增", "Added"); case .modified: return L10n.tr("修改", "Modified"); case .removed: return L10n.tr("移除", "Removed") } }
}

public struct DesignChange: Codable, Identifiable, Sendable {
    public var id: String
    public var fileKey: String
    public var nodeID: String
    public var moduleName: String
    public var kind: ChangeKind
    public var date: Date
    public var summary: String
    public var beforeHash: String?
    public var afterHash: String?
    public init(id: String = UUID().uuidString, fileKey: String, nodeID: String, moduleName: String,
                kind: ChangeKind, date: Date = Date(), summary: String, beforeHash: String? = nil, afterHash: String? = nil) {
        self.id = id; self.fileKey = fileKey; self.nodeID = nodeID; self.moduleName = moduleName
        self.kind = kind; self.date = date; self.summary = summary; self.beforeHash = beforeHash; self.afterHash = afterHash
    }
}

public enum WorkbenchCoreError: LocalizedError {
    case invalidImport(String)
    case invalidWorkspace(String)
    public var errorDescription: String? {
        switch self { case .invalidImport(let detail): return L10n.tr("无法导入设计：\(detail)", "Could not import the design: \(detail)"); case .invalidWorkspace(let detail): return L10n.tr("无法读取工作区：\(detail)。原文件已保留。", "Could not read the workspace: \(detail). The original file was preserved.") }
    }
}
