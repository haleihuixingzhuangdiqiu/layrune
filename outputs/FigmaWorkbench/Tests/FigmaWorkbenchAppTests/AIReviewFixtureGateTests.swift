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
    func testUnrelatedOrAbsentEnvironmentDoesNotEnableFixture() {
        XCTAssertNil(launch(environment: [:]))
        XCTAssertNil(launch(environment: ["LAYRUNE_OTHER_TEST": "1"]))
    }
    func testCompleteEnvironmentUsesTheSameGuardedWorkspaceAndOfflineArguments() throws {
        let directory = try makeDirectory("layrune-ai-review-environment")
        let originalArguments = ["Layrune", "-NSDocumentRevisionsDebugMode", "YES"]
        let result = try XCTUnwrap(launch(arguments: originalArguments, environment: environment(directory)))
        XCTAssertEqual(result.workspace, directory.resolvingSymlinksInPath().standardizedFileURL)
        XCTAssertEqual(Array(result.arguments.prefix(originalArguments.count)), originalArguments)
        XCTAssertEqual(result.arguments.suffix(4), ["--ai-review-fixture", "--offline-test", "--workspace", directory.path])
        XCTAssertEqual(resolve(result.arguments), result.workspace)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }
    func testPartialEnvironmentCannotEnableFixture() throws {
        let directory = try makeDirectory("layrune-ai-review-partial-environment")
        XCTAssertNil(launch(environment: ["LAYRUNE_AI_REVIEW_FIXTURE": "1"]))
        XCTAssertNil(launch(environment: ["LAYRUNE_AI_REVIEW_WORKSPACE": directory.path]))
    }
    func testWrongEnvironmentModeOrRelativePathIsRejected() throws {
        let directory = try makeDirectory("layrune-ai-review-wrong-environment")
        for mode in ["", "0", "true", "1 "] {
            XCTAssertNil(launch(environment: ["LAYRUNE_AI_REVIEW_FIXTURE": mode, "LAYRUNE_AI_REVIEW_WORKSPACE": directory.path]))
        }
        XCTAssertNil(launch(environment: ["LAYRUNE_AI_REVIEW_FIXTURE": "1", "LAYRUNE_AI_REVIEW_WORKSPACE": "layrune-ai-review-relative"]))
    }
    func testEnvironmentCannotSelectRootNestedDirectoryOrExistingProject() throws {
        XCTAssertNil(launch(environment: environment(root)))
        let project = try makeDirectory("existing-project")
        XCTAssertNil(launch(environment: environment(project)))
        let nested = project.appendingPathComponent("layrune-ai-review-nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        XCTAssertNil(launch(environment: environment(nested)))
    }
    func testEnvironmentRejectsNonemptyWorkspaceAndPreservesItsContents() throws {
        let directory = try makeDirectory("layrune-ai-review-nonempty-environment")
        let existing = directory.appendingPathComponent("project.json")
        let data = Data("retain existing data".utf8)
        try data.write(to: existing)
        XCTAssertNil(launch(environment: environment(directory)))
        XCTAssertEqual(try Data(contentsOf: existing), data)
    }
    func testEnvironmentRejectsSymlinkWorkspace() throws {
        let actual = try makeDirectory("layrune-ai-review-environment-target")
        let link = root.appendingPathComponent("layrune-ai-review-environment-link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: actual)
        XCTAssertNil(launch(environment: environment(link)))
    }
    func testEnvironmentAndAnyCLIControlMustNotBeMixed() throws {
        let directory = try makeDirectory("layrune-ai-review-conflicting-environment")
        let values = environment(directory)
        for flag in ["--ai-review-fixture", "--offline-test", "--workspace"] {
            XCTAssertNil(launch(arguments: ["Layrune", flag], environment: values))
        }
        XCTAssertNil(launch(arguments: arguments(directory), environment: values))
        XCTAssertNil(launch(arguments: arguments(directory), environment: ["LAYRUNE_AI_REVIEW_FIXTURE": "1"]))
        XCTAssertNil(launch(arguments: arguments(directory), environment: ["LAYRUNE_AI_REVIEW_WORKSPACE": directory.path]))
    }
    func testLegacyCLILaunchStillResolvesWithoutFixtureEnvironment() throws {
        let directory = try makeDirectory("layrune-ai-review-legacy-cli")
        let originalArguments = arguments(directory)
        let result = try XCTUnwrap(launch(arguments: originalArguments, environment: ["UNRELATED": "1"]))
        XCTAssertEqual(result.arguments, originalArguments)
        XCTAssertEqual(result.workspace, resolve(originalArguments))
    }
    func testNormalAndOrdinaryOfflineLaunchesAreNotFixtureRequests() {
        XCTAssertEqual(classify(arguments: ["Layrune"]), .notRequested)
        XCTAssertEqual(classify(arguments: ["Layrune", "--offline-test", "--workspace", "/private/tmp/ordinary-regression"]), .notRequested)
        XCTAssertEqual(classify(arguments: ["Layrune", "--workspace", "/private/tmp/ordinary-regression"]), .notRequested)
        XCTAssertEqual(classify(arguments: ["Layrune"], environment: ["UNRELATED": "1"]), .notRequested)
    }
    func testValidCLIAndEnvironmentAreClassifiedAsAccepted() throws {
        let directory = try makeDirectory("layrune-ai-review-classified")
        let expected = try XCTUnwrap(launch(environment: environment(directory)))
        XCTAssertEqual(classify(arguments: ["Layrune"], environment: environment(directory)), .accepted(expected))
        XCTAssertEqual(classify(arguments: arguments(directory)), .accepted(expected))
    }
    func testExplicitInvalidCLIIsRejectedRatherThanNormalLaunch() throws {
        let directory = try makeDirectory("layrune-ai-review-invalid-cli")
        XCTAssertEqual(classify(arguments: ["Layrune", "--ai-review-fixture"]), .rejected)
        XCTAssertEqual(classify(arguments: arguments(directory).filter { $0 != "--offline-test" }), .rejected)
        XCTAssertEqual(classify(arguments: arguments(directory) + ["--workspace"]), .rejected)
        XCTAssertEqual(classify(arguments: ["Layrune", "--ai-review-fixture", "--offline-test", "--workspace", "/Users/example/Library/Application Support/FigmaWorkbench"]), .rejected)
    }
    func testAnyExplicitPartialOrWrongEnvironmentIsRejectedRatherThanNormalLaunch() throws {
        let directory = try makeDirectory("layrune-ai-review-invalid-environment")
        for values in [
            ["LAYRUNE_AI_REVIEW_FIXTURE": "1"],
            ["LAYRUNE_AI_REVIEW_FIXTURE": ""],
            ["LAYRUNE_AI_REVIEW_WORKSPACE": directory.path],
            ["LAYRUNE_AI_REVIEW_FIXTURE": "0", "LAYRUNE_AI_REVIEW_WORKSPACE": directory.path],
            ["LAYRUNE_AI_REVIEW_FIXTURE": "1", "LAYRUNE_AI_REVIEW_WORKSPACE": root.path]
        ] {
            XCTAssertEqual(classify(arguments: ["Layrune"], environment: values), .rejected)
        }
        XCTAssertEqual(classify(arguments: arguments(directory), environment: environment(directory)), .rejected)
    }
    func testRestartingAUsedFixtureIsRejectedAndPreservesReport() throws {
        let directory = try makeDirectory("layrune-ai-review-used-environment")
        guard case .accepted = classify(arguments: ["Layrune"], environment: environment(directory)) else {
            return XCTFail("Fresh fixture should be accepted")
        }
        let report = directory.appendingPathComponent("ai-review-fixture-report.json")
        let data = Data("{\"fixture\":\"offline-ai-review\"}".utf8)
        try data.write(to: report)
        XCTAssertEqual(classify(arguments: ["Layrune"], environment: environment(directory)), .rejected)
        XCTAssertEqual(classify(arguments: arguments(directory)), .rejected)
        XCTAssertEqual(try Data(contentsOf: report), data)
    }
    @MainActor
    func testEnvironmentArgumentsIsolateAppModelBeforeStartup() throws {
        let directory = try makeDirectory("layrune-ai-review-model-isolation")
        let result = try XCTUnwrap(launch(environment: environment(directory)))
        let model = AppModel(arguments: result.arguments)
        XCTAssertTrue(model.isTestWorkspace)
        XCTAssertEqual(model.dataRootDirectory.standardizedFileURL, directory.standardizedFileURL)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }
    private func environment(_ directory: URL) -> [String: String] {
        ["LAYRUNE_AI_REVIEW_FIXTURE": "1", "LAYRUNE_AI_REVIEW_WORKSPACE": directory.path]
    }
    private func launch(arguments: [String] = ["Layrune"], environment: [String: String]) -> AIReviewFixtureGate.Launch? {
        AIReviewFixtureGate.launch(arguments: arguments, environment: environment, temporaryRoots: [root])
    }
    private func classify(arguments: [String], environment: [String: String] = [:]) -> AIReviewFixtureGate.Disposition {
        AIReviewFixtureGate.classify(arguments: arguments, environment: environment, temporaryRoots: [root])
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
