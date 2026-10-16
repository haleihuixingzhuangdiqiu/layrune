import Foundation
import XCTest
@testable import FigmaWorkbench
import FigmaWorkbenchCore

/// Isolated local fixtures only: no Keychain, network, installed app, or user project data.
final class SyncLifecycleTests: XCTestCase {
    private var directory: URL!
    private enum Failure: Error { case syntheticFailure }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("layrune-sync-lifecycle-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }
    override func tearDownWithError() throws { if let directory { try FileManager.default.removeItem(at: directory) } }

    private static func snapshot(key: String = "file-a", version: String = "1", complete: Bool = true) -> FileSnapshot {
        FileSnapshot(fileKey: key, name: key, version: version, pages: [.init(id: "0:1", name: "Canvas")], nodes: [
            .init(id: "0:1", name: "Canvas", type: "CANVAS", pageID: "0:1", children: ["1:1"]),
            .init(id: "1:1", name: "Section " + version, type: "SECTION", pageID: "0:1", parentID: "0:1", ownHash: version)
        ], isComplete: complete, origin: "isolated lifecycle test")
    }
    private static func metadata(_ version: String?) throws -> FigmaFileMetadata {
        let object: [String: Any] = ["name": "Fixture", "version": version.map { $0 as Any } ?? NSNull()]
        return try JSONDecoder().decode(FigmaFileMetadata.self, from: JSONSerialization.data(withJSONObject: object))
    }
    private struct SettingsFixture: Encodable {
        var focusScopes: [String: FileFocusScope]
        var sourceLinks: [String]
    }
    @MainActor private func makeModel(keys: [String] = ["file-a"], complete: Bool = true,
                                     focusScopes: [String: FileFocusScope] = [:]) async throws -> AppModel {
        let projects = ProjectStore(root: directory)
        let catalog = try projects.bootstrap()
        let folder = try projects.directory(for: catalog.selectedProjectID)
        var state = WorkspaceState()
        for key in keys { try state.apply(snapshot: Self.snapshot(key: key, complete: complete)) }
        try WorkspaceStore(directory: folder).save(state)
        if !focusScopes.isEmpty {
            let fixture = SettingsFixture(focusScopes: focusScopes,
                sourceLinks: focusScopes.keys.sorted().map { "https://www.figma.com/design/\($0)/" })
            try JSONEncoder().encode(fixture).write(to: folder.appendingPathComponent("settings.json"), options: .atomic)
        }
        return await reloadModel()
    }
    @MainActor private func reloadModel() async -> AppModel {
        let model = AppModel(arguments: ["LayruneTests", "--offline-test", "--workspace", directory.path])
        await model.start()
        XCTAssertNil(model.errorMessage)
        return model
    }

    @MainActor func testOldWorkspaceHasNoInventedCheckOrSyncDates() async throws {
        let model = try await makeModel()
        XCTAssertEqual(model.syncStatusRecord, DesignSyncRecord())
        XCTAssertNil(model.activeSyncOperation)
        XCTAssertNil(model.nextAutomaticSyncAt)
        XCTAssertEqual(model.incompleteSyncFileCount, 0)
    }

    @MainActor func testMetadataCheckRecordsOnlyCheckAndPreservesDesigns() async throws {
        let model = try await makeModel()
        let before = model.state.snapshots
        await model.checkRemoteUpdates(using: { _ in try Self.metadata("2") })
        XCTAssertEqual(model.pendingRemoteUpdateCount, 1)
        XCTAssertEqual(model.syncStatusRecord.lastOperation, .checking)
        XCTAssertEqual(model.syncStatusRecord.lastOutcome, .succeeded)
        XCTAssertNotNil(model.syncStatusRecord.lastCheckedAt)
        XCTAssertNil(model.syncStatusRecord.lastSyncedAt)
        XCTAssertEqual(model.state.snapshots, before)
        let reloaded = await reloadModel()
        XCTAssertEqual(reloaded.syncStatusRecord, model.syncStatusRecord)
    }

    @MainActor func testMissingMetadataVersionIsIncompleteAndRetainsPendingEvidence() async throws {
        let model = try await makeModel()
        await model.checkRemoteUpdates(using: { _ in try Self.metadata("2") })
        let prior = model.syncStatusRecord.lastCheckedAt
        for missing in [nil, "", "   "] as [String?] {
            await model.checkRemoteUpdates(using: { _ in try Self.metadata(missing) })
            XCTAssertEqual(model.syncStatusRecord.lastOutcome, .incomplete)
            XCTAssertEqual(model.syncStatusRecord.lastCheckedAt, prior)
            XCTAssertNil(model.syncStatusRecord.lastSyncedAt)
            XCTAssertEqual(model.pendingRemoteUpdateCount, 1)
        }
    }

    @MainActor func testFailureDoesNotPublishPartOfMetadataTransaction() async throws {
        let model = try await makeModel(keys: ["file-a", "file-b"])
        await model.checkRemoteUpdates(using: { key in
            if key == "file-b" { throw Failure.syntheticFailure }
            return try Self.metadata("2")
        })
        XCTAssertEqual(model.pendingRemoteUpdateCount, 0)
        XCTAssertEqual(model.syncStatusRecord.lastOutcome, .failed)
        XCTAssertNil(model.syncStatusRecord.lastCheckedAt)
        XCTAssertNil(model.activeSyncOperation)
        XCTAssertFalse(model.isBusy)
    }

    @MainActor func testCancelledMetadataRetainsKnownUpdateAndPreviousCheckDate() async throws {
        let model = try await makeModel()
        await model.checkRemoteUpdates(using: { _ in try Self.metadata("2") })
        let previous = model.syncStatusRecord.lastCheckedAt
        await model.checkRemoteUpdates(using: { _ in throw CancellationError() })
        XCTAssertEqual(model.pendingRemoteUpdateCount, 1)
        XCTAssertEqual(model.syncStatusRecord.lastOutcome, .cancelled)
        XCTAssertEqual(model.syncStatusRecord.lastCheckedAt, previous)
        XCTAssertNil(model.errorMessage)
    }

    @MainActor func testContentSuccessClearsPendingAndPersistsBothDates() async throws {
        let model = try await makeModel()
        await model.checkRemoteUpdates(using: { _ in try Self.metadata("2") })
        await model.syncNow(using: { key, _ in Self.snapshot(key: key, version: "2") })
        XCTAssertEqual(model.pendingRemoteUpdateCount, 0)
        XCTAssertEqual(model.incompleteSyncFileCount, 0)
        XCTAssertEqual(model.syncStatusRecord.lastOperation, .syncing)
        XCTAssertEqual(model.syncStatusRecord.lastOutcome, .succeeded)
        XCTAssertNotNil(model.syncStatusRecord.lastSyncedAt)
        XCTAssertEqual(model.syncStatusRecord.lastSyncedAt, model.syncStatusRecord.lastCheckedAt)
        let reloaded = await reloadModel()
        XCTAssertEqual(reloaded.syncStatusRecord, model.syncStatusRecord)
    }

    @MainActor func testFailedFirstImportRetainsRetryableSavedScopeAfterRestart() async throws {
        let model = try await makeModel(keys: [], focusScopes: ["file-new": .all])
        XCTAssertTrue(model.sources.isEmpty)
        XCTAssertTrue(model.hasDesignSyncSources)
        XCTAssertEqual(model.incompleteSyncFileCount, 1)
        await model.syncNow(using: { _, _ in throw Failure.syntheticFailure })
        XCTAssertEqual(model.syncStatusRecord.lastOperation, .syncing)
        XCTAssertEqual(model.syncStatusRecord.lastOutcome, .failed)
        XCTAssertNil(model.syncStatusRecord.lastSyncedAt)
        XCTAssertTrue(model.hasDesignSyncSources)
        XCTAssertTrue(model.sources.isEmpty)
        let reloaded = await reloadModel()
        XCTAssertTrue(reloaded.hasDesignSyncSources)
        XCTAssertEqual(reloaded.syncStatusRecord.lastOutcome, .failed)
        XCTAssertEqual(reloaded.incompleteSyncFileCount, 1)
        await reloaded.syncNow(using: { key, _ in Self.snapshot(key: key) })
        XCTAssertEqual(reloaded.sources.map(\.fileKey), ["file-new"])
        XCTAssertEqual(reloaded.syncStatusRecord.lastOutcome, .succeeded)
        XCTAssertNotNil(reloaded.syncStatusRecord.lastSyncedAt)
        XCTAssertEqual(reloaded.incompleteSyncFileCount, 0)
    }

    @MainActor func testMetadataCheckWithoutAnySnapshotPreservesFirstImportFailure() async throws {
        let model = try await makeModel(keys: [], focusScopes: ["file-new": .all])
        await model.syncNow(using: { _, _ in throw Failure.syntheticFailure })
        let failure = model.syncStatusRecord
        await model.checkRemoteUpdates(using: { _ in XCTFail("No complete local source exists to compare"); return try Self.metadata("1") })
        XCTAssertEqual(model.syncStatusRecord, failure)
        XCTAssertTrue(model.hasDesignSyncSources)
        XCTAssertFalse(model.connectionPresented)
    }

    @MainActor func testFirstImportPersistsReceiptForTheNewFinalScope() async throws {
        let model = try await makeModel(keys: [])
        XCTAssertTrue(model.sources.isEmpty)
        await model.syncNow(scopes: ["file-a": .all], using: { key, _ in Self.snapshot(key: key) })
        XCTAssertEqual(model.syncStatusRecord.lastOutcome, .succeeded)
        XCTAssertEqual(model.syncStatusRecord.lastOperation, .syncing)
        XCTAssertNotNil(model.syncStatusRecord.lastSyncedAt)
        XCTAssertFalse(model.syncStatusRecord.scopeIdentity.isEmpty)
        let reloaded = await reloadModel()
        XCTAssertEqual(reloaded.syncStatusRecord, model.syncStatusRecord)
    }

    @MainActor func testImportingOnlyANewLinkDoesNotDeclareExistingFilesCurrent() async throws {
        let model = try await makeModel()
        await model.syncNow(scopes: ["file-b": .all], using: { key, _ in Self.snapshot(key: key, version: "2") })
        XCTAssertEqual(model.sources.count, 2)
        XCTAssertEqual(model.syncStatusRecord.lastOutcome, .incomplete)
        XCTAssertNil(model.syncStatusRecord.lastSyncedAt)
        XCTAssertEqual(model.state.snapshots["file-a"]?.version, "1")
        XCTAssertEqual(model.state.snapshots["file-b"]?.version, "2")
        XCTAssertNil(model.errorMessage, "A successful targeted import is not a failed download")
        await model.syncNow(using: { key, _ in Self.snapshot(key: key, version: "2") })
        XCTAssertEqual(model.syncStatusRecord.lastOutcome, .succeeded)
        XCTAssertNotNil(model.syncStatusRecord.lastSyncedAt)
    }

    @MainActor func testSyncingOnlyOneExistingFileDoesNotRefreshWholeScopeReceipt() async throws {
        let model = try await makeModel(keys: ["file-a", "file-b"])
        await model.syncNow(using: { key, _ in Self.snapshot(key: key) })
        let previous = model.syncStatusRecord.lastSyncedAt
        await model.syncNow(scopes: ["file-b": .all], using: { key, _ in Self.snapshot(key: key, version: "2") })
        XCTAssertEqual(model.syncStatusRecord.lastOutcome, .incomplete)
        XCTAssertEqual(model.syncStatusRecord.lastSyncedAt, previous)
        XCTAssertEqual(model.incompleteSyncFileCount, 0, "Content completeness and this run's verification coverage are different")
    }

    @MainActor func testSameVersionSuccessfulContentOperationStillRecordsCompletion() async throws {
        let model = try await makeModel()
        await model.syncNow(using: { key, _ in Self.snapshot(key: key) })
        XCTAssertEqual(model.syncStatusRecord.lastOutcome, .succeeded)
        XCTAssertNotNil(model.syncStatusRecord.lastSyncedAt)
        XCTAssertTrue(model.state.changes.isEmpty)
    }

    @MainActor func testLaterSuccessfulMetadataDoesNotChangeLastContentSyncDate() async throws {
        let model = try await makeModel()
        await model.syncNow(using: { key, _ in Self.snapshot(key: key) })
        let prior = model.syncStatusRecord.lastSyncedAt
        await model.checkRemoteUpdates(using: { _ in try Self.metadata("2") })
        XCTAssertEqual(model.syncStatusRecord.lastSyncedAt, prior)
        XCTAssertEqual(model.pendingRemoteUpdateCount, 1)
        XCTAssertEqual(model.syncStatusRecord.lastOperation, .checking)
    }

    @MainActor func testContentFailureAndCancelRetainLastSuccessfulDate() async throws {
        let model = try await makeModel()
        await model.syncNow(using: { key, _ in Self.snapshot(key: key) })
        let prior = model.syncStatusRecord.lastSyncedAt
        await model.syncNow(using: { _, _ in throw Failure.syntheticFailure })
        XCTAssertEqual(model.syncStatusRecord.lastOutcome, .failed)
        XCTAssertEqual(model.syncStatusRecord.lastSyncedAt, prior)
        await model.syncNow(using: { _, _ in throw CancellationError() })
        XCTAssertEqual(model.syncStatusRecord.lastOutcome, .cancelled)
        XCTAssertEqual(model.syncStatusRecord.lastSyncedAt, prior)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.state.snapshots["file-a"]?.version, "1")
        let json = try String(contentsOf: model.projectDirectory.appendingPathComponent("settings.json"), encoding: .utf8)
        XCTAssertFalse(json.contains("syntheticFailure"), "Raw errors must not be persisted into transport records")
    }

