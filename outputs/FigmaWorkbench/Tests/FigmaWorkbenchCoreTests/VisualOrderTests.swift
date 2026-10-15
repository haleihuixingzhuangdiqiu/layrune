import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class VisualOrderTests: XCTestCase {
    func testSlightTopMisalignmentStillReadsLeftToRightThenNextRow() {
        let items = [
            node("bottom-right", x: 300, y: 405), node("top-right", x: 300, y: 0),
            node("bottom-left", x: 0, y: 400), node("top-left", x: 0, y: 9)
        ]
        XCTAssertEqual(VisualOrder.sorted(items).map(\.id), ["top-left", "top-right", "bottom-left", "bottom-right"])
        XCTAssertEqual(VisualOrder.sorted(items).first, items[3], "Sorting preserves all source properties")
    }

    func testVeryTallCardDoesNotAbsorbSubsequentRowsByHeightOverlap() {
        let items = [
            node("second-right", x: 300, y: 65, height: 300),
            node("tall", x: 0, y: 0, height: 10_000),
            node("later", x: 0, y: 6_000, height: 300),
            node("first-right", x: 300, y: 3, height: 300),
            node("second-left", x: 0, y: 60, height: 300)
        ]
        XCTAssertEqual(VisualOrder.sorted(items).map(\.id), ["tall", "first-right", "second-left", "second-right", "later"])
    }

    func testRowAnchorDoesNotDriftThroughNontransitiveNearNeighbours() {
        let items = [
            node("third-top", x: 0, y: 40, height: 500),
            node("second-top", x: 100, y: 20, height: 500),
            node("anchor", x: 200, y: 0, height: 500)
        ]
        // 0 and 20 align within the capped 24-point tolerance. 40 is compared with 0,
        // not with 20, so its small x cannot move it ahead of the complete first row.
        XCTAssertEqual(VisualOrder.sorted(items).map(\.id), ["second-top", "anchor", "third-top"])
    }

    func testNegativeCoordinatesSameXAndIdenticalPositionsAreStable() {
        let items = [
            node("identical-first", x: 10, y: 500), node("negative-right", x: -30, y: -100),
            node("same-x-lower", x: 20, y: 210), node("identical-second", x: 10, y: 500),
            node("negative-left", x: -100, y: -97), node("same-x-upper", x: 20, y: 200)
        ]
        XCTAssertEqual(VisualOrder.sorted(items).map(\.id), ["negative-left", "negative-right", "same-x-upper", "same-x-lower", "identical-first", "identical-second"])
    }

    func testMissingAndIllegalBoxesStayLastWithoutGuessingRelativeCoordinates() {
        let invalid: [SourceNode] = [
            node("missing", properties: [:]),
            node("negative-width", x: -100, y: -100, width: -1),
            node("negative-height", x: -100, y: -100, height: -1),
            node("boolean", properties: ["absoluteBoundingBox": #"{"x":true,"y":0,"width":100,"height":200}"#]),
            node("nonfinite", properties: ["absoluteBoundingBox": #"{"x":NaN,"y":0,"width":100,"height":200}"#]),
            node("incomplete", properties: ["absoluteBoundingBox": #"{"x":-100,"width":100,"height":200}"#]),
            node("relative-only", properties: ["x": "-1000", "y": "-1000", "width": "100", "height": "200", "relativeTransform": "[[1,0,-1000],[0,1,-1000]]"])
        ]
        let left = node("valid-left", x: 0, y: 0), right = node("valid-right", x: 300, y: 0)
        let items = [invalid[0], right] + Array(invalid.dropFirst()) + [left]
        XCTAssertEqual(VisualOrder.sorted(items).map(\.id), [left.id, right.id] + invalid.map(\.id))
        XCTAssertEqual(VisualOrder.sorted(invalid), invalid)
    }

    func testPagesUseFirstAppearanceOrderAndFallbackRemainsInsideItsPage() {
        let items = [
            node("b-missing", page: "page-b", properties: [:]),
            node("a-right", page: "page-a", x: -100, y: -10_000),
            node("b-positioned", page: "page-b", x: 900, y: 900),
            node("a-left", page: "page-a", x: -300, y: -10_000),
            node("c-missing", page: "page-c", properties: [:])
        ]
        XCTAssertEqual(VisualOrder.sorted(items).map(\.id), ["b-positioned", "b-missing", "a-left", "a-right", "c-missing"])
    }

    func testZeroSizedAndOnePointMarkersDoNotRegroupRegularScreens() {
        let regular = [node("third", x: 0, y: 40, height: 400), node("second", x: 200, y: 20, height: 400), node("first", x: 100, y: 0, height: 400)]
        let zero = node("zero", x: 300, y: 0, width: 0, height: 0)
        let point = node("point", x: -100, y: 10, width: 1, height: 1)
        let result = VisualOrder.sorted([zero, point] + regular)
        XCTAssertEqual(result.map(\.id), ["point", "first", "second", "zero", "third"])
        XCTAssertEqual(result.filter { $0.id != zero.id && $0.id != point.id }, VisualOrder.sorted(regular))
        XCTAssertEqual(VisualOrder.sorted([node("p2", x: 2, y: -10, width: 0, height: 0), node("p1", x: 1, y: -10, width: 0, height: 0)]).map(\.id), ["p1", "p2"])
    }

    func testVisualBrowseFiltersDoNotRebuildRowsAfterRemovingAnAnchor() {
        var anchor = node("anchor", x: 100, y: 0, height: 100)
        anchor.name = "Anchor"; anchor.type = "COMPONENT"; anchor.properties["visible"] = "false"
        var first = node("keep-first", x: 200, y: 8, height: 100); first.name = "Keep first"
        var second = node("keep-second", x: 0, y: 16, height: 100); second.name = "Keep second"
        let items = [second, anchor, first]
        XCTAssertEqual(VisualOrder.sorted(items).map(\.id), [anchor.id, first.id, second.id])
        // Sorting only the two filtered nodes would merge y=8/16 into one row and reverse
        // them by x. Every filter must instead return a subsequence of the complete order.
        let expected = [first.id, second.id]
        XCTAssertEqual(browse(items, query: "Keep").map(\.id), expected)
        XCTAssertEqual(browse(items, type: .frame).map(\.id), expected)
        XCTAssertEqual(browse(items, visibility: .visible).map(\.id), expected)
        XCTAssertEqual(browse(items, preview: .available, available: [first.id, second.id]).map(\.id), expected)
        XCTAssertEqual(browse(items, query: "Keep", type: .frame, visibility: .visible, preview: .available, available: [first.id, second.id]).map(\.id), expected)
        XCTAssertEqual(SourceBrowser.screens(items, query: "", type: .all, visibility: .all, preview: .all,
            availablePreviewIDs: [], hiddenIDs: [], sort: .original), items)
    }

    func testVisualChoiceIsFirstAndLayerOrderRemainsExplicit() {
        XCTAssertEqual(SectionSort.allCases.first, .visual)
        XCTAssertEqual(ScreenSort.allCases.first, .visual)
        XCTAssertEqual(SectionSort.visual.title, "视觉顺序（左→右，上→下）")
        XCTAssertEqual(ScreenSort.visual.title, "视觉顺序（左→右，上→下）")
        XCTAssertEqual(SectionSort.original.title, "图层顺序")
        XCTAssertEqual(ScreenSort.original.title, "图层顺序")
    }

    private func node(_ id: String, page: String = "page", x: Double, y: Double,
                      width: Double = 200, height: Double = 240) -> SourceNode {
        let bounds = try! JSONSerialization.data(withJSONObject: ["x": x, "y": y, "width": width, "height": height])
        return node(id, page: page, properties: ["absoluteBoundingBox": String(decoding: bounds, as: UTF8.self)])
    }

    private func node(_ id: String, page: String = "page", properties: [String: String]) -> SourceNode {
        SourceNode(id: id, name: id, type: "FRAME", pageID: page, properties: properties)
    }

    private func browse(_ items: [SourceNode], query: String = "", type: ScreenTypeFilter = .all,
                        visibility: SourceVisibilityFilter = .all, preview: PreviewAvailabilityFilter = .all,
                        available: Set<String> = []) -> [SourceNode] {
        SourceBrowser.screens(items, query: query, type: type, visibility: visibility, preview: preview,
                              availablePreviewIDs: available, hiddenIDs: [], sort: .visual)
    }
}
