import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class WatchStateTests: XCTestCase {
    private let epoch = Date(timeIntervalSince1970: 1_800_000_000)
    private func target(_ id: String = "section-a", kind: WatchTargetKind = .section, project: String = "project") -> WatchSubscription {
        WatchSubscription(projectID: project, projectName: "Synthetic project", fileKey: "synthetic-file", nodeID: id, title: id, kind: kind, createdAt: epoch)
    }
    private func workspace(version: String = "v1", a: String = "a1", b: String = "b1", c: String = "c1", scope: FileFocusScope = .all,
                           complete: Bool = true, removeA: Bool = false) -> WorkspaceState {
        var nodes = [SourceNode(id: "page", name: "Page", type: "CANVAS", pageID: "page", children: ["section-a", "section-b"], ownHash: "page"),
            SourceNode(id: "section-a", name: "Section A", type: "SECTION", pageID: "page", parentID: "page", children: ["screen-a", "screen-b"], ownHash: "section-a"),
            SourceNode(id: "screen-a", name: "Screen A", type: "FRAME", pageID: "page", parentID: "section-a", children: ["text-a"], ownHash: "screen-a"),
            SourceNode(id: "text-a", name: "Text A", type: "TEXT", pageID: "page", parentID: "screen-a", ownHash: a),
            SourceNode(id: "screen-b", name: "Screen B", type: "FRAME", pageID: "page", parentID: "section-a", children: ["text-b"], ownHash: "screen-b"),
            SourceNode(id: "text-b", name: "Text B", type: "TEXT", pageID: "page", parentID: "screen-b", ownHash: b),
            SourceNode(id: "section-b", name: "Section B", type: "SECTION", pageID: "page", parentID: "page", children: [], ownHash: c)]
        if removeA { nodes.removeAll { ["section-a", "screen-a", "screen-b", "text-a", "text-b"].contains($0.id) } }
        if !scope.isAll {
            let members = try! FocusMembership(scope: scope, nodesByID: Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) }))
            nodes = nodes.filter { $0.type == "CANVAS" || members.contains($0) }
        }
        let snapshot = FileSnapshot(fileKey: "synthetic-file", name: "Synthetic design", version: version, capturedAt: epoch,
            pages: [SourcePage(id: "page", name: "Page")], nodes: nodes, isComplete: complete && scope.isAll,
            origin: "test", focusScope: scope, isCompleteForScope: complete)
        var value = WorkspaceState(); value.snapshots[snapshot.fileKey] = snapshot; return value
    }
    private func ingest(_ watch: inout WatchState, _ workspace: WorkspaceState, at seconds: TimeInterval = 0, project: String = "project") throws {
        try watch.ingest(workspace: workspace, projectID: project, projectName: "Synthetic project", now: epoch.addingTimeInterval(seconds))
    }
    private func changedState() throws -> WatchState {
        var state = WatchState(); state.subscribe(target()); try ingest(&state, workspace())
        try ingest(&state, workspace(version: "v2", a: "a2"), at: 10)
        state.preferences.systemNotifications = true
        return state
    }
    private func editing(_ workspace: WorkspaceState, _ edit: (inout FileSnapshot) -> Void) -> WorkspaceState {
        var value = workspace
        edit(&value.snapshots["synthetic-file"]!)
        return value
    }
    private func removingTextA(from workspace: WorkspaceState) -> WorkspaceState {
        editing(workspace) { snapshot in
            snapshot.nodes.removeAll { $0.id == "text-a" }
            for i in snapshot.nodes.indices { snapshot.nodes[i].children.removeAll { $0 == "text-a" } }
        }
    }
    func testFirstImportNeverInventsChanges() throws {
        var state = WatchState(); state.subscribe(target()); try ingest(&state, workspace())
        XCTAssertTrue(state.notices.isEmpty)
    }
    func testSpecificScreenOnlyChangesWhenItsOwnSubtreeChanges() throws {
        var state = WatchState(); state.subscribe(target("screen-a", kind: .screen)); try ingest(&state, workspace())
        try ingest(&state, workspace(version: "v2", b: "b2"))
        XCTAssertTrue(state.notices.isEmpty)
        try ingest(&state, workspace(version: "v3", a: "a2", b: "b2"))
        XCTAssertEqual(state.notices.count, 1)
        XCTAssertEqual(state.notices[0].changedNodeIDs, ["text-a"])
    }
    func testOverlappingPageSectionAndScreenSubscriptionsDeduplicateNodes() throws {
        var state = WatchState(); state.subscribe(target()); state.subscribe(target("screen-a", kind: .screen)); state.subscribe(target("page", kind: .canvas))
        try ingest(&state, workspace()); try ingest(&state, workspace(version: "v2", a: "a2"))
        XCTAssertEqual(state.notices.count, 1); XCTAssertEqual(state.notices[0].targetIDs.count, 3)
        XCTAssertEqual(state.notices[0].changedNodeIDs, ["text-a"])
        XCTAssertEqual(state.notices[0].eventKeys.count, 1)
        try ingest(&state, workspace(version: "v2", a: "a2"))
        XCTAssertEqual(state.notices.count, 1); XCTAssertEqual(state.notices[0].eventKeys.count, 1)
    }
    func testRepeatedUpdatesMergeAndRestartQuietDelay() throws {
        var state = try changedState()
        try ingest(&state, workspace(version: "v3", a: "a3"), at: 100)
        XCTAssertEqual(state.notices.count, 1); XCTAssertEqual(state.notices[0].eventKeys.count, 2)
        XCTAssertTrue(state.readyNotices(at: epoch.addingTimeInterval(219)).isEmpty)
        XCTAssertEqual(state.readyNotices(at: epoch.addingTimeInterval(220)).count, 1)
    }
    func testDeliveryCooldownPersistsAndLaterUpdateBecomesAnotherBatch() throws {
        var state = try changedState()
        let ids = Set(state.readyNotices(at: epoch.addingTimeInterval(130)).map(\.id))
        state.markDelivered(ids, at: epoch.addingTimeInterval(130))
        try ingest(&state, workspace(version: "v3", a: "a3"), at: 200)
        XCTAssertEqual(state.notices.count, 2)
        XCTAssertTrue(state.readyNotices(at: epoch.addingTimeInterval(1029)).isEmpty)
        XCTAssertEqual(state.readyNotices(at: epoch.addingTimeInterval(1030)).count, 1)
        XCTAssertEqual(state.unreadCount, 2, "System delivery does not mark in-app records read")
    }
    func testContinuousEditingCannotPostponeAllNotificationsForever() throws {
        var state = try changedState()
        for i in 1...18 { try ingest(&state, workspace(version: "v\(i + 2)", a: "a\(i + 2)"), at: TimeInterval(i * 100)) }
        XCTAssertTrue(state.readyNotices(at: epoch.addingTimeInterval(1809)).isEmpty)
        XCTAssertEqual(state.readyNotices(at: epoch.addingTimeInterval(1810)).count, 1)
    }
    func testDNDMidnightBoundariesAndSnoozePreserveUnread() throws {
        var state = try changedState(); state.preferences.quietHoursEnabled = true
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        func time(_ hour: Int) -> Date { calendar.date(from: DateComponents(year: 2030, month: 1, day: 1, hour: hour))! }
        XCTAssertTrue(state.readyNotices(at: time(22), calendar: calendar).isEmpty)
        XCTAssertTrue(state.readyNotices(at: time(7), calendar: calendar).isEmpty)
        XCTAssertEqual(state.readyNotices(at: time(8), calendar: calendar).count, 1)
        state.preferences.mutedUntil = time(12)
        XCTAssertTrue(state.readyNotices(at: time(11), calendar: calendar).isEmpty)
        XCTAssertEqual(state.unreadCount, 1)
        state.preferences.quietStartHour = 8; state.preferences.quietEndHour = 8
        XCTAssertTrue(state.readyNotices(at: time(13), calendar: calendar).isEmpty)
    }
    func testScopeSwitchAndExpansionNeverPretendDeletionOrNewContent() throws {
        var state = WatchState(); state.subscribe(target()); state.subscribe(target("section-b"))
        let a = FileFocusScope.selected(pageIDs: [], rootIDs: ["section-a"])
        let b = FileFocusScope.selected(pageIDs: [], rootIDs: ["section-b"])
        try ingest(&state, workspace(scope: a)); try ingest(&state, workspace(version: "v2", c: "c2", scope: b))
        try ingest(&state, workspace(version: "v3", c: "c2", scope: .all))
        XCTAssertTrue(state.notices.isEmpty)
        try ingest(&state, workspace(version: "v4", a: "a4", c: "c2", scope: .all))
        XCTAssertEqual(state.notices.count, 1); XCTAssertEqual(state.notices[0].changedNodeIDs, ["text-a"])
    }

    func testReturningToScopeFindsRealEditsButOlderCachedSnapshotsDoNotRevertBaseline() throws {
        var state = WatchState(); state.subscribe(target()); state.subscribe(target("section-b"))
        let a = FileFocusScope.selected(pageIDs: [], rootIDs: ["section-a"])
        let b = FileFocusScope.selected(pageIDs: [], rootIDs: ["section-b"])
        try ingest(&state, workspace(scope: a)); try ingest(&state, workspace(version: "v2", scope: b))
        var fresh = workspace(version: "v3", a: "a3", scope: a)
        fresh.snapshots["synthetic-file"]!.capturedAt = epoch.addingTimeInterval(30)
        try ingest(&state, fresh, at: 30)
        XCTAssertEqual(state.notices.count, 1); XCTAssertEqual(state.notices[0].changedNodeIDs, ["text-a"])
        try ingest(&state, workspace(scope: a), at: 40)
        XCTAssertEqual(state.notices[0].eventKeys.count, 1, "Opening stale cached groups cannot synthesize a reversion")
    }
    func testSelectedRootDescendantIsComparedUsingRealCoverageGraph() throws {
        var state = WatchState(); state.subscribe(target("screen-a", kind: .screen))
        let scope = FileFocusScope.selected(pageIDs: [], rootIDs: ["section-a"])
        try ingest(&state, workspace(scope: scope)); try ingest(&state, workspace(version: "v2", a: "a2", scope: scope))
        XCTAssertEqual(state.notices.first?.changedNodeIDs, ["text-a"])
    }
    func testOrderedChildrenChangeDeduplicatesAndAdvancesBaseline() throws {
        let scope = FileFocusScope.selected(pageIDs: [], rootIDs: ["section-a"])
        var state = WatchState(); state.subscribe(target()); try ingest(&state, workspace(scope: scope))
        func reversed(_ version: String) -> WorkspaceState {
            editing(workspace(version: version, scope: scope)) { snapshot in
                let i = snapshot.nodes.firstIndex { $0.id == "section-a" }!
                snapshot.nodes[i].children.reverse()
            }
        }
        try ingest(&state, reversed("v2"), at: 10)
        XCTAssertEqual(state.notices.first?.changedNodeIDs, ["section-a"], "Child stacking/order can change without any ownHash change")
        XCTAssertEqual(state.notices.first?.eventKeys.count, 1)
        try ingest(&state, reversed("v2"), at: 20)
        XCTAssertEqual(state.notices.first?.eventKeys.count, 1, "The same observation must not duplicate a notice")
        state.markAllRead(at: epoch.addingTimeInterval(21))
        try ingest(&state, reversed("v3"), at: 30)
        XCTAssertEqual(state.notices.count, 1, "Unchanged order in a newer version must advance quietly")
        try ingest(&state, workspace(version: "v4", scope: scope), at: 40)
        XCTAssertEqual(state.notices.count, 2, "Returning to the original order is a new real change")
        XCTAssertEqual(state.notices.last?.changedNodeIDs, ["section-a"])
    }
    func testIncompleteOrderedChildrenCannotAdvanceBaselineOrNotify() throws {
        let scope = FileFocusScope.selected(pageIDs: [], rootIDs: ["section-a"])
        var state = WatchState(); state.subscribe(target()); try ingest(&state, workspace(scope: scope))
        let partial = editing(workspace(version: "v2", scope: scope, complete: false)) { snapshot in
            let i = snapshot.nodes.firstIndex { $0.id == "section-a" }!
            snapshot.nodes[i].children.reverse()
        }
        try ingest(&state, partial)
        try ingest(&state, workspace(version: "v3", scope: scope))
        XCTAssertTrue(state.notices.isEmpty)
    }
    func testSelectedSectionInternalDeletionAndSameIDRestoration() throws {
        let scope = FileFocusScope.selected(pageIDs: [], rootIDs: ["section-a"])
        var state = WatchState(); state.subscribe(target()); try ingest(&state, workspace(scope: scope))
        let deletion = removingTextA(from: workspace(version: "v2", scope: scope))
        XCTAssertFalse(deletion.snapshots["synthetic-file"]!.isComplete)
        XCTAssertTrue(deletion.snapshots["synthetic-file"]!.isCompleteForScope)
        try ingest(&state, deletion, at: 10)
        XCTAssertTrue(state.notices.first?.changedNodeIDs.contains("text-a") == true,
                      "Complete selected-section evidence proves an internal deletion")
        let deletedKeys = state.notices.first?.eventKeys
        try ingest(&state, deletion, at: 20)
        XCTAssertEqual(state.notices.first?.eventKeys, deletedKeys)
        state.markAllRead(at: epoch.addingTimeInterval(21))
        state = try JSONDecoder().decode(WatchState.self, from: JSONEncoder().encode(state))
        try ingest(&state, removingTextA(from: workspace(version: "v3", scope: scope)), at: 30)
        XCTAssertEqual(state.notices.count, 1, "A removed node must be cleared from the persisted baseline")
        try ingest(&state, workspace(version: "v4", scope: scope), at: 40)
        XCTAssertEqual(state.notices.count, 2)
        XCTAssertTrue(state.notices.last?.changedNodeIDs.contains("text-a") == true,
                      "Restoring the same ID/hash must be observed as an addition")
    }
    func testScopedDeletionKeepsOutsideBaselineAndScopeSwitchDoesNotDelete() throws {
        let a = FileFocusScope.selected(pageIDs: [], rootIDs: ["section-a"])
        let b = FileFocusScope.selected(pageIDs: [], rootIDs: ["section-b"])
        var state = WatchState(); state.subscribe(target()); state.subscribe(target("section-b"))
        try ingest(&state, workspace())
        try ingest(&state, workspace(version: "v2", scope: b))
        XCTAssertTrue(state.notices.isEmpty, "Switching away from A is not deletion evidence")
        try ingest(&state, removingTextA(from: workspace(version: "v3", scope: a)))
        XCTAssertTrue(state.notices.first?.changedNodeIDs.contains("text-a") == true)
        state.markAllRead()
        try ingest(&state, workspace(version: "v4", scope: b))
        XCTAssertEqual(state.notices.count, 1, "Unobserved B must keep its prior comparison evidence")
        try ingest(&state, workspace(version: "v5", c: "c2", scope: b))
        XCTAssertEqual(state.notices.last?.changedNodeIDs, ["section-b"])
        XCTAssertEqual(state.notices.count, 2)
    }
    func testFilteringPageChildListsIsNotAReorder() throws {
        var state = WatchState(); state.subscribe(target("page", kind: .canvas))
        try ingest(&state, workspace())
        func restricted(_ version: String, root: String) throws -> WorkspaceState {
            var value = workspace(version: version)
            value.snapshots["synthetic-file"] = try value.snapshots["synthetic-file"]!
                .restricted(to: .selected(pageIDs: [], rootIDs: [root]))
            return value
        }
        try ingest(&state, restricted("v2", root: "section-a"))
        try ingest(&state, restricted("v3", root: "section-b"))
        try ingest(&state, workspace(version: "v4"))
        XCTAssertTrue(state.notices.isEmpty)
    }
    func testWholePageChildOrderChangesButScopedSkeletonCannotReplaceOrderEvidence() throws {
        var state = WatchState(); state.subscribe(target("page", kind: .canvas))
        try ingest(&state, workspace())
        var scoped = workspace(version: "v2")
        scoped.snapshots["synthetic-file"] = try scoped.snapshots["synthetic-file"]!
            .restricted(to: .selected(pageIDs: [], rootIDs: ["section-a"]))
        try ingest(&state, scoped)
        XCTAssertTrue(state.notices.isEmpty)
        // A full observation of the same version must not be skipped because
        // accumulated coverage still says `.all` after the partial observation.
        let reordered = editing(workspace(version: "v2")) { snapshot in
            let i = snapshot.nodes.firstIndex { $0.id == "page" }!
            snapshot.nodes[i].children.reverse()
        }
        try ingest(&state, reordered)
        XCTAssertEqual(state.notices.first?.changedNodeIDs, ["page"])
        XCTAssertEqual(state.notices.first?.targetIDs, [target("page", kind: .canvas).id])
        try ingest(&state, reordered)
        XCTAssertEqual(state.notices.first?.eventKeys.count, 1)
    }
    func testLegacyWatchStatePreservesUnreadAndEstablishesChildCoverageQuietly() throws {
        let original = try changedState()
        let oldNoticeID = original.notices[0].id
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        var baselines = try XCTUnwrap(json["baselines"] as? [String: [String: Any]])
        for key in Array(baselines.keys) {
            baselines[key]!.removeValue(forKey: "lastObservedScope")
            var nodes = try XCTUnwrap(baselines[key]!["nodes"] as? [String: [String: Any]])
            for id in Array(nodes.keys) { nodes[id]!.removeValue(forKey: "childrenAreComplete") }
            baselines[key]!["nodes"] = nodes
        }
        json["baselines"] = baselines
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = WatchStateStore(directory: directory)
        try JSONSerialization.data(withJSONObject: json).write(to: store.url)
        var loaded = try store.load()
        XCTAssertEqual(loaded.subscriptions, original.subscriptions)
        XCTAssertEqual(loaded.notices, original.notices)
        XCTAssertEqual(loaded.unreadCount, 1)
        let reordered = editing(workspace(version: "v2", a: "a2")) { snapshot in
            let i = snapshot.nodes.firstIndex { $0.id == "section-a" }!
            snapshot.nodes[i].children.reverse()
        }
        try ingest(&loaded, reordered, at: 20)
        XCTAssertEqual(loaded.notices.map(\.id), [oldNoticeID])
        XCTAssertEqual(loaded.notices[0].eventKeys.count, 1, "Legacy child-list coverage was not proven")
        loaded.markAllRead(at: epoch.addingTimeInterval(21))
        try store.save(loaded); loaded = try store.load()
        try ingest(&loaded, workspace(version: "v3", a: "a2"), at: 30)
        XCTAssertEqual(loaded.notices.count, 2)
        XCTAssertEqual(loaded.notices[0].id, oldNoticeID)
        XCTAssertEqual(loaded.notices.last?.changedNodeIDs, ["section-a"])
        XCTAssertEqual(loaded.unreadCount, 1)
    }
    func testExpandingScopedPageSkeletonEstablishesOrderWithoutInventingChange() throws {
        var state = WatchState(); state.subscribe(target("page", kind: .canvas))
        var scoped = workspace()
        scoped.snapshots["synthetic-file"] = try scoped.snapshots["synthetic-file"]!
            .restricted(to: .selected(pageIDs: [], rootIDs: ["section-a"]))
        try ingest(&state, scoped)
        try ingest(&state, workspace(version: "v2"))
        XCTAssertTrue(state.notices.isEmpty)
        let reordered = editing(workspace(version: "v3")) { snapshot in
            let i = snapshot.nodes.firstIndex { $0.id == "page" }!
            snapshot.nodes[i].children.reverse()
        }
        try ingest(&state, reordered)
        XCTAssertEqual(state.notices.first?.changedNodeIDs, ["page"])
    }
    func testIncompleteAndUnversionedSnapshotsNeverAdvanceBaseline() throws {
        var state = WatchState(); state.subscribe(target()); try ingest(&state, workspace())
        try ingest(&state, workspace(version: "v2", a: "a2", complete: false))
        var unversioned = workspace(a: "a3"); unversioned.snapshots["synthetic-file"]!.version = nil
        try ingest(&state, unversioned)
        XCTAssertTrue(state.notices.isEmpty)
        try ingest(&state, workspace(version: "v4", a: "a4"))
        XCTAssertEqual(state.notices.count, 1)
    }
    func testRemovalOutsideSelectedCoverageRequiresWholeFileEvidence() throws {
        var state = WatchState(); state.subscribe(target()); try ingest(&state, workspace())
        try ingest(&state, workspace(version: "v2", scope: .selected(pageIDs: [], rootIDs: ["section-b"]), removeA: true))
        XCTAssertTrue(state.notices.isEmpty)
        var full = WatchState(); full.subscribe(target()); try ingest(&full, workspace())
        try ingest(&full, workspace(version: "v2", removeA: true))
        XCTAssertEqual(full.notices.count, 1); XCTAssertTrue(full.notices[0].changedNodeIDs.contains("section-a"))
    }
    func testHidingAndUnsubscribingAreIndependentAndRecoverable() throws {
        var state = try changedState()
        let section = WatchHiddenSection(projectID: "project", fileKey: "synthetic-file", nodeID: "section-a", title: "A")
        state.hide(section); state.hide(section)
        XCTAssertEqual(state.hiddenSections.count, 1)
        XCTAssertTrue(state.isSubscribed(projectID: "project", fileKey: "synthetic-file", nodeID: "section-a"))
        XCTAssertTrue(state.isHidden(projectID: "project", moduleID: "synthetic-file:section-a"))
        state.unsubscribe(target().id)
        XCTAssertEqual(state.unreadCount, 1); XCTAssertTrue(state.readyNotices(at: epoch.addingTimeInterval(9999)).isEmpty)
        state.restoreHidden(section.id); XCTAssertTrue(state.hiddenSections.isEmpty)
    }
    func testNewSubscriptionDoesNotEmitHistoricalSiblingChange() throws {
        var state = WatchState(); state.subscribe(target("screen-a", kind: .screen)); try ingest(&state, workspace())
        state.subscribe(target("screen-b", kind: .screen))
        try ingest(&state, workspace(version: "v2", b: "b2"))
        XCTAssertTrue(state.notices.isEmpty)
        try ingest(&state, workspace(version: "v3", b: "b3"))
        XCTAssertEqual(state.notices.count, 1)
    }
    func testSubscriptionOrderAndReadStateRoundTrip() throws {
        var state = try changedState(); state.subscribe(target("screen-b", kind: .screen)); state.moveSubscription(target("screen-b").id, offset: -1)
        state.markAllRead(at: epoch.addingTimeInterval(200)); state.preferences.sound = true
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WatchStateStore(directory: directory); try store.save(state)
        var loaded = try store.load()
        XCTAssertEqual(loaded.subscriptions.first?.nodeID, "screen-b"); XCTAssertEqual(loaded.unreadCount, 0)
        XCTAssertTrue(loaded.preferences.sound)
        try ingest(&loaded, workspace(version: "v2", a: "a2"))
        XCTAssertEqual(loaded.notices.count, 1)
        try ingest(&loaded, workspace(version: "v3", a: "a3"), at: 300)
        XCTAssertEqual(loaded.unreadCount, 1)
    }
    func testProjectIsolationAndIdentityAreStable() throws {
        var state = WatchState(); state.subscribe(target())
        try ingest(&state, workspace(), project: "other"); try ingest(&state, workspace(version: "v2", a: "a2"), project: "other")
        XCTAssertTrue(state.notices.isEmpty)
        XCTAssertNotEqual(WatchSubscription.key(projectID: "a:b", fileKey: "c", nodeID: "d"), WatchSubscription.key(projectID: "a", fileKey: "b:c", nodeID: "d"))
    }
    func testCorruptStoreIsNotSilentlyReset() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = WatchStateStore(directory: directory); let bytes = Data("invalid".utf8); try bytes.write(to: store.url)
        XCTAssertThrowsError(try store.load()); XCTAssertEqual(try Data(contentsOf: store.url), bytes)
    }
    func testNotificationsDefaultOffAndUnsafeIntervalsNormalize() throws {
        var state = try changedState(); state.preferences.systemNotifications = false
        XCTAssertTrue(state.readyNotices(at: epoch.addingTimeInterval(9999)).isEmpty)
        var p = WatchNotificationPreferences(); p.quietDelaySeconds = -.infinity; p.cooldownSeconds = -1; p.quietStartHour = 42
        XCTAssertEqual(p.normalized().quietDelaySeconds, 120); XCTAssertEqual(p.normalized().cooldownSeconds, 60); XCTAssertEqual(p.normalized().quietStartHour, 23)
    }
}