    @MainActor func testLaterFileSuccessCannotMaskEarlierFileFailure() async throws {
        let model = try await makeModel(keys: ["file-a", "file-b"])
        await model.syncNow(using: { key, _ in
            if key == "file-a" { throw Failure.syntheticFailure }
            return Self.snapshot(key: key, version: "2")
        })
        XCTAssertEqual(model.syncStatusRecord.lastOutcome, .incomplete)
        XCTAssertNil(model.syncStatusRecord.lastSyncedAt)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(model.state.snapshots["file-a"]?.version, "1")
        XCTAssertEqual(model.state.snapshots["file-b"]?.version, "2")
        XCTAssertFalse(model.activityText.contains("同步完成 ·"))
    }

    @MainActor func testPartialSameVersionStillNeedsContentSync() async throws {
        let model = try await makeModel(complete: false)
        XCTAssertEqual(model.incompleteSyncFileCount, 1)
        await model.checkRemoteUpdates(using: { _ in try Self.metadata("1") })
        XCTAssertEqual(model.pendingRemoteUpdateCount, 1)
        XCTAssertNil(model.syncStatusRecord.lastSyncedAt)
        await model.syncNow(using: { key, _ in Self.snapshot(key: key, complete: false) })
        XCTAssertEqual(model.syncStatusRecord.lastOutcome, .incomplete)
        XCTAssertEqual(model.pendingRemoteUpdateCount, 1)
        XCTAssertEqual(model.incompleteSyncFileCount, 1)
        XCTAssertNil(model.syncStatusRecord.lastSyncedAt)
    }

