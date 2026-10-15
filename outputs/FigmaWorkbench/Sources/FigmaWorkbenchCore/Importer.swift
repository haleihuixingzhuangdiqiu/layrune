import Foundation
import CryptoKit
import CoreFoundation

/// Local processing only. Counts are observed while encoding, never estimated from page metadata.
public enum ImportProcessingProgress: Equatable, Sendable {
    case decoding
    case encoding(processedNodes: Int)
    case preparing(nodeCount: Int)
    case complete(nodeCount: Int)
}

public enum Importer {
    private static let canonicalOptions: JSONSerialization.WritingOptions = [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes]

    public static func importData(_ data: Data, sourceURL: URL? = nil,
                                  progress: (@Sendable (ImportProcessingProgress) -> Void)? = nil) throws -> FileSnapshot {
        try Task.checkCancellation()
        progress?(.decoding)
        try Task.checkCancellation()
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw WorkbenchCoreError.invalidImport(L10n.tr("需要 JSON 对象", "A JSON object is required"))
        }
        try Task.checkCancellation()
        if object["document"] != nil { return try importREST(object, sourceURL: sourceURL, progress: progress) }
        if object["nodes"] != nil && object["pages"] != nil { return try importInventory(object, sourceURL: sourceURL, progress: progress) }
        throw WorkbenchCoreError.invalidImport(L10n.tr("不支持的文件格式；请选择 Figma 文件 JSON 或图序结构清单", "Unsupported format. Select Figma file JSON or a structure inventory"))
    }

    static func digest(_ text: String) -> String {
        digest(Data(text.utf8))
    }

    private static func digest(_ data: Data) -> String {
        let alphabet = Array("0123456789abcdef".utf8)
        var output: [UInt8] = []
        output.reserveCapacity(64)
        for byte in SHA256.hash(data: data) {
            output.append(alphabet[Int(byte >> 4)])
            output.append(alphabet[Int(byte & 15)])
        }
        return String(decoding: output, as: UTF8.self)
    }

    private static func canonical(_ object: Any) throws -> String {
        if let string = object as? String { return string }
        // Drain Foundation's intermediate objects here, before visiting any child nodes.
        return try autoreleasepool {
            let data = try JSONSerialization.data(withJSONObject: object, options: canonicalOptions)
            guard let text = String(data: data, encoding: .utf8) else { throw WorkbenchCoreError.invalidImport(L10n.tr("JSON 编码失败", "JSON encoding failed")) }
            return text
        }
    }

    private static func encodedProperties(_ object: [String: Any]) throws -> [String: String] {
        var properties: [String: String] = [:]
        properties.reserveCapacity(object.count)
        for (offset, pair) in object.enumerated() {
            try checkCancellation(at: offset)
            properties[pair.key] = try canonical(pair.value)
        }
        return properties
    }

    private static func hashProperties(name: String, type: String, properties: [String: String]) throws -> String {
        try Task.checkCancellation()
        // JSON encoding distinguishes property boundaries and literal strings containing separators.
        let object: [String: Any] = ["name": name, "type": type.uppercased(), "properties": properties]
        // Same canonical UTF-8 bytes as before, without a Data -> String -> Data round trip.
        let result = try autoreleasepool {
            digest(try JSONSerialization.data(withJSONObject: object, options: canonicalOptions))
        }
        try Task.checkCancellation()
        return result
    }

    @inline(__always)
    private static func checkCancellation(at offset: Int) throws {
        if (offset & 255) == 0 { try Task.checkCancellation() }
    }

    private static func fileKey(from url: URL?) throws -> String? {
        guard let url else { return nil }
        guard url.scheme?.lowercased() == "https", ["figma.com", "www.figma.com"].contains(url.host?.lowercased() ?? ""),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else {
            throw WorkbenchCoreError.invalidImport(L10n.tr("来源链接必须是 Figma 官方 HTTPS 文件链接", "The source must be an official Figma HTTPS file link"))
        }
        let parts = url.path.split(separator: "/").map(String.init)
        guard parts.count >= 2, ["design", "file"].contains(parts[0]), validFileKey(parts[1]) else {
            throw WorkbenchCoreError.invalidImport(L10n.tr("来源链接缺少有效的文件标识", "The source URL has no valid file ID"))
        }
        return parts[1]
    }

    private static func validFileKey(_ key: String) -> Bool {
        !key.isEmpty && key.count <= 256 && key.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-" }
    }

    private static func requiredString(_ value: Any?, field: String) throws -> String {
        guard let string = value as? String, !string.isEmpty else { throw WorkbenchCoreError.invalidImport(L10n.tr("缺少 \(field)", "Missing \(field)")) }
        return string
    }

    private static func date(_ value: Any?) -> Date? {
        guard let value = value as? String else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }

    private static func importInventory(_ object: [String: Any], sourceURL: URL?,
                                        progress: (@Sendable (ImportProcessingProgress) -> Void)?) throws -> FileSnapshot {
        let key = try requiredString(object["fileKey"], field: "fileKey")
        guard validFileKey(key) else { throw WorkbenchCoreError.invalidImport(L10n.tr("文件标识无效", "Invalid file ID")) }
        if let sourceKey = try fileKey(from: sourceURL), sourceKey != key {
            throw WorkbenchCoreError.invalidImport(L10n.tr("来源链接与清单的文件标识不一致", "The source URL and inventory file IDs differ"))
        }
        guard let rawPages = object["pages"] as? [[String: Any]], let rawNodes = object["nodes"] as? [[String: Any]] else {
            throw WorkbenchCoreError.invalidImport(L10n.tr("页面或节点清单格式错误", "Invalid page or node inventory format"))
        }
        let pages = try rawPages.enumerated().map { offset, raw in
            try checkCancellation(at: offset)
            return SourcePage(id: try requiredString(raw["id"], field: "page.id"), name: raw["name"] as? String ?? "未命名页面")
        }
        let ids = try rawNodes.enumerated().map { offset, raw in
            try checkCancellation(at: offset)
            return try requiredString(raw["id"], field: "node.id")
        }
        func index(_ value: Any?, field: String) throws -> Int {
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue == Double(number.intValue) else {
                throw WorkbenchCoreError.invalidImport(L10n.tr("\(field) 不是有效的数组索引", "\(field) is not a valid array index"))
            }
            return number.intValue
        }
        var nodes: [SourceNode] = []
        nodes.reserveCapacity(rawNodes.count)
        progress?(.encoding(processedNodes: 0))
        for (offset, raw) in rawNodes.enumerated() {
            try checkCancellation(at: offset)
            let pageIndex = try index(raw["page"], field: "node.page")
            guard pages.indices.contains(pageIndex) else { throw WorkbenchCoreError.invalidImport(L10n.tr("节点的页面引用越界", "A node references a page outside the array")) }
            var parentID: String?
            if let rawParent = raw["parent"], !(rawParent is NSNull) {
                let parent = try index(rawParent, field: "node.parent")
                guard ids.indices.contains(parent) else { throw WorkbenchCoreError.invalidImport(L10n.tr("父节点引用越界", "Parent node reference is outside the array")) }
                parentID = ids[parent]
            }
            guard let rawChildren = raw["children"] as? [Any] else { throw WorkbenchCoreError.invalidImport(L10n.tr("节点缺少 children 数组", "A node is missing its children array")) }
            let children = try rawChildren.enumerated().map { offset, rawChild -> String in
                try checkCancellation(at: offset)
                let child = try index(rawChild, field: "node.children")
                guard ids.indices.contains(child) else { throw WorkbenchCoreError.invalidImport(L10n.tr("子节点引用越界", "Child node reference is outside the array")) }
                return ids[child]
            }
            let type = try requiredString(raw["type"], field: "node.type").uppercased()
            let name = raw["name"] as? String ?? "未命名"
            var properties = try encodedProperties(raw["attributes"] as? [String: Any] ?? [:])
            if let bounds = raw["bounds"] as? [String: Any] {
                for (k, v) in bounds { properties[k] = try canonical(v) }
            }
            if raw["ancestorHidden"] as? Bool == true { properties["ancestorHidden"] = "true" }
            var hashInput = properties
            // Canvas placement is organizational. Preserve it in properties but omit it from top-level content fingerprints.
            if parentID.map({ parent in pages.contains { $0.id == parent } }) == true || type == "CANVAS" {
                hashInput.removeValue(forKey: "x"); hashInput.removeValue(forKey: "y")
            }
            nodes.append(SourceNode(id: ids[offset], name: name, type: type, pageID: pages[pageIndex].id,
                                    parentID: parentID, children: children, properties: properties,
                                    ownHash: try hashProperties(name: name, type: type, properties: hashInput)))
            if nodes.count.isMultiple(of: 512) { progress?(.encoding(processedNodes: nodes.count)) }
        }
        if !nodes.count.isMultiple(of: 512) { progress?(.encoding(processedNodes: nodes.count)) }
        var snapshot = FileSnapshot(fileKey: key, name: object["name"] as? String ?? key,
                                    version: nil, capturedAt: date(object["generatedAt"]) ?? Date(),
                                    pages: pages, nodes: nodes, isComplete: false,
                                    origin: object["source"] as? String ?? "Figma MCP 结构清单", sourceURL: sourceURL,
                                    coverageNotes: [L10n.tr("离线元数据清单，没有固定设计版本；不能据此认定完整视觉覆盖或真实设计更新。", "This offline metadata inventory has no pinned design version. It cannot prove complete visual coverage or real design changes."), object["coverage"] as? String ?? L10n.tr("说明、组件内部内容及其他不可见信息尚待验证。", "Notes, component internals and other unseen information remain unverified.")],
                                    fingerprintFormat: "figma-mcp-metadata-v1")
        progress?(.preparing(nodeCount: snapshot.nodes.count))
        try prepare(&snapshot)
        progress?(.complete(nodeCount: snapshot.nodes.count))
        return snapshot
    }

    private static func importREST(_ object: [String: Any], sourceURL: URL?,
                                   progress: (@Sendable (ImportProcessingProgress) -> Void)?) throws -> FileSnapshot {
        guard let document = object["document"] as? [String: Any], (document["type"] as? String)?.uppercased() == "DOCUMENT",
              let rawPages = document["children"] as? [[String: Any]] else {
            throw WorkbenchCoreError.invalidImport(L10n.tr("不是完整的 Figma 文件树（缺少 DOCUMENT 或页面列表）", "Not a complete Figma file tree (DOCUMENT or page list is missing)"))
        }
        let fromURL = try fileKey(from: sourceURL)
        let key = try requiredString(fromURL ?? object["fileKey"], field: L10n.tr("来源文件链接", "Source file URL"))
        guard validFileKey(key) else { throw WorkbenchCoreError.invalidImport(L10n.tr("文件标识无效", "Invalid file ID")) }
        let pages = try rawPages.enumerated().map { offset, raw -> SourcePage in
            try checkCancellation(at: offset)
            guard (raw["type"] as? String)?.uppercased() == "CANVAS", raw["children"] is [Any] else {
                throw WorkbenchCoreError.invalidImport(L10n.tr("文件中存在无效或不完整的页面", "The file contains an invalid or incomplete page"))
            }
            return SourcePage(id: try requiredString(raw["id"], field: "page.id"), name: raw["name"] as? String ?? "未命名页面")
        }
        var nodes: [SourceNode] = []
        let containerTypes: Set<String> = ["DOCUMENT", "CANVAS", "SECTION", "FRAME", "GROUP", "COMPONENT", "COMPONENT_SET", "INSTANCE", "BOOLEAN_OPERATION"]
        var encounteredIncompleteContainer = false
        func visit(_ raw: [String: Any], parentID: String?, pageID: String, parentBounds: [String: Any]?, depth: Int) throws {
            try checkCancellation(at: nodes.count)
            guard depth < 512, nodes.count < 1_000_000 else { throw WorkbenchCoreError.invalidImport(L10n.tr("文件层级或节点数超出安全读取范围", "File depth or node count exceeds safe parsing limits")) }
            let id = try requiredString(raw["id"], field: "node.id")
            let type = try requiredString(raw["type"], field: "node.type").uppercased()
            let currentPage = type == "CANVAS" ? id : pageID
            let name = raw["name"] as? String ?? "未命名"
            let rawChildren: [[String: Any]]
            if raw["children"] != nil {
                guard let children = raw["children"] as? [[String: Any]] else { throw WorkbenchCoreError.invalidImport(L10n.tr("子节点数组格式错误", "Invalid children array format")) }
                rawChildren = children
            } else {
                rawChildren = []
                if containerTypes.contains(type) { encounteredIncompleteContainer = true }
            }
            var original = raw
            original.removeValue(forKey: "id"); original.removeValue(forKey: "name")
            original.removeValue(forKey: "type"); original.removeValue(forKey: "children")
            let properties = try encodedProperties(original)
            // Reuse the canonical strings for untouched fields. Re-encoding the entire
            // raw dictionary here was redundant and expensive for rich text/vector data.
            var normalizedProperties = properties
            // Preserve every returned visual/text/interaction field. Only normalize absolute canvas translation.
            let topLevel = depth <= 2
            for key in ["absoluteBoundingBox", "absoluteRenderBounds"] {
                if var bounds = original[key] as? [String: Any] {
                    if let x = bounds["x"] as? Double { bounds["x"] = topLevel ? 0 : x - ((parentBounds?["x"] as? Double) ?? 0) }
                    if let y = bounds["y"] as? Double { bounds["y"] = topLevel ? 0 : y - ((parentBounds?["y"] as? Double) ?? 0) }
                    normalizedProperties[key] = try canonical(bounds)
                }
            }
            if topLevel, var transform = original["relativeTransform"] as? [[Double]], transform.count == 2, transform.allSatisfy({ $0.count == 3 }) {
                transform[0][2] = 0; transform[1][2] = 0; normalizedProperties["relativeTransform"] = try canonical(transform)
            }
            let childIDs = try rawChildren.enumerated().map { offset, child in
                try checkCancellation(at: offset)
                return try requiredString(child["id"], field: "child.id")
            }
            nodes.append(SourceNode(id: id, name: name, type: type, pageID: currentPage, parentID: parentID,
                                    children: childIDs, properties: properties,
                                    ownHash: try hashProperties(name: name, type: type, properties: normalizedProperties)))
            if nodes.count.isMultiple(of: 512) { progress?(.encoding(processedNodes: nodes.count)) }
            for child in rawChildren { try visit(child, parentID: id, pageID: currentPage, parentBounds: raw["absoluteBoundingBox"] as? [String: Any], depth: depth + 1) }
        }
        progress?(.encoding(processedNodes: 0))
        try visit(document, parentID: nil, pageID: "", parentBounds: nil, depth: 0)
        if !nodes.count.isMultiple(of: 512) { progress?(.encoding(processedNodes: nodes.count)) }
        let version = (object["version"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let complete = version != nil && !encounteredIncompleteContainer
        let focusScope: FileFocusScope
        if let rawScope = object["figmanFocusScope"] {
            focusScope = try JSONDecoder().decode(FileFocusScope.self, from: JSONSerialization.data(withJSONObject: rawScope))
        } else { focusScope = .all }
        let completeForScope = complete && (focusScope.isAll || object["figmanScopeComplete"] as? Bool == true)
        var notes: [String] = []
        if version == nil { notes.append(L10n.tr("响应没有设计版本标识，无法确认一致的完整快照。", "The response has no design version ID; a consistent complete snapshot cannot be confirmed.")) }
        if encounteredIncompleteContainer { notes.append(L10n.tr("存在缺少 children 字段的容器，可能是深度受限或不完整响应；不会确认删除或生成正式更新。", "Containers are missing children fields, possibly due to depth limits or an incomplete response. Deletions will not be confirmed and official updates will not be generated.")) }
        notes.append(contentsOf: object["figmanImportWarnings"] as? [String] ?? [])
        if !focusScope.isAll { notes.append(L10n.tr("仅读取项目选定的页面与直属来源子树；范围外未读取，不能据此判断范围外设计或删除。", "Only the project’s selected pages and page-level subtrees were read. Designs or deletions outside this scope cannot be evaluated.")) }
        var snapshot = FileSnapshot(fileKey: key, name: object["name"] as? String ?? key, version: version,
                                    capturedAt: Date(), pages: pages, nodes: nodes, isComplete: complete && focusScope.isAll,
                                    origin: "Figma REST /v1/files", sourceURL: sourceURL, coverageNotes: notes,
                                    fingerprintFormat: "figma-rest-v1", focusScope: focusScope, isCompleteForScope: completeForScope)
        progress?(.preparing(nodeCount: snapshot.nodes.count))
        try prepare(&snapshot)
        progress?(.complete(nodeCount: snapshot.nodes.count))
        return snapshot
    }

    /// Validate graph integrity before any workspace mutation; compute hashes bottom-up in O(nodes + edges).
    static func prepare(_ snapshot: inout FileSnapshot) throws {
        try Task.checkCancellation()
        guard validFileKey(snapshot.fileKey) else { throw WorkbenchCoreError.invalidImport(L10n.tr("文件标识无效", "Invalid file ID")) }
        var positions: [String: Int] = [:]
        positions.reserveCapacity(snapshot.nodes.count)
        for (offset, node) in snapshot.nodes.enumerated() {
            try checkCancellation(at: offset)
            guard !node.id.isEmpty, positions.updateValue(offset, forKey: node.id) == nil else { throw WorkbenchCoreError.invalidImport(L10n.tr("出现重复或空节点 ID", "Duplicate or empty node ID")) }
        }
        let pageIDs = Set(snapshot.pages.map(\.id))
        guard pageIDs.count == snapshot.pages.count else { throw WorkbenchCoreError.invalidImport(L10n.tr("页面 ID 重复", "Duplicate page ID")) }
        for (offset, page) in snapshot.pages.enumerated() {
            try checkCancellation(at: offset)
            guard let i = positions[page.id], snapshot.nodes[i].type == "CANVAS" else { throw WorkbenchCoreError.invalidImport(L10n.tr("页面根节点缺失", "Missing page root node")) }
        }
        var declaredParents: [String: String] = [:]
        declaredParents.reserveCapacity(snapshot.nodes.count)
        for (offset, n) in snapshot.nodes.enumerated() {
            try checkCancellation(at: offset)
            for (childOffset, child) in n.children.enumerated() {
                try checkCancellation(at: childOffset)
                guard declaredParents.updateValue(n.id, forKey: child) == nil else { throw WorkbenchCoreError.invalidImport(L10n.tr("同一节点被多个位置重复引用", "A node is referenced from multiple locations")) }
            }
        }
        for i in snapshot.nodes.indices {
            try checkCancellation(at: i)
            let n = snapshot.nodes[i]
            if n.type != "DOCUMENT", !pageIDs.contains(n.pageID) { throw WorkbenchCoreError.invalidImport(L10n.tr("节点引用未知页面", "A node references an unknown page")) }
            guard Set(n.children).count == n.children.count else { throw WorkbenchCoreError.invalidImport(L10n.tr("节点重复引用同一子节点", "A node references the same child more than once")) }
            for (childOffset, child) in n.children.enumerated() {
                try checkCancellation(at: childOffset)
                guard let ci = positions[child], snapshot.nodes[ci].parentID == n.id else { throw WorkbenchCoreError.invalidImport(L10n.tr("父子节点关系不一致", "Parent and child relationships are inconsistent")) }
                if n.type != "DOCUMENT", snapshot.nodes[ci].pageID != n.pageID { throw WorkbenchCoreError.invalidImport(L10n.tr("子节点跨页面引用不一致", "A child node references another page inconsistently")) }
            }
            if let parent = n.parentID {
                guard positions[parent] != nil, declaredParents[n.id] == parent else { throw WorkbenchCoreError.invalidImport(L10n.tr("父节点缺失或未登记子节点", "A parent is missing or does not list its child")) }
            } else if n.type != "CANVAS" && n.type != "DOCUMENT" {
                throw WorkbenchCoreError.invalidImport(L10n.tr("节点脱离页面结构", "A node is disconnected from the page structure"))
            }
            if n.ownHash.isEmpty {
                snapshot.nodes[i].ownHash = try hashProperties(name: n.name, type: n.type, properties: n.properties)
            }
        }
        var remaining: [Int] = []
        var queue: [Int] = []
        remaining.reserveCapacity(snapshot.nodes.count); queue.reserveCapacity(snapshot.nodes.count)
        for (offset, node) in snapshot.nodes.enumerated() {
            try checkCancellation(at: offset)
            remaining.append(node.children.count)
            if node.children.isEmpty { queue.append(offset) }
        }
        var cursor = 0
        while cursor < queue.count {
            try checkCancellation(at: cursor)
            let i = queue[cursor]; cursor += 1
            let n = snapshot.nodes[i]
            var hashParts = [n.ownHash]
            hashParts.reserveCapacity(n.children.count + 1)
            for (childOffset, child) in n.children.enumerated() {
                try checkCancellation(at: childOffset)
                if let position = positions[child] { hashParts.append(snapshot.nodes[position].subtreeHash) }
            }
            snapshot.nodes[i].subtreeHash = digest(hashParts.joined(separator: "\n"))
            if let parent = n.parentID, let p = positions[parent] {
                remaining[p] -= 1
                if remaining[p] == 0 { queue.append(p) }
            }
        }
        try Task.checkCancellation()
        guard cursor == snapshot.nodes.count else { throw WorkbenchCoreError.invalidImport(L10n.tr("节点关系存在循环", "Node relationships contain a cycle")) }
    }
}
