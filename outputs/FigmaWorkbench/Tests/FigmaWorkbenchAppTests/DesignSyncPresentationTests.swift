import Foundation
import XCTest
import FigmaWorkbenchCore
@testable import FigmaWorkbench

final class DesignSyncPresentationTests: XCTestCase {
    private let completedAt = Date(timeIntervalSince1970: 1_700_000_000)

    func testActiveSyncTakesPriorityOverAnOldFailureAndAuthorizationState() {
        let value = presentation(active: .syncing, hasCredential: false, needsUnlock: true,
                                 pendingRemote: 2, incompleteFiles: 1, hasCheckpoint: true,
                                 record: record(operation: .syncing, outcome: .failed))
        assert(value, state: .syncing, action: .none, attention: false)
    }

    func testActiveCheckTakesPriorityOverSavedUpdatesAndOldSuccess() {
        let value = presentation(active: .checking, pendingRemote: 2,
                                 record: record(operation: .syncing, outcome: .succeeded, synced: true))
        assert(value, state: .checking, action: .none, attention: false)
    }

    func testCancellationInProgressNeverOffersAnotherSync() {
        for operation in [DesignSyncOperation.checking, .syncing] {
            let value = presentation(active: operation, cancelling: true, pendingRemote: 2,
                                     record: record(operation: .syncing, outcome: .failed))
            assert(value, state: .cancelling, action: .none, attention: false)
        }
    }

    func testStaleCancellationFlagDoesNotHideFinishedResult() {
        let value = presentation(cancelling: true,
                                 record: record(operation: .syncing, outcome: .succeeded, synced: true))
        assert(value, state: .synced, action: .sync, attention: false)
    }

    func testActiveFirstImportIsVisibleBeforeSourcesExist() {
        assert(presentation(hasSources: false, active: .syncing, hasCredential: false),
               state: .syncing, action: .none, attention: false)
    }

    func testEmptyWorkspaceDoesNotInviteAuthorizationOrClaimOldReceiptIsCurrent() {
        let value = presentation(hasSources: false, hasCredential: false, pendingRemote: 2,
                                 record: record(operation: .syncing, outcome: .succeeded, synced: true))
        assert(value, state: .empty, action: .none, attention: false)
    }

    func testMissingAuthorizationWithPendingContentOffersAuthorizationFirst() {
        let value = presentation(hasCredential: false, needsUnlock: true, pendingRemote: 2,
                                 record: record(operation: .syncing, outcome: .succeeded, synced: true))
        assert(value, state: .authorization, action: .authorize, attention: true)
    }

    func testMissingAuthorizationKeepsSavedDesignsAvailableInCopy() {
        withEnglish {
            let value = presentation(hasCredential: false, needsUnlock: true)
            assert(value, state: .authorization, action: .authorize, attention: false)
            XCTAssertTrue(value.detail.contains("Saved designs and changes remain available"))
            XCTAssertFalse(value.detail.contains("lost"))
        }
    }

    func testIncompleteContentRequiresAuthorizationWhenCredentialIsUnavailable() {
        for value in [presentation(hasCredential: false, incompleteFiles: 1),
                      presentation(hasCredential: false, hasCheckpoint: true)] {
            assert(value, state: .authorization, action: .authorize, attention: true)
        }
    }

    func testMetadataOnlySuccessNeverClaimsDownloadedDesignContent() {
        withEnglish {
            let value = presentation(record: record(operation: .checking, outcome: .succeeded))
            assert(value, state: .checked, action: .sync, attention: false)
            XCTAssertTrue(value.detail.contains("checked versions only"))
            XCTAssertFalse(value.title.contains("saved locally"))
        }
    }

    func testMetadataCheckRemainsDistinctWhenAnOlderCompleteSyncExists() {
        let value = presentation(record: record(operation: .checking, outcome: .succeeded, synced: true))
        assert(value, state: .checked, action: .sync, attention: false)
    }

    func testIncompleteSameVersionOverridesSuccessfulMetadataCheck() {
        // No remote version mismatch is needed: a partial local snapshot still needs content.
        let value = presentation(incompleteFiles: 1,
                                 record: record(operation: .checking, outcome: .succeeded, synced: true))
        assert(value, state: .incomplete, action: .sync, attention: true)
    }

    func testCheckpointOverridesOldCompleteSyncReceipt() {
        let value = presentation(hasCheckpoint: true,
                                 record: record(operation: .syncing, outcome: .succeeded, synced: true))
        assert(value, state: .incomplete, action: .sync, attention: true)
    }

    func testPersistedIncompleteOutcomeSurvivesTransientCheckpointRemoval() {
        let value = presentation(record: record(operation: .syncing, outcome: .incomplete, synced: true))
        assert(value, state: .incomplete, action: .sync, attention: true)
    }

    func testPendingVersionOverridesAnOlderCompleteSyncReceiptInEveryMode() {
        for mode in FigmaBackgroundMode.allCases {
            let value = presentation(pendingRemote: 2,
                                     record: record(operation: .syncing, outcome: .succeeded, synced: true),
                                     mode: mode)
            assert(value, state: .pending, action: .sync, attention: true)
        }
    }