    @MainActor func testPartialNewSnapshotDoesNotReplacePreviouslyCompleteDesign() async throws {
        let model = try await makeModel()
        await model.syncNow(using: { key, _ in Self.snapshot(key: key, version: "2", complete: false) })
        XCTAssertEqual(model.syncStatusRecord.lastOutcome, .incomplete)
        XCTAssertEqual(model.state.snapshots["file-a"]?.version, "1")
        XCTAssertEqual(model.incompleteSyncFileCount, 1)
        XCTAssertTrue(model.state.changes.isEmpty)
    }

    @MainActor func testScopeIdentityRejectsPreviousSuccessfulConclusion() async throws {
        let model = try await makeModel()
        await model.syncNow(using: { key, _ in Self.snapshot(key: key) })
        XCTAssertNotNil(model.syncStatusRecord.lastSyncedAt)
        try model.state.restrict(to: .selected(pageIDs: ["0:1"], rootIDs: []), fileKey: "file-a")
        XCTAssertEqual(model.syncStatusRecord, DesignSyncRecord())
    }

    @MainActor func testProjectSwitchDoesNotReuseOtherProjectsSyncStatus() async throws {
        let model = try await makeModel()
        let originalID = model.selectedProjectID
        await model.syncNow(using: { key, _ in Self.snapshot(key: key) })
        let record = model.syncStatusRecord
        let created = await model.createProject(name: "Other isolated project")
        XCTAssertTrue(created)
        XCTAssertEqual(model.syncStatusRecord, DesignSyncRecord())
        await model.switchProject(id: originalID)
        XCTAssertEqual(model.syncStatusRecord, record)
    }

