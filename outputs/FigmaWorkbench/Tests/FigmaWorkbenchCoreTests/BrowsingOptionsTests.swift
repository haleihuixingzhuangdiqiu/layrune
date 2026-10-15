import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class BrowsingOptionsTests: XCTestCase {
    private func node(_ id: String, name: String = "合成来源", type: String = "FRAME",
                      parent: String? = nil, children: [String] = [], properties: [String: String] = [:]) -> SourceNode {
        SourceNode(id: id, name: name, type: type, pageID: "100:1", parentID: parent,
                   children: children, properties: properties)
    }

    private func browse(_ items: [SourceNode], query: String = "", type: ScreenTypeFilter = .all,
                        visibility: SourceVisibilityFilter = .all, preview: PreviewAvailabilityFilter = .all,
                        available: Set<String> = [], hidden: Set<String> = [], sort: ScreenSort = .original) -> [SourceNode] {
        SourceBrowser.screens(items, query: query, type: type, visibility: visibility, preview: preview,
                              availablePreviewIDs: available, hiddenIDs: hidden, sort: sort)
    }

    func testQueryTypeVisibilityAndPreviewFiltersCombineWithoutChangingSources() {
        let items = [
            node("20:1", name: "Panel Alpha"),
            node("20:2", name: "Panel Alpha", properties: ["visible": "false"]),
            node("20:3", name: "Panel Alpha"),
            node("20:4", name: "Panel Alpha", type: "COMPONENT"),
            node("20:5", name: "Panel Alpha"),
            node("20:6", name: "Panel Beta", type: "COMPONENT_SET"),
            node("20:7", name: "Other")
        ]
        let available: Set<String> = ["20:1", "20:2", "20:3", "20:4", "20:7"]
        let inheritedHidden: Set<String> = ["20:3"]
        XCTAssertEqual(browse(items, query: "  pANEL \n", type: .frame, visibility: .visible,
                              preview: .available, available: available, hidden: inheritedHidden).map(\.id), ["20:1"])
        XCTAssertEqual(browse(items, query: "Panel", type: .frame, visibility: .hidden,
                              preview: .available, available: available, hidden: inheritedHidden).map(\.id), ["20:2", "20:3"])
        XCTAssertEqual(browse(items, query: "Panel", type: .frame, visibility: .visible,
                              preview: .missing, available: available, hidden: inheritedHidden).map(\.id), ["20:5"])
        XCTAssertEqual(browse(items, query: "Panel", type: .component, visibility: .visible,
                              preview: .available, available: available).map(\.id), ["20:4"])
        XCTAssertEqual(browse(items, type: .componentSet, preview: .missing, available: available).map(\.id), ["20:6"])
        XCTAssertEqual(browse(items, query: " 20:5 ").map(\.id), ["20:5"], "可按节点 ID 定位来源")
        XCTAssertTrue(browse(items, query: "does not exist").isEmpty)
        XCTAssertEqual(browse(items), items, "默认包含隐藏和未缓存内容，保留原稿顺序及全部属性")
    }

    func testOriginalOrderAndEqualNameOrderAreStable() {
        let items = [node("30:1", name: "Item 10"), node("30:2", name: "Same"),
                     node("30:3", name: "Item 2"), node("30:4", name: "Same")]
        XCTAssertEqual(browse(items).map(\.id), ["30:1", "30:2", "30:3", "30:4"])
        XCTAssertEqual(browse(items, sort: .name).map(\.id), ["30:3", "30:1", "30:2", "30:4"])
        XCTAssertEqual(browse(items, query: "Same", sort: .name).map(\.id), ["30:2", "30:4"])
        XCTAssertEqual(browse(items, query: "Item").map(\.id), ["30:1", "30:3"], "筛选不改变保留下来的原稿顺序")
    }

    func testDimensionsReadMetadataAndRESTBoundsAndKeepMissingLast() {
        let missing = node("40:1", properties: ["width": "unknown", "absoluteBoundingBox": "invalid JSON"])
        let metadata = node("40:2", properties: ["width": "\"240\"", "height": "480"])
        let rest = node("40:3", properties: ["absoluteBoundingBox": #"{"x":12,"y":24,"width":640,"height":100}"#])
        let tied = node("40:4", properties: ["width": "240", "height": "700"])
        let zero = node("40:5", properties: ["width": "0", "height": "0"])
        let items = [missing, metadata, rest, tied, zero]
        XCTAssertEqual(SourceBrowser.dimension(metadata, axis: "width"), 240)
        XCTAssertEqual(SourceBrowser.dimension(metadata, axis: "height"), 480)
        XCTAssertEqual(SourceBrowser.dimension(rest, axis: "width"), 640)
        XCTAssertEqual(SourceBrowser.dimension(rest, axis: "height"), 100)
        XCTAssertEqual(SourceBrowser.dimension(zero, axis: "width"), 0)
        XCTAssertNil(SourceBrowser.dimension(missing, axis: "width"))
        XCTAssertNil(SourceBrowser.dimension(rest, axis: "x"))
        XCTAssertEqual(browse(items, sort: .widthDescending).map(\.id), ["40:3", "40:2", "40:4", "40:5", "40:1"])
        XCTAssertEqual(browse(items, sort: .heightDescending).map(\.id), ["40:4", "40:2", "40:3", "40:5", "40:1"])

        let fallback = node("40:6", properties: ["width": "-1", "height": "nan", "absoluteBoundingBox": #"{"width":80,"height":90}"#])
        XCTAssertEqual(SourceBrowser.dimension(fallback, axis: "width"), 80)
        XCTAssertEqual(SourceBrowser.dimension(fallback, axis: "height"), 90)
        for raw in ["-1", "nan", "inf", "\"not a number\""] {
            XCTAssertNil(SourceBrowser.dimension(node("40:7", properties: ["width": raw]), axis: "width"))
        }
    }

    func testVisibilityIncludesDirectAndSuppliedAncestorHiddenSources() {
        let items = [
            node("50:1", properties: ["hidden": "true"]),
            node("50:2", properties: ["visible": "false"]),
            node("50:3", properties: ["ancestorHidden": "true"]),
            node("50:4", properties: ["visible": "true"]),
            node("50:5", properties: ["visible": "true"])
        ]
        let ancestorHiddenIDs: Set<String> = ["50:4", "absent-source"]
        XCTAssertEqual(browse(items, visibility: .hidden, hidden: ancestorHiddenIDs).map(\.id), ["50:1", "50:2", "50:3", "50:4"])
        XCTAssertEqual(browse(items, visibility: .visible, hidden: ancestorHiddenIDs).map(\.id), ["50:5"])
        XCTAssertEqual(browse(items, hidden: ancestorHiddenIDs), items)
    }

    func testDimensionSortDecoratesOccurrencesAndPreservesTiesAfterFiltering() {
        let items = [
            node("duplicate", name: "Keep small", properties: ["absoluteBoundingBox": #"{"width":20,"height":90}"#]),
            node("duplicate", name: "Keep large", properties: ["absoluteBoundingBox": #"{"width":80,"height":90}"#]),
            node("skip", name: "Filtered", properties: ["width": "999"]),
            node("tie", name: "Keep tie", properties: ["width": "80", "height": "90"]),
            node("missing", name: "Keep missing")
        ]
        XCTAssertEqual(browse(items, query: "Keep", sort: .widthDescending).map(\.name),
                       ["Keep large", "Keep tie", "Keep small", "Keep missing"])
        XCTAssertEqual(browse(items, query: "Keep", sort: .heightDescending).map(\.name),
                       ["Keep small", "Keep large", "Keep tie", "Keep missing"])
    }

    func testDescriptionCollectsAcquiredTextThroughGroupsInChildOrderAndDecodesJSON() throws {
        let decodedParagraph = "第二段\n保留换行与\"引号\""
        let encodedParagraph = String(decoding: try JSONEncoder().encode(decodedParagraph), as: UTF8.self)
        let root = node("60:1", name: "名字不是说明正文", type: "INSTANCE", children: ["60:2", "60:6", "60:7"])
        // Deliberately store the lookup out of tree order: child order must win.
        let nodes = [
            node("60:7", name: "末段来源", type: "TEXT", properties: ["text": "\"第三段\""]),
            node("60:5", type: "TEXT", properties: ["characters": encodedParagraph]),
            node("60:4", type: "GROUP", children: ["missing", "60:5"]),
            node("60:3", name: "首段来源", type: "TEXT", properties: ["characters": "第一段"]),
            node("60:2", type: "GROUP", children: ["60:3", "60:4"]),
            node("60:6", name: "不可猜测的缺失正文", type: "TEXT"), root
        ]
        let lookup = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        XCTAssertEqual(SourceBrowser.descriptionText(node: root, lookup: { lookup[$0] }), "第一段\n\n\(decodedParagraph)\n\n第三段")
        XCTAssertEqual(SourceBrowser.descriptionText(node: nodes[3], lookup: { lookup[$0] }), "第一段")
    }

    func testDescriptionDoesNotInventMissingBodyAndStopsCyclesAndDuplicateLinks() {
        let empty = node("70:1", name: "这个名称不能被当成正文", type: "INSTANCE", children: ["missing", "70:2"])
        let whitespace = node("70:2", name: "也不是正文", type: "TEXT", properties: ["characters": " \n\t"])
        XCTAssertEqual(SourceBrowser.descriptionText(node: empty, lookup: { $0 == whitespace.id ? whitespace : nil }), "")
        let root = node("71:1", type: "INSTANCE", children: ["71:2", "71:3"])
        let group = node("71:2", type: "GROUP", children: ["71:3", "71:1", "missing"])
        let text = node("71:3", type: "TEXT", children: ["71:2"], properties: ["characters": "只读取一次"])
        let lookup = Dictionary(uniqueKeysWithValues: [root, group, text].map { ($0.id, $0) })
        XCTAssertEqual(SourceBrowser.descriptionText(node: root, lookup: { lookup[$0] }), "只读取一次")
    }
}
