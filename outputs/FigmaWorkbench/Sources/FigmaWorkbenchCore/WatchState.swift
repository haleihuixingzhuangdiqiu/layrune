import Foundation

public enum WatchTargetKind: String, Codable, CaseIterable, Sendable { case section, screen, canvas }

public struct WatchSubscription: Codable, Identifiable, Equatable, Sendable {
    public var id: String { Self.key(projectID: projectID, fileKey: fileKey, nodeID: nodeID) }
    public var projectID: String
    public var projectName: String
    public var fileKey: String
    public var nodeID: String
    public var title: String
    public var kind: WatchTargetKind
    public var createdAt: Date
    public init(projectID: String, projectName: String, fileKey: String, nodeID: String, title: String,
                kind: WatchTargetKind, createdAt: Date = Date()) {
        self.projectID = projectID; self.projectName = projectName; self.fileKey = fileKey
        self.nodeID = nodeID; self.title = title; self.kind = kind; self.createdAt = createdAt
    }
    public static func key(projectID: String, fileKey: String, nodeID: String) -> String {
        // Length prefixes make project/file/node identities collision free.
        [projectID, fileKey, nodeID].map { "\($0.utf8.count):\($0)" }.joined()
    }
}

public struct WatchHiddenSection: Codable, Identifiable, Equatable, Sendable {
    public var id: String { WatchSubscription.key(projectID: projectID, fileKey: fileKey, nodeID: nodeID) }
    public var projectID: String
    public var fileKey: String
    public var nodeID: String
    public var title: String
    public var hiddenAt: Date
    public init(projectID: String, fileKey: String, nodeID: String, title: String, hiddenAt: Date = Date()) {
        self.projectID = projectID; self.fileKey = fileKey; self.nodeID = nodeID; self.title = title; self.hiddenAt = hiddenAt
    }
}

public enum WatchHiddenBatchError: LocalizedError {
    case invalidSelection, changedSinceBatch
    public var errorDescription: String? {
        switch self {
        case .invalidSelection:
            return L10n.tr("隐藏范围无效，请在当前项目重新选择分区。", "The visibility selection is invalid. Select sections in the current project again.")
        case .changedSinceBatch:
            return L10n.tr("这些分区的隐藏状态已有新变化，已停止撤销，保留最新记录。", "These sections' visibility changed again. Undo stopped to preserve the latest records.")
        }
    }
}

/// An in-memory undo token owns only changed visibility records, never subscriptions,
/// notifications, or the entire watch-state snapshot.
public struct WatchHiddenBatchUndo: Sendable {
    public let projectID: String
    public let hidden: Bool
    public var count: Int { changes.count }
    public var changedIDs: Set<String> { Set(changes.map(\.id)) }
    fileprivate struct Change: Sendable {
        let id: String
        let before: WatchHiddenSection?
        let after: WatchHiddenSection?
    }
    fileprivate let changes: [Change]
    fileprivate let previousOrder: [String]
}

public struct WatchNotificationPreferences: Codable, Equatable, Sendable {
    /// System permission is requested by the app only after the user turns this on.
    public var systemNotifications = false
    public var sound = false
    public var quietDelaySeconds: TimeInterval = 120
    public var cooldownSeconds: TimeInterval = 900
    public var maxMergeSeconds: TimeInterval = 1800
    public var quietHoursEnabled = false
    public var quietStartHour = 22
    public var quietEndHour = 8
    public var mutedUntil: Date?
    public init() {}
    public func normalized() -> Self {
        var v = self
        v.quietDelaySeconds = min(900, max(30, v.quietDelaySeconds.isFinite ? v.quietDelaySeconds : 120))
        v.cooldownSeconds = min(86400, max(60, v.cooldownSeconds.isFinite ? v.cooldownSeconds : 900))
        v.maxMergeSeconds = min(86400, max(v.quietDelaySeconds, v.maxMergeSeconds.isFinite ? v.maxMergeSeconds : 1800))
        v.quietStartHour = min(23, max(0, v.quietStartHour)); v.quietEndHour = min(23, max(0, v.quietEndHour))
        return v
    }
    public func isQuiet(at date: Date, calendar: Calendar = .current) -> Bool {
        if let mutedUntil, date < mutedUntil { return true }
        guard quietHoursEnabled else { return false }
        let hour = calendar.component(.hour, from: date)
        if quietStartHour == quietEndHour { return true }
        return quietStartHour < quietEndHour ? (hour >= quietStartHour && hour < quietEndHour) : (hour >= quietStartHour || hour < quietEndHour)
    }
}