    @MainActor func testSameVersionCheckpointCoveredByCompleteScopeDoesNotRequireResync() async throws {
        let model = try await makeModel()
        let checkpoints = SyncCheckpointStore(downloadDirectory: model.projectDirectory.appendingPathComponent("FigmaDownloads"))
        try checkpoints.save(.init(fileKey: "file-a", version: "1", completed: 1, total: 3))
        model.refreshSyncCheckpoints()
        XCTAssertTrue(model.pendingSyncCheckpoints.isEmpty)
        XCTAssertEqual(try checkpoints.pending().count, 1, "Do not destroy resume data for a wider inactive scope")
    }

    @MainActor func testDifferentVersionCheckpointRemainsPendingDespiteCompleteLocalScope() async throws {
        let model = try await makeModel()
        let checkpoints = SyncCheckpointStore(downloadDirectory: model.projectDirectory.appendingPathComponent("FigmaDownloads"))
        try checkpoints.save(.init(fileKey: "file-a", version: "2", completed: 1, total: 3))
        model.refreshSyncCheckpoints()
        XCTAssertEqual(model.pendingSyncCheckpoints.map(\.version), ["2"])
    }

    @MainActor func testPartialSnapshotCannotDismissSameVersionCheckpoint() async throws {
        let model = try await makeModel(complete: false)
        let checkpoints = SyncCheckpointStore(downloadDirectory: model.projectDirectory.appendingPathComponent("FigmaDownloads"))
        try checkpoints.save(.init(fileKey: "file-a", version: "1", completed: 1, total: 3))
        model.refreshSyncCheckpoints()
        XCTAssertEqual(model.pendingSyncCheckpoints.count, 1)
    }

