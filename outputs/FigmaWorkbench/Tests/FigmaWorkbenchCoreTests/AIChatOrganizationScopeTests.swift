import XCTest
@testable import FigmaWorkbenchCore

final class AIChatOrganizationScopeTests: XCTestCase {
    func testSelectingBInMainWindowKeepsConversationA() throws {
        // B is now first in the current UI; the chat's snapshot still references A.
        let result = try AIChatOrganizationScope.resolve(conversationProjectID: "project", currentProjectID: "project",
            contextItemIDs: ["section-a"], availableItemIDs: ["section-b", "section-a"])
        XCTAssertEqual(result, .items(["section-a"]))
    }

    func testProjectChangeDoesNotReuseEvenMatchingNodeIDs() {
        XCTAssertThrowsError(try AIChatOrganizationScope.resolve(conversationProjectID: "project-a", currentProjectID: "project-b",
            contextItemIDs: ["section-a"], availableItemIDs: ["section-a"])) {
            XCTAssertEqual($0 as? AIChatOrganizationScope.ScopeError, .differentProject)
        }
        XCTAssertThrowsError(try AIChatOrganizationScope.resolve(conversationProjectID: "project-a", currentProjectID: "project-b",
            contextItemIDs: [], availableItemIDs: ["section-b"])) {
            XCTAssertEqual($0 as? AIChatOrganizationScope.ScopeError, .differentProject)
        }
    }

    func testRemovedScopeRejectsWholeSetWithoutFallingBack() {
        XCTAssertThrowsError(try AIChatOrganizationScope.resolve(conversationProjectID: "project", currentProjectID: "project",
            contextItemIDs: ["section-a", "section-b"], availableItemIDs: ["section-b", "section-c"])) {
            XCTAssertEqual($0 as? AIChatOrganizationScope.ScopeError, .unavailableItems)
        }
    }

    func testGeneralConversationRequiresNewExplicitSelection() throws {
        let result = try AIChatOrganizationScope.resolve(conversationProjectID: "project", currentProjectID: "project",
            contextItemIDs: [], availableItemIDs: ["section-a", "section-b"])
        XCTAssertEqual(result, .requiresSelection)
        XCTAssertEqual(try AIChatOrganizationScope.resolve(conversationProjectID: "project", currentProjectID: "project",
            contextItemIDs: [], availableItemIDs: []), .requiresSelection)
    }

    func testUnknownProjectAndMalformedScopeFailClosed() {
        for unknown in [nil, "", "\n"] as [String?] {
            XCTAssertThrowsError(try AIChatOrganizationScope.resolve(conversationProjectID: unknown, currentProjectID: "project",
                contextItemIDs: ["section-a"], availableItemIDs: ["section-a"])) {
                XCTAssertEqual($0 as? AIChatOrganizationScope.ScopeError, .unknownConversationProject)
            }
        }
        for ids in [["section-a", "section-a"], [""], ["bad\nnode"], (0..<21).map { "section-\($0)" }] {
            XCTAssertThrowsError(try AIChatOrganizationScope.resolve(conversationProjectID: "project", currentProjectID: "project",
                contextItemIDs: ids, availableItemIDs: ids)) {
                XCTAssertEqual($0 as? AIChatOrganizationScope.ScopeError, .invalidScope)
            }
        }
    }

    func testResolvedScopePreservesConversationOrder() throws {
        XCTAssertEqual(try AIChatOrganizationScope.resolve(conversationProjectID: "project", currentProjectID: "project",
            contextItemIDs: ["section-b", "section-a"], availableItemIDs: ["section-a", "section-b", "section-c"]),
            .items(["section-b", "section-a"]))
    }
}