public struct WatchNotice: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var projectID: String
    public var projectName: String
    public var fileKey: String
    public var fileName: String
    public var version: String
    public var targetIDs: [String]
    public var targetTitles: [String]
    public var changedNodeIDs: Set<String>
    public var firstChangeAt: Date
    public var lastChangeAt: Date
    public var readAt: Date?
    public var deliveredAt: Date?
    public var eventKeys: Set<String>
    public var isUnread: Bool { readAt == nil }
}

private struct WatchNodeFingerprint: Codable, Sendable {
    var id: String; var parentID: String?; var pageID: String; var hash: String; var type: String; var children: [String]
    // Old stores have no per-node coverage proof. Establish their first complete
    // child-list observation quietly instead of trusting a possibly trimmed shell.
    var childrenAreComplete: Bool?
    init(_ node: SourceNode, childrenAreComplete: Bool) {
        id = node.id; parentID = node.parentID; pageID = node.pageID; hash = node.ownHash; type = node.type; children = node.children
        self.childrenAreComplete = childrenAreComplete
    }
    var sourceNode: SourceNode { SourceNode(id: id, name: "", type: type, pageID: pageID, parentID: parentID, children: children, ownHash: hash) }
}
private struct WatchFileBaseline: Codable, Sendable {
    var nodes: [String: WatchNodeFingerprint]
    var scope: FileFocusScope
    var version: String
    var fingerprintFormat: String
    var capturedAt: Date
    // `scope` is accumulated evidence, not necessarily the last observation's scope.
    var lastObservedScope: FileFocusScope?
}

