import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class TutorialPresentationStoreTests: XCTestCase {
    func testFirstPresentationIsClaimedOnceAcrossStoreRecreation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TutorialPresentationStore(directory: root)
        XCTAssertTrue(try store.claimAutomaticPresentation())
        XCTAssertFalse(try store.claimAutomaticPresentation())
        XCTAssertFalse(try TutorialPresentationStore(directory: root).claimAutomaticPresentation())
    }

    func testIsolatedWorkspacesDoNotConsumeEachOthersFirstPresentationOrAlterPreferences() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let normal = root.appendingPathComponent("normal"), isolated = root.appendingPathComponent("test")
        try FileManager.default.createDirectory(at: normal, withIntermediateDirectories: true)
        let preferences = normal.appendingPathComponent("preferences.json")
        let original = Data("preserve even unreadable preferences".utf8)
        try original.write(to: preferences)
        XCTAssertTrue(try TutorialPresentationStore(directory: isolated).claimAutomaticPresentation())
        XCTAssertFalse(FileManager.default.fileExists(atPath: TutorialPresentationStore(directory: normal).markerURL.path))
        XCTAssertTrue(try TutorialPresentationStore(directory: normal).claimAutomaticPresentation())
        XCTAssertEqual(try Data(contentsOf: preferences), original)
    }

    func testExistingMarkerIsNeverReplacedAndStorageErrorsRemainVisible() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = TutorialPresentationStore(directory: root)
        let original = Data("existing marker".utf8)
        try original.write(to: store.markerURL)
        XCTAssertFalse(try store.claimAutomaticPresentation())
        XCTAssertEqual(try Data(contentsOf: store.markerURL), original)
        let blocked = root.appendingPathComponent("not-a-directory")
        try Data().write(to: blocked)
        XCTAssertThrowsError(try TutorialPresentationStore(directory: blocked).claimAutomaticPresentation())
    }
}