    @MainActor func testExpandedActiveScopeRetainsSameVersionCheckpoint() async throws {
        let model = try await makeModel(focusScopes: ["file-a": .selected(pageIDs: ["0:1", "0:2"], rootIDs: [])])
        let checkpoints = SyncCheckpointStore(downloadDirectory: model.projectDirectory.appendingPathComponent("FigmaDownloads"))
        try checkpoints.save(.init(fileKey: "file-a", version: "1", completed: 1, total: 3))
        model.refreshSyncCheckpoints()
        XCTAssertEqual(model.pendingSyncCheckpoints.count, 1)
        XCTAssertEqual(model.incompleteSyncFileCount, 1)
    }

    @MainActor func testBusyCallsDoNotStartOrChangeResult() async throws {
        let model = try await makeModel()
        model.isBusy = true
        await model.syncNow(using: { _, _ in throw Failure.syntheticFailure })
        await model.checkRemoteUpdates(using: { _ in throw Failure.syntheticFailure })
        XCTAssertEqual(model.syncStatusRecord, DesignSyncRecord())
        XCTAssertNil(model.activeSyncOperation)
        model.isBusy = false
    }

    @MainActor func testBackgroundWithoutAuthorizationNeverOpensPanels() async throws {
        // No start(): this non-offline model cannot read credentials or create a timer.
        let model = AppModel(arguments: ["LayruneTests", "--workspace", directory.path])
        model.state.snapshots["file-a"] = Self.snapshot()
        model.automaticSync = true
        model.requestSettings.backgroundMode = .fullSync
        await model.performAutomaticSync()
        XCTAssertFalse(model.connectionPresented)
        XCTAssertFalse(model.importPresented)
        XCTAssertEqual(model.syncStatusRecord, DesignSyncRecord())
    }

    @MainActor func testExplicitModesHaveClearDescriptionsAndOfflineTimerStaysStopped() async throws {
        let model = try await makeModel()
        for mode in FigmaBackgroundMode.allCases {
            model.requestSettings.backgroundMode = mode
            model.saveRequestSettings()
            XCTAssertFalse(model.automaticSync)
            XCTAssertNil(model.nextAutomaticSyncAt)
            XCTAssertFalse(model.automaticSyncDescription.isEmpty)
        }
        XCTAssertEqual(model.requestSettings.backgroundMode, .fullSync)
    }

    @MainActor func testActiveOperationAndCancellationAreObservable() async throws {
        let model = try await makeModel()
        let task = Task { @MainActor in
            await model.checkRemoteUpdates(using: { _ in
                try await Task.sleep(nanoseconds: 5_000_000_000)
                return try Self.metadata("2")
            })
        }
        for _ in 0..<100 where model.activeSyncOperation == nil { await Task.yield() }
        XCTAssertEqual(model.activeSyncOperation, .checking)
        XCTAssertTrue(model.isBusy)
        model.cancelSync()
        await task.value
        XCTAssertEqual(model.syncStatusRecord.lastOutcome, .cancelled)
        XCTAssertNil(model.activeSyncOperation)
        XCTAssertFalse(model.isBusy)
        XCTAssertEqual(model.pendingRemoteUpdateCount, 0)
    }
}