/// Independent from design progress and source visibility. Hiding never deletes a
/// source, cancels a subscription, or acknowledges a notice.
public struct WatchState: Codable, Sendable {
    public private(set) var subscriptions: [WatchSubscription] = []
    public private(set) var hiddenSections: [WatchHiddenSection] = []
    public private(set) var notices: [WatchNotice] = []
    public var preferences = WatchNotificationPreferences()
    public private(set) var lastSystemDeliveryAt: Date?
    private var baselines: [String: WatchFileBaseline] = [:]
    private var initializedTargets: Set<String> = []
    public init() {}
    public var unreadCount: Int { notices.filter(\.isUnread).count }
    public func isSubscribed(projectID: String, fileKey: String, nodeID: String) -> Bool {
        subscriptions.contains { $0.id == WatchSubscription.key(projectID: projectID, fileKey: fileKey, nodeID: nodeID) }
    }
    public func isHidden(projectID: String, moduleID: String) -> Bool {
        hiddenSections.contains { $0.projectID == projectID && "\($0.fileKey):\($0.nodeID)" == moduleID }
    }
    public mutating func subscribe(_ value: WatchSubscription) {
        guard !subscriptions.contains(where: { $0.id == value.id }) else { return }
        subscriptions.append(value)
    }
    public mutating func unsubscribe(_ id: String) {
        subscriptions.removeAll { $0.id == id }; initializedTargets.remove(id)
        // Pending in-app history survives cancellation. Cancel only future external delivery
        // for notices no longer associated with any active subscription.
    }
    public mutating func moveSubscription(_ id: String, offset: Int) {
        guard let from = subscriptions.firstIndex(where: { $0.id == id }) else { return }
        let to = min(subscriptions.count - 1, max(0, from + offset))
        guard from != to else { return }
        let value = subscriptions.remove(at: from); subscriptions.insert(value, at: to)
    }
    public mutating func hide(_ value: WatchHiddenSection) {
        guard !hiddenSections.contains(where: { $0.id == value.id }) else { return }; hiddenSections.append(value)
    }
    public mutating func restoreHidden(_ id: String) { hiddenSections.removeAll { $0.id == id } }
    /// Apply one project-scoped visibility command. Existing matching states are no-ops.
    /// The caller persists the resulting state exactly once, after this returns.
    public mutating func setHidden(_ sections: [WatchHiddenSection], projectID: String, hidden: Bool) throws -> WatchHiddenBatchUndo? {
        guard !projectID.isEmpty, sections.allSatisfy({
            $0.projectID == projectID && !$0.fileKey.isEmpty && !$0.nodeID.isEmpty
        }), Set(hiddenSections.map(\.id)).count == hiddenSections.count else { throw WatchHiddenBatchError.invalidSelection }
        let current = Dictionary(uniqueKeysWithValues: hiddenSections.map { ($0.id, $0) })
        var seen: Set<String> = []
        let selected = sections.filter { seen.insert($0.id).inserted }
        let changes = selected.compactMap { section -> WatchHiddenBatchUndo.Change? in
            let before = current[section.id]
            guard hidden != (before != nil) else { return nil }
            return WatchHiddenBatchUndo.Change(id: section.id, before: before, after: hidden ? section : nil)
        }
        guard !changes.isEmpty else { return nil }
        let undo = WatchHiddenBatchUndo(projectID: projectID, hidden: hidden, changes: changes, previousOrder: hiddenSections.map(\.id))
        let changed = Set(changes.map(\.id))
        hiddenSections.removeAll { changed.contains($0.id) }
        hiddenSections.append(contentsOf: changes.compactMap(\.after))
        return undo
    }
    /// Validate every owned record before changing any. Unrelated later changes survive.
    public mutating func undoHiddenBatch(_ undo: WatchHiddenBatchUndo) throws {
        guard Set(hiddenSections.map(\.id)).count == hiddenSections.count else { throw WatchHiddenBatchError.changedSinceBatch }
        let current = Dictionary(uniqueKeysWithValues: hiddenSections.map { ($0.id, $0) })
        guard undo.changes.allSatisfy({ current[$0.id] == $0.after }) else { throw WatchHiddenBatchError.changedSinceBatch }
        let changed = undo.changedIDs
        hiddenSections.removeAll { changed.contains($0.id) }
        let priorValues = Dictionary(uniqueKeysWithValues: undo.changes.compactMap { change in change.before.map { (change.id, $0) } })
        for (position, id) in undo.previousOrder.enumerated() {
            guard let previous = priorValues[id] else { continue }
            let following = Set(undo.previousOrder.dropFirst(position + 1))
            if let index = hiddenSections.firstIndex(where: { following.contains($0.id) }) {
                hiddenSections.insert(previous, at: index)
            } else {
                let preceding = Set(undo.previousOrder.prefix(position))
                let index = hiddenSections.lastIndex(where: { preceding.contains($0.id) }).map { $0 + 1 } ?? hiddenSections.endIndex
                hiddenSections.insert(previous, at: index)
            }
        }
    }
    public mutating func markRead(_ id: String, at date: Date = Date()) {
        guard let i = notices.firstIndex(where: { $0.id == id }) else { return }; notices[i].readAt = date
    }
    public mutating func markAllRead(at date: Date = Date()) { for i in notices.indices { notices[i].readAt = date } }

