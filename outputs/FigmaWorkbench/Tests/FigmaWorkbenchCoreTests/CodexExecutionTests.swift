import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class CodexExecutionTests: XCTestCase {
    func testOpeningThreadIsNotCompletedExecution() {
        var result = CodexRunSummary()
        result.consume(Data(#"{"type":"thread.started","thread_id":"11111111-1111-1111-1111-111111111111"}"#.utf8))
        XCTAssertFalse(result.succeeded)
        result.consume(Data(#"{"type":"turn.started"}"#.utf8)); XCTAssertFalse(result.succeeded)
        result.consume(Data(#"{"type":"turn.completed"}"#.utf8)); XCTAssertTrue(result.succeeded)
        result.consume(Data(#"{"type":"turn.failed"}"#.utf8)); XCTAssertFalse(result.succeeded)
    }
    func testRateLimitIsDistinctFromAccessFailureWithoutPersistingRawMessage() {
        var result = CodexRunSummary()
        result.consume(Data(#"{"type":"turn.failed","error":{"message":"upstream 429 Too Many Requests"}}"#.utf8))
        XCTAssertEqual(result.failureReason, .rateLimited); XCTAssertTrue(result.failed)
        XCTAssertTrue(result.finalMessage.isEmpty)
    }
    func testPlanUsesStdinAndSafeSandboxWithAllPRDInstruction() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("figman-codex-test-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("Synthetic task".utf8).write(to: root.appendingPathComponent("AI-REQUEST.md"))
        let extra = "Run tests; literal $(do-not-run) and `literal`"
        let plan = try CodexExecutionPlan(executable: URL(fileURLWithPath: "/usr/bin/true"), workspace: root, exportDirectory: root, additionalPrompt: extra)
        XCTAssertTrue(plan.prompt.contains(extra)); XCTAssertTrue(plan.prompt.contains("ALL associated PRDs"))
        XCTAssertEqual(plan.arguments.last, "-"); XCTAssertFalse(plan.arguments.contains(extra))
        XCTAssertTrue(plan.arguments.contains("workspace-write"))
        XCTAssertFalse(plan.arguments.contains(where: { $0.contains("bypass") }))
        let store = CodexAssociationStore(directory: root)
        let association = CodexProjectAssociation(workspacePath: root.path, lastPrompt: extra)
        try store.save(association); XCTAssertEqual(try store.load(), association)
    }
}
