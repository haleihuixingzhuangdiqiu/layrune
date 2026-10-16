import AppKit
import Combine
import CryptoKit
import Foundation
import FigmaWorkbenchCore
import UserNotifications

actor WatchRepository {
    private let store: WatchStateStore
    private var state: WatchState?
    init(directory: URL) { store = WatchStateStore(directory: directory) }
    func read() throws -> WatchState {
        if let state { return state }
        let loaded = try store.load(); state = loaded; return loaded
    }
    func update(_ mutation: @Sendable (inout WatchState) throws -> Void) throws -> WatchState {
        var next = try read(); try mutation(&next); try store.save(next); state = next; return next
    }
    func setHidden(_ sections: [WatchHiddenSection], projectID: String, hidden: Bool) throws -> (WatchState, WatchHiddenBatchUndo?) {
        var next = try read()
        let undo = try next.setHidden(sections, projectID: projectID, hidden: hidden)
        if undo != nil { try store.save(next); state = next }
        return (next, undo)
    }
    func undoHidden(_ undo: WatchHiddenBatchUndo) throws -> WatchState {
        var next = try read(); try next.undoHiddenBatch(undo)
        try store.save(next); state = next; return next
    }
}

@MainActor
final class WatchController: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    @Published private(set) var state = WatchState()
    @Published var managerPresented = false
    var managerInitialTab = 0
    @Published private(set) var errorMessage: String?
    @Published private(set) var permissionMessage: String?
    @Published private(set) var saving = false
    @Published private(set) var hiddenBatchMessage: String?
    @Published private(set) var hiddenBatchUndoProjectID: String?
    private var lastHiddenBatch: WatchHiddenBatchUndo?
    private let repository: WatchRepository
    private var cancellables: Set<AnyCancellable> = []
    private var work: Task<Void, Never>?
    private var currentWorkspace = WorkspaceState()
    private var currentProjectID = ""
    private var currentProjectName = ""
    private var lastObservationKey: String?
    private struct Observation {
        let key: String
        let workspace: WorkspaceState
        let projectID: String
        let projectName: String
    }
    private var pendingObservation: Observation?
    private var observationQueued = false
    private var deliveryQueued = false
    private var authorizingNotifications = false
    private var retryAfter = Date.distantPast
    private let notifications = UNUserNotificationCenter.current()
    var revealMainWindow: (() -> Void)?

    init(directory: URL) {
        repository = WatchRepository(directory: directory)
        super.init()
        notifications.delegate = self
        enqueue { [weak self] in
            guard let self else { return }
            self.state = try await self.repository.read()
        }
        Timer.publish(every: 15, on: .main, in: .common).autoconnect().sink { [weak self] _ in self?.deliverReady() }.store(in: &cancellables)
    }
    func bind(to model: AppModel) {
        model.$state.combineLatest(model.$selectedProjectID)
            .debounce(for: .milliseconds(250), scheduler: RunLoop.main)
            .sink { [weak self, weak model] workspace, projectID in
                guard let self, let model, !projectID.isEmpty else { return }
                self.currentWorkspace = workspace; self.currentProjectID = projectID; self.currentProjectName = model.currentProjectName
                self.ingest(workspace: workspace, projectID: projectID, projectName: model.currentProjectName)
            }.store(in: &cancellables)
    }
    private func enqueue(_ action: @escaping @MainActor () async throws -> Void) {
        let previous = work
        work = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            do { try await action(); self.errorMessage = nil }
            catch let error as WatchHiddenBatchError { self.errorMessage = error.localizedDescription }
            catch { self.errorMessage = L10n.tr("订阅与通知记录未能保存，原记录已保留。", "Could not save subscriptions and notifications. Existing records were preserved.") }
        }
    }
    private func mutate(_ mutation: @escaping @Sendable (inout WatchState) throws -> Void) {
        enqueue { [weak self] in
            guard let self else { return }
            self.saving = true; defer { self.saving = false }
            self.state = try await self.repository.update(mutation)
        }
    }
    func ingest(workspace: WorkspaceState, projectID: String, projectName: String) {
        guard !workspace.snapshots.isEmpty else { return }
        let observation = [projectID] + workspace.snapshots.values.sorted(by: { $0.fileKey < $1.fileKey }).map {
            [$0.fileKey, $0.version ?? "", String($0.capturedAt.timeIntervalSince1970), $0.fingerprintFormat,
             $0.isCompleteForScope ? "complete" : "partial", $0.focusScope.isAll ? "all" : "selected",
             $0.focusScope.selectedPageIDs.sorted().joined(separator: ","), $0.focusScope.selectedRootIDs.sorted().joined(separator: ",")].joined(separator: "|")
        }
        let key = observation.joined(separator: "\n")
        guard lastObservationKey != key, pendingObservation?.key != key else { return }
        // At most one observer task and one pending snapshot are retained. UI state
        // changes with the same immutable snapshot identity do not scan the tree.
        // A burst of newly published snapshots is coalesced to its latest evidence.
        pendingObservation = Observation(key: key, workspace: workspace, projectID: projectID, projectName: projectName)
        guard !observationQueued else { return }
        observationQueued = true
        enqueue { [weak self] in
            guard let self else { return }
            defer { self.observationQueued = false }
            while let observation = self.pendingObservation {
                self.pendingObservation = nil
                guard self.lastObservationKey != observation.key else { continue }
                self.state = try await self.repository.update { value in
                    try value.ingest(workspace: observation.workspace, projectID: observation.projectID, projectName: observation.projectName)
                }
                self.lastObservationKey = observation.key
            }
        }
    }

    func hiddenModuleIDs(projectID: String) -> Set<String> {
        Set(state.hiddenSections.filter { $0.projectID == projectID }.map { "\($0.fileKey):\($0.nodeID)" })
    }
    func isHidden(_ moduleID: String, projectID: String) -> Bool { state.isHidden(projectID: projectID, moduleID: moduleID) }
    func isSubscribed(projectID: String, fileKey: String, nodeID: String) -> Bool {
        state.isSubscribed(projectID: projectID, fileKey: fileKey, nodeID: nodeID)
    }
    func toggleSubscription(projectID: String, fileKey: String, nodeID: String, title: String, kind: WatchTargetKind, projectName: String? = nil) {
        let target = WatchSubscription(projectID: projectID, projectName: projectName ?? currentProjectName,
            fileKey: fileKey, nodeID: nodeID, title: title, kind: kind)
        let workspace = currentWorkspace
        mutate { value in
            if value.isSubscribed(projectID: projectID, fileKey: fileKey, nodeID: nodeID) { value.unsubscribe(target.id) }
            else {
                value.subscribe(target)
                try value.ingest(workspace: workspace, projectID: projectID, projectName: target.projectName)
            }
        }
    }
    func unsubscribe(_ id: String) { mutate { $0.unsubscribe(id) } }
    func move(_ id: String, offset: Int) { mutate { $0.moveSubscription(id, offset: offset) } }
    func hide(_ module: ModuleRecord, projectID: String) {
        let section = WatchHiddenSection(projectID: projectID, fileKey: module.fileKey, nodeID: module.nodeID, title: module.name)
        mutateVisibility(id: section.id) { $0.hide(section) }
    }
    func restore(_ id: String) { mutateVisibility(id: id) { $0.restoreHidden(id) } }
    private func mutateVisibility(id: String, _ mutation: @escaping @Sendable (inout WatchState) throws -> Void) {
        enqueue { [weak self] in
            guard let self else { return }
            self.saving = true; defer { self.saving = false }
            self.state = try await self.repository.update(mutation)
            // A later explicit action owns this visibility, including restore→hide
            // cycles that return to the same value. Never undo across that action.
            if self.lastHiddenBatch?.changedIDs.contains(id) == true { self.clearHiddenBatchUndo() }
        }
    }
    func setHidden(modules: [ModuleRecord], projectID: String, hidden: Bool) {
        let now = Date()
        let sections = modules.map { WatchHiddenSection(projectID: projectID, fileKey: $0.fileKey, nodeID: $0.nodeID, title: $0.name, hiddenAt: now) }
        enqueue { [weak self] in
            guard let self else { return }
            self.saving = true; defer { self.saving = false }
            let (next, undo) = try await self.repository.setHidden(sections, projectID: projectID, hidden: hidden)
            self.state = next
            guard let undo else {
                self.hiddenBatchMessage = L10n.tr("所选分区已是此显示状态。", "The selected sections already use this visibility.")
                return
            }
            self.lastHiddenBatch = undo; self.hiddenBatchUndoProjectID = projectID
            self.hiddenBatchMessage = hidden
                ? L10n.tr("已隐藏 \(undo.count) 个分区，可撤销。", "Hidden \(undo.count) sections. Undo is available.")
                : L10n.tr("已恢复显示 \(undo.count) 个分区，可撤销。", "Restored \(undo.count) sections. Undo is available.")
        }
    }
    func canUndoHiddenBatch(projectID: String) -> Bool {
        lastHiddenBatch?.projectID == projectID && !saving
    }
    func undoHiddenBatch(projectID: String) {
        enqueue { [weak self] in
            guard let self, let undo = self.lastHiddenBatch, undo.projectID == projectID else { return }
            self.saving = true; defer { self.saving = false }
            self.state = try await self.repository.undoHidden(undo)
            self.clearHiddenBatchUndo()
            self.hiddenBatchMessage = L10n.tr("已撤销本次隐藏状态调整。", "Undid this visibility change.")
        }
    }
    private func clearHiddenBatchUndo() {
        lastHiddenBatch = nil; hiddenBatchUndoProjectID = nil; hiddenBatchMessage = nil
    }
    func markRead(_ id: String) { mutate { $0.markRead(id) } }
    func markAllRead() { mutate { $0.markAllRead() } }
    func updatePreferences(_ preferences: WatchNotificationPreferences) { mutate { $0.preferences = preferences.normalized() } }
    func updatePreference<T>(_ path: WritableKeyPath<WatchNotificationPreferences, T>, to value: T) {
        mutate { state in state.preferences[keyPath: path] = value; state.preferences = state.preferences.normalized() }
    }
    func snoozeHour() { mutate { $0.preferences.mutedUntil = Date().addingTimeInterval(3600) } }
    func resumeNotifications() { mutate { $0.preferences.mutedUntil = nil } }

    /// A user action is the sole path that asks macOS for notification permission.
    func setSystemNotifications(_ enabled: Bool) {
        guard enabled else { mutate { $0.preferences.systemNotifications = false }; return }
        guard !authorizingNotifications else { return }
        authorizingNotifications = true
        Task {
            defer { authorizingNotifications = false }
            do {
                let granted = try await notifications.requestAuthorization(options: [.alert, .sound, .badge])
                permissionMessage = granted ? nil : L10n.tr("系统通知未获授权。应用内未读仍会保留，可到系统设置的通知中开启。", "System notifications are not authorized. In-app unread updates remain available; enable notifications in System Settings.")
                if granted { mutate { $0.preferences.systemNotifications = true } }
            } catch { permissionMessage = L10n.tr("暂时无法请求通知授权，请稍后重试。", "Notification authorization is unavailable. Try again later.") }
        }
    }
    private func deliverReady() {
        guard Date() >= retryAfter, !deliveryQueued, state.preferences.systemNotifications else { return }
        deliveryQueued = true
        // Delivery shares the mutation queue: updates arriving while macOS accepts a
        // batch become a new batch, never disappear inside an already-sent payload.
        enqueue { [weak self] in
            guard let self else { return }
            defer { self.deliveryQueued = false }
            let settings = await self.notifications.notificationSettings()
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
            let saved = try await self.repository.read()
            let ready = saved.readyNotices(at: Date())
            guard !ready.isEmpty else { return }
            let content = UNMutableNotificationContent()
            content.title = L10n.tr("订阅变更已保存到本机", "Subscribed changes are saved locally")
            let names = Array(Set(ready.flatMap(\.targetTitles))).sorted().prefix(3).joined(separator: " · ")
            content.body = names + L10n.tr("\n共 \(ready.count) 组变更，可直接打开 Layrune 查看，无需为这批变更再次同步。", "\n\(ready.count) change groups. Review directly in Layrune; this batch needs no further sync.")
            if saved.preferences.sound { content.sound = .default }
            content.userInfo = ["figman-watch": true]
            let identifier = "figman-watch-" + SHA256.hash(data: Data(ready.flatMap(\.eventKeys).sorted().joined(separator: "\n").utf8)).map { String(format: "%02x", $0) }.joined()
            do {
                try await self.notifications.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
                let ids = Set(ready.map(\.id)); let deliveredAt = Date()
                self.state = try await self.repository.update { $0.markDelivered(ids, at: deliveredAt) }
            } catch {
                self.retryAfter = Date().addingTimeInterval(60)
                self.permissionMessage = L10n.tr("系统通知发送失败，将稍后重试；应用内未读已保留。", "System notification failed. It will retry; in-app unread updates are preserved.")
            }
        }
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void) {
        Task { @MainActor in self.managerPresented = true; self.revealMainWindow?() }
        completionHandler()
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
}
