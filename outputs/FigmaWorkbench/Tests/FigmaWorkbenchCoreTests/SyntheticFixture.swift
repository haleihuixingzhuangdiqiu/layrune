import Foundation
@testable import FigmaWorkbenchCore

/// Deliberately invented metadata: no bundled design files, business labels, or real file identifiers.
enum SyntheticFixture {
    static let fileKey = "syntheticInventory"

    static func inventory() throws -> FileSnapshot {
        func node(_ id: String, _ type: String, _ name: String, page: String = "100:1",
                  parent: String? = nil, children: [String] = [], properties: [String: String] = [:]) -> SourceNode {
            SourceNode(id: id, name: name, type: type, pageID: page, parentID: parent,
                       children: children, properties: properties)
        }
        let fragments = (1...512).map { "600:\($0)" }
        var nodes = [
            node("100:1", "CANVAS", "合成画布一", children: ["200:1", "300:1", "300:3", "300:5"] + fragments),
            node("200:1", "SECTION", "重复分区", parent: "100:1", children: ["210:1", "200:2", "230:1", "230:2"], properties: ["hidden": "true"]),
            node("210:1", "FRAME", "合成页面", parent: "200:1", children: ["211:1", "211:2"]),
            node("211:1", "TEXT", "页面正文", parent: "210:1"),
            node("211:2", "FRAME", "页面内部容器", parent: "210:1", children: ["211:3"]),
            node("211:3", "TEXT", "内部正文", parent: "211:2"),
            node("200:2", "SECTION", "嵌套分区", parent: "200:1", children: ["220:1", "220:2"]),
            node("220:1", "FRAME", "嵌套页面", parent: "200:2"),
            node("220:2", "INSTANCE", "设计说明", parent: "200:2", children: ["220:3"]),
            node("220:3", "TEXT", "说明正文", parent: "220:2"),
            node("230:1", "TEXT", "容器外描述", parent: "200:1"),
            node("230:2", "GROUP", "包装组", parent: "200:1", children: ["230:3"]),
            node("230:3", "VECTOR", "连接线", parent: "230:2"),
            node("300:1", "FRAME", "未归组容器", parent: "100:1", children: ["300:2"]),
            node("300:2", "TEXT", "未归组容器正文", parent: "300:1"),
            node("300:3", "GROUP", "未归组说明包装", parent: "100:1", children: ["300:4"]),
            node("300:4", "TEXT", "边界说明", parent: "300:3"),
            node("300:5", "VECTOR", "松散图形", parent: "100:1"),
            node("100:2", "CANVAS", "合成画布二", page: "100:2", children: ["200:3", "300:6"]),
            node("200:3", "SECTION", "重复分区", page: "100:2", parent: "100:2", children: ["240:1"]),
            node("240:1", "COMPONENT_SET", "合成变体集", page: "100:2", parent: "200:3", children: ["240:2"]),
            node("240:2", "COMPONENT", "合成变体", page: "100:2", parent: "240:1"),
            node("300:6", "TEXT", "另一页的说明", page: "100:2", parent: "100:2"),
            node("100:3", "CANVAS", "空画布", page: "100:3")
        ]
        nodes += fragments.map { node($0, "TEXT", "松散材料", parent: "100:1") }
        let positions = Dictionary(uniqueKeysWithValues: nodes.enumerated().map { ($1.id, $0) })
        let pages = ["100:1", "100:2", "100:3"]
        let rawNodes: [[String: Any]] = nodes.map { source in
            ["id": source.id, "name": source.name, "type": source.type.lowercased(),
             "page": pages.firstIndex(of: source.pageID)!,
             "parent": source.parentID.map { positions[$0]! as Any } ?? NSNull(),
             "children": source.children.map { positions[$0]! },
             "attributes": source.properties, "bounds": [:]]
        }
        let object: [String: Any] = [
            "fileKey": fileKey, "name": "纯合成清单", "source": "Synthetic test metadata",
            "generatedAt": "2026-01-01T00:00:00Z",
            "pages": pages.map { ["id": $0, "name": nodes[positions[$0]!].name] },
            "nodes": rawNodes
        ]
        return try Importer.importData(JSONSerialization.data(withJSONObject: object))
    }
}