    /// Observe only complete, versioned REST evidence. First observation and newly
    /// selected coverage establish baselines; they are never invented design updates.
    public mutating func ingest(workspace: WorkspaceState, projectID: String, projectName: String, now: Date = Date()) throws {
        guard !projectID.isEmpty else { return }
        for snapshot in workspace.snapshots.values.sorted(by: { $0.fileKey < $1.fileKey }) {
            let targets = subscriptions.filter { $0.projectID == projectID && $0.fileKey == snapshot.fileKey }
            guard !targets.isEmpty, snapshot.isCompleteForScope, snapshot.fingerprintFormat == "figma-rest-v1",
                  let version = snapshot.version, !version.isEmpty else { continue }
            let fileID = WatchSubscription.key(projectID: projectID, fileKey: snapshot.fileKey, nodeID: "")
            // Switching back to an older cached group is not a new remote observation.
            if let previous = baselines[fileID], snapshot.capturedAt < previous.capturedAt { continue }
            if let previous = baselines[fileID], previous.version == version, previous.lastObservedScope == snapshot.focusScope,
               targets.allSatisfy({ initializedTargets.contains($0.id) }) { continue }
            let sourceIndex = Dictionary(snapshot.nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let observedCoverage = try FocusMembership(scope: snapshot.focusScope, nodesByID: sourceIndex)
            var included: Set<String> = []; var queue = targets.map(\.nodeID)
            while let id = queue.popLast() {
                guard let node = sourceIndex[id], included.insert(id).inserted else { continue }; queue.append(contentsOf: node.children)
            }
            for target in targets {
                var cursor = sourceIndex[target.nodeID]?.parentID; var seen: Set<String> = []
                while let id = cursor, let node = sourceIndex[id], seen.insert(id).inserted {
                    included.insert(id); cursor = node.parentID
                }
            }
            let freshSource = sourceIndex.filter { included.contains($0.key) }
            let fresh = freshSource.mapValues { WatchNodeFingerprint($0, childrenAreComplete: observedCoverage.contains($0)) }
            var affected: [String: WatchSubscription] = [:]
            var changed: Set<String> = []; var eventKeys: Set<String> = []
            var confirmedRemoved: Set<String> = []
            if let previous = baselines[fileID], previous.fingerprintFormat == snapshot.fingerprintFormat {
                let previousCoverage = try FocusMembership(scope: previous.scope, nodesByID: freshSource)
                let oldSource = previous.nodes.mapValues(\.sourceNode)
                let oldObservedCoverage = try FocusMembership(scope: previous.scope, nodesByID: oldSource)
                let freshCoverage = try FocusMembership(scope: snapshot.focusScope, nodesByID: oldSource)
                for id in Set(previous.nodes.keys).union(fresh.keys).sorted() {
                    let before = previous.nodes[id], after = fresh[id]
                    // Both observations must cover this node, including absent nodes
                    // evaluated against the other observation's actual ancestry graph.
                    if let after, !observedCoverage.contains(after.sourceNode) || !previousCoverage.contains(after.sourceNode) { continue }
                    if let before, !oldObservedCoverage.contains(before.sourceNode) || !freshCoverage.contains(before.sourceNode) { continue }
                    if after == nil {
                        // A complete selected subtree can prove an internal removal.
                        // Exclusion from the watch-only index cannot prove disappearance.
                        guard before != nil, sourceIndex[id] == nil else { continue }
                        confirmedRemoved.insert(id)
                    }
                    let orderedChildrenChanged = before?.childrenAreComplete == true && after?.childrenAreComplete == true && before?.children != after?.children
                    let isCanvasMetadata = ["CANVAS", "DOCUMENT"].contains(after?.type ?? before?.type ?? "")
                    let contentChanged = !isCanvasMetadata && (before?.hash != after?.hash || before?.parentID != after?.parentID || before?.pageID != after?.pageID)
                    let presenceChanged = (before == nil) != (after == nil)
                    guard contentChanged || orderedChildrenChanged || presenceChanged else { continue }
                    let matches = targets.filter { initializedTargets.contains($0.id) &&
                        (Self.contains(id, target: $0, nodes: fresh) || Self.contains(id, target: $0, nodes: previous.nodes)) }
                    guard !matches.isEmpty else { continue }
                    matches.forEach { affected[$0.id] = $0 }
                    changed.insert(id)
                    // Include version so a genuine later A→B→A→B transition remains observable.
                    let childOrder = orderedChildrenChanged ? String(decoding: try JSONEncoder().encode([before!.children, after!.children]), as: UTF8.self) : ""
                    eventKeys.insert(Importer.digest([fileID, version, id, before?.hash ?? "absent", after?.hash ?? "absent",
                        before?.parentID ?? "", after?.parentID ?? "", before?.pageID ?? "", after?.pageID ?? "", childOrder].joined(separator: "\n")))
                }
            }
            // Keep comparison evidence outside the current loaded scope. Returning to
            // an earlier group can detect a later real edit without treating absence
            // during the intervening scope switch as a removal.
            var retained = snapshot.isComplete ? [:] : (baselines[fileID]?.nodes ?? [:])
            for id in confirmedRemoved { retained.removeValue(forKey: id) }
            for (id, node) in fresh {
                // A partial page/document shell must not replace prior complete
                // ordering evidence merely because the aggregate scope says `.all`.
                if node.childrenAreComplete != true, retained[id] != nil { continue }
                retained[id] = node
            }
            let knownScope = Self.union(baselines[fileID]?.scope, snapshot.focusScope)
            baselines[fileID] = WatchFileBaseline(nodes: retained, scope: knownScope, version: version,
                fingerprintFormat: snapshot.fingerprintFormat, capturedAt: snapshot.capturedAt, lastObservedScope: snapshot.focusScope)
            for target in targets where fresh[target.nodeID] != nil { initializedTargets.insert(target.id) }
            guard !eventKeys.isEmpty else { continue }
            let existingKeys = notices.filter { $0.projectID == projectID && $0.fileKey == snapshot.fileKey }
                .reduce(into: Set<String>()) { $0.formUnion($1.eventKeys) }
            eventKeys.subtract(existingKeys)
            guard !eventKeys.isEmpty else { continue }
            let orderedTargets = subscriptions.filter { affected[$0.id] != nil }
            if let i = notices.lastIndex(where: { $0.projectID == projectID && $0.fileKey == snapshot.fileKey && $0.deliveredAt == nil && $0.readAt == nil }) {
                notices[i].changedNodeIDs.formUnion(changed); notices[i].eventKeys.formUnion(eventKeys)
                notices[i].lastChangeAt = now; notices[i].version = version
                let ids = Set(notices[i].targetIDs).union(orderedTargets.map(\.id))
                let ordered = subscriptions.filter { ids.contains($0.id) }
                notices[i].targetIDs = ordered.map(\.id); notices[i].targetTitles = ordered.map(\.title)
            } else {
                notices.append(WatchNotice(id: UUID().uuidString, projectID: projectID, projectName: projectName,
                    fileKey: snapshot.fileKey, fileName: snapshot.name, version: version,
                    targetIDs: orderedTargets.map(\.id), targetTitles: orderedTargets.map(\.title), changedNodeIDs: changed,
                    firstChangeAt: now, lastChangeAt: now, readAt: nil, deliveredAt: nil, eventKeys: eventKeys))
            }
        }
    }
    private static func union(_ previous: FileFocusScope?, _ next: FileFocusScope) -> FileFocusScope {
        guard let previous else { return next }
        if previous.isAll || next.isAll { return .all }
        return .selected(pageIDs: previous.selectedPageIDs.union(next.selectedPageIDs), rootIDs: previous.selectedRootIDs.union(next.selectedRootIDs))
    }
    private static func contains(_ nodeID: String, target: WatchSubscription, nodes: [String: WatchNodeFingerprint]) -> Bool {
        guard let node = nodes[nodeID] else { return false }
        if target.kind == .canvas { return node.pageID == target.nodeID || node.id == target.nodeID }
        var cursor: String? = nodeID; var seen: Set<String> = []
        while let id = cursor, seen.insert(id).inserted {
            if id == target.nodeID { return true }; cursor = nodes[id]?.parentID
        }
        return false
    }
    public func readyNotices(at now: Date, calendar: Calendar = .current) -> [WatchNotice] {
        let p = preferences.normalized()
        guard p.systemNotifications, !p.isQuiet(at: now, calendar: calendar),
              lastSystemDeliveryAt.map({ now.timeIntervalSince($0) >= p.cooldownSeconds }) ?? true else { return [] }
        let active = Set(subscriptions.map(\.id))
        return notices.filter { notice in
            notice.readAt == nil && notice.deliveredAt == nil && !active.isDisjoint(with: notice.targetIDs) &&
            (now.timeIntervalSince(notice.lastChangeAt) >= p.quietDelaySeconds || now.timeIntervalSince(notice.firstChangeAt) >= p.maxMergeSeconds)
        }
    }
    public mutating func markDelivered(_ ids: Set<String>, at now: Date) {
        guard !ids.isEmpty else { return }
        for i in notices.indices where ids.contains(notices[i].id) { notices[i].deliveredAt = now }
        lastSystemDeliveryAt = now
    }
}

public struct WatchStateStore: Sendable {
    public let url: URL
    public init(directory: URL) { url = directory.appendingPathComponent("watch-state.json") }
    public func load() throws -> WatchState {
        guard FileManager.default.fileExists(atPath: url.path) else { return WatchState() }
        return try JSONDecoder().decode(WatchState.self, from: Data(contentsOf: url))
    }
    public func save(_ state: WatchState) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(state).write(to: url, options: .atomic)
    }
}
