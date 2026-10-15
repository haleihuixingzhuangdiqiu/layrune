import XCTest
@testable import FigmaWorkbenchCore

final class AIOrganizationEvidenceTests: XCTestCase {
    func testDeepWrapperTextAndScreenNamesSurviveDecorativeNodes() {
        var nodes = (0..<80).map { SourceNode(id: "n\($0)", name: "Wrapper", type: "INSTANCE", pageID: "p", children: ["n\($0 + 1)"]) }
        nodes.append(SourceNode(id: "n80", name: "Instruction", type: "TEXT", pageID: "p", properties: ["characters": "Show both empty states"]))
        let root = SourceNode(id: "root", name: "Empty comments", type: "FRAME", pageID: "p", children: ["n0"])
        let map = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        let result = AIOrganizationEvidence.extract(roots: [root], lookup: { map[$0] })
        XCTAssertTrue(result.text.contains("FRAME: Empty comments"))
        XCTAssertTrue(result.text.contains("Show both empty states"))
        XCTAssertEqual(result.includedTextBlocks, 1)
        XCTAssertFalse(result.truncated)
    }

    func testLimitsReportTruncationAndKeepOutputBounded() {
        let nodes = (0..<20).map { SourceNode(id: "n\($0)", name: "Text", type: "TEXT", pageID: "p", properties: ["characters": String(repeating: "界", count: 900) + String($0)]) }
        let root = SourceNode(id: "root", name: "Screen", type: "FRAME", pageID: "p", children: nodes.map(\.id))
        let map = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        let nodeBound = AIOrganizationEvidence.extract(roots: [root], maximumNodes: 5, lookup: { map[$0] })
        XCTAssertTrue(nodeBound.truncated)
        XCTAssertLessThanOrEqual(nodeBound.visitedNodes, 5)
        let charBound = AIOrganizationEvidence.extract(roots: [root], maximumCharacters: 200, lookup: { map[$0] })
        XCTAssertTrue(charBound.truncated)
        XCTAssertLessThanOrEqual(charBound.text.unicodeScalars.count, 200)
    }

    func testCyclesDuplicatesAndNestedSectionsDoNotLeakOrLoop() {
        let root = SourceNode(id: "root", name: "Screen", type: "FRAME", pageID: "p", children: ["copy1", "copy2", "nested", "root"])
        let nodes = [root,
            SourceNode(id: "copy1", name: "Text", type: "TEXT", pageID: "p", properties: ["characters": "\"One rule\""]),
            SourceNode(id: "copy2", name: "Text", type: "TEXT", pageID: "p", properties: ["characters": "One rule"]),
            SourceNode(id: "nested", name: "Other scope", type: "SECTION", pageID: "p", children: ["secret"]),
            SourceNode(id: "secret", name: "Text", type: "TEXT", pageID: "p", properties: ["characters": "Other section body"])]
        let map = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        let result = AIOrganizationEvidence.extract(roots: [root], lookup: { map[$0] })
        XCTAssertEqual(result.includedTextBlocks, 1)
        XCTAssertFalse(result.text.contains("Other section body"))
        XCTAssertEqual(result.visitedNodes, 4)
    }

    func testMissingChildrenAndUnvisitedRootsAreMarkedIncomplete() {
        let first = SourceNode(id: "first", name: "Screen", type: "FRAME", pageID: "p", children: ["missing"])
        XCTAssertTrue(AIOrganizationEvidence.extract(roots: [first], lookup: { _ in nil }).truncated)
        let second = SourceNode(id: "second", name: "Screen 2", type: "FRAME", pageID: "p")
        XCTAssertTrue(AIOrganizationEvidence.extract(roots: [second, first], maximumNodes: 1, lookup: { _ in nil }).truncated)
    }
}
