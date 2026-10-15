import Foundation
import XCTest
@testable import FigmaWorkbench

final class AIReviewFixtureGateTests: XCTestCase {
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("layrune-fixture-gate-tests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }
    override func tearDownWithError() throws {
        if let root { try FileManager.default.removeItem(at: root) }
    }
    func testFreshExplicitTemporaryWorkspaceEnablesFixture() throws {
        let directory = try makeDirectory("layrune-ai-review-" + UUID().uuidString)
        XCTAssertEqual(resolve(arguments(directory)), directory.resolvingSymlinksInPath().standardizedFileURL)
    }
    func testNormalOrPartlySpecifiedLaunchCannotEnableFixture() throws {
        let directory = try makeDirectory("layrune-ai-review-" + UUID().uuidString)
        XCTAssertNil(resolve(["Layrune"]))
        for missing in ["--ai-review-fixture", "--offline-test"] {
            XCTAssertNil(resolve(arguments(directory).filter { $0 != missing }))
        }
        XCTAssertNil(resolve(["Layrune", "--ai-review-fixture", "--offline-test"]))
    }
    func testRepeatedAndTruncatedArgumentsFailClosed() throws {
        let directory = try makeDirectory("layrune-ai-review-" + UUID().uuidString)
        for duplicate in ["--ai-review-fixture", "--offline-test", "--workspace"] {
            XCTAssertNil(resolve(arguments(directory) + [duplicate]))
        }
        XCTAssertNil(resolve(["Layrune", "--ai-review-fixture", "--offline-test", "--workspace"]))
    }
    func testRelativeWorkspaceIsRejected() {
        XCTAssertNil(resolve(["Layrune", "--ai-review-fixture", "--offline-test", "--workspace", "layrune-ai-review-relative"]))
    }
    func testExistingWorkspaceContentIsNeverUsedAsFixture() throws {
        let directory = try makeDirectory("layrune-ai-review-" + UUID().uuidString)
        try Data("existing project".utf8).write(to: directory.appendingPathComponent("workspace.json"))
        XCTAssertNil(resolve(arguments(directory)))
        XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent("workspace.json"), encoding: .utf8), "existing project")
    }
    func testNamingAndNonexistentDirectoryAreRejected() throws {
        for name in ["real-project", "layrune-ai-review-", "layrune-ai-review-question?"] {
            XCTAssertNil(resolve(arguments(try makeDirectory(name))))
        }
        XCTAssertNil(resolve(arguments(root.appendingPathComponent("layrune-ai-review-missing"))))
    }
    func testOnlyDirectChildrenOfActualTemporaryRootAreAllowed() throws {
        let nested = try makeDirectory("nested")
        let directory = nested.appendingPathComponent("layrune-ai-review-nested", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        XCTAssertNil(resolve(arguments(directory)))
        let sibling = root.appendingPathComponent("..", isDirectory: true).appendingPathComponent("layrune-ai-review-outside", isDirectory: true)
        XCTAssertNil(resolve(arguments(sibling)))
    }
    func testDirectorySymlinkIsRejectedEvenWhenTargetIsEmptyAndInsideTemporaryRoot() throws {
        let actual = try makeDirectory("layrune-ai-review-actual")
        let link = root.appendingPathComponent("layrune-ai-review-link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: actual)
        XCTAssertNil(resolve(arguments(link)))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: actual.path).isEmpty)
    }
    func testSymlinkToApplicationSupportLikeLocationIsRejected() throws {
        let support = try makeDirectory("Application Support")
        let actual = support.appendingPathComponent("layrune-ai-review-data", isDirectory: true)
        try FileManager.default.createDirectory(at: actual, withIntermediateDirectories: false)
        let link = root.appendingPathComponent("layrune-ai-review-link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: actual)
        XCTAssertNil(resolve(arguments(link)))
    }
    func testParentTraversalCannotEscapeTemporaryRoot() throws {
        let nested = try makeDirectory("child")
        let directory = try makeDirectory("layrune-ai-review-normalized")
        let normalized = nested.appendingPathComponent("..", isDirectory: true).appendingPathComponent(directory.lastPathComponent, isDirectory: true)
        XCTAssertEqual(resolve(arguments(normalized)), directory.resolvingSymlinksInPath().standardizedFileURL)
        let escaped = root.appendingPathComponent("..", isDirectory: true).appendingPathComponent("Application Support", isDirectory: true).appendingPathComponent("layrune-ai-review-real", isDirectory: true)
        XCTAssertNil(resolve(arguments(escaped)))
    }
    private func makeDirectory(_ name: String) throws -> URL {
        let directory = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }
    private func arguments(_ directory: URL) -> [String] {
        ["Layrune", "--ai-review-fixture", "--offline-test", "--workspace", directory.path]
    }
    private func resolve(_ arguments: [String]) -> URL? {
        AIReviewFixtureGate.workspace(arguments: arguments, temporaryRoots: [root])
    }
}