    func testAutomaticAndCheckOnlyPendingCopyExplainDifferentNextActions() {
        withEnglish {
            let automatic = presentation(pendingRemote: 1, mode: .fullSync)
            let checkOnly = presentation(pendingRemote: 1, mode: .checkOnly)
            let manual = presentation(pendingRemote: 1, mode: .manual)
            XCTAssertTrue(automatic.detail.contains("next automatic sync will try"))
            XCTAssertTrue(checkOnly.detail.contains("Choose Sync latest designs"))
            XCTAssertEqual(checkOnly.detail, manual.detail)
            XCTAssertNotEqual(automatic.detail, checkOnly.detail)
        }
    }

    func testFailedAndCancelledSyncsOfferRetryEvenWithOlderSuccessReceipt() {
        for outcome in [DesignSyncOutcome.failed, .cancelled] {
            let value = presentation(record: record(operation: .syncing, outcome: outcome, synced: true))
            assert(value, state: outcome == .failed ? .failed : .cancelled, action: .sync, attention: true)
        }
    }

    func testFailedAndCancelledChecksOfferCheckAgainWithoutMissingContent() {
        for outcome in [DesignSyncOutcome.failed, .cancelled] {
            let value = presentation(record: record(operation: .checking, outcome: outcome, synced: true))
            assert(value, state: outcome == .failed ? .failed : .cancelled, action: .check, attention: true)
        }
    }

    func testFailedCheckOffersContentSyncWhenAnyContentIsOutstanding() {
        let failedCheck = record(operation: .checking, outcome: .failed, synced: true)
        for value in [presentation(pendingRemote: 1, record: failedCheck),
                      presentation(incompleteFiles: 1, record: failedCheck),
                      presentation(hasCheckpoint: true, record: failedCheck)] {
            assert(value, state: .failed, action: .sync, attention: true)
        }
    }

    func testCompleteSyncCopySeparatesSavedContentFromOnDemandImages() {
        withEnglish {
            let value = presentation(record: record(operation: .syncing, outcome: .succeeded, synced: true))
            assert(value, state: .synced, action: .sync, attention: false)
            XCTAssertTrue(value.detail.contains("This batch needs no further sync"))
            XCTAssertTrue(value.detail.contains("Previews load on demand"))
        }
    }

    func testLegacyCachedDataWithoutReceiptDoesNotClaimLatestOrCompleteSync() {
        withEnglish {
            let value = presentation()
            assert(value, state: .cached, action: .sync, attention: false)
            XCTAssertTrue(value.detail.contains("No complete sync receipt exists"))
            XCTAssertFalse(value.title.localizedCaseInsensitiveContains("latest"))
        }
    }

    func testSuccessOutcomeAloneCannotInventCompleteSyncTimestamp() {
        let value = presentation(record: record(operation: .syncing, outcome: .succeeded))
        assert(value, state: .cached, action: .sync, attention: false)
    }

    func testIncompleteVersionCheckDoesNotClaimIncompleteDesignDownload() {
        let value = presentation(record: record(operation: .checking, outcome: .incomplete))
        assert(value, state: .checkIncomplete, action: .check, attention: true)
    }

    func testIncompleteVersionCheckRetainsKnownRemoteSyncAction() {
        let value = presentation(pendingRemote: 1, record: record(operation: .checking, outcome: .incomplete))
        assert(value, state: .pending, action: .sync, attention: true)
    }

    func testIncompleteCheckWithPartialContentStillNeedsContentSync() {
        let value = presentation(incompleteFiles: 1, record: record(operation: .checking, outcome: .incomplete))
        assert(value, state: .incomplete, action: .sync, attention: true)
    }

    private func record(operation: DesignSyncOperation, outcome: DesignSyncOutcome,
                        synced: Bool = false) -> DesignSyncRecord {
        DesignSyncRecord(lastCheckedAt: operation == .checking ? completedAt : nil,
                         lastSyncedAt: synced ? completedAt : nil,
                         lastOperation: operation, lastOutcome: outcome,
                         finishedAt: completedAt, scopeIdentity: "test-scope")
    }

    private func presentation(hasSources: Bool = true, active: DesignSyncOperation? = nil,
                              cancelling: Bool = false, hasCredential: Bool = true, needsUnlock: Bool = false,
                              pendingRemote: Int = 0, incompleteFiles: Int = 0, hasCheckpoint: Bool = false,
                              record: DesignSyncRecord = .init(), mode: FigmaBackgroundMode = .checkOnly) -> DesignSyncPresentation {
        DesignSyncPresentation(hasSources: hasSources, active: active, cancelling: cancelling,
                               hasCredential: hasCredential, needsUnlock: needsUnlock,
                               pendingRemote: pendingRemote, incompleteFiles: incompleteFiles,
                               hasCheckpoint: hasCheckpoint, record: record, mode: mode)
    }

    private func assert(_ value: DesignSyncPresentation, state: DesignSyncPresentation.State,
                        action: DesignSyncPresentation.Action, attention: Bool,
                        file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(value.state, state, file: file, line: line)
        XCTAssertEqual(value.action, action, file: file, line: line)
        XCTAssertEqual(value.needsAttention, attention, file: file, line: line)
    }

    private func withEnglish(_ body: () -> Void) {
        let previous = L10n.language
        L10n.language = .en
        defer { L10n.language = previous }
        body()
    }
}
