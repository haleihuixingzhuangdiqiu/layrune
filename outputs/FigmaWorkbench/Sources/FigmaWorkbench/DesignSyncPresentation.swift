import Foundation
import FigmaWorkbenchCore

/// Derive transport feedback from facts, never transient log messages or unread counts.
struct DesignSyncPresentation: Equatable {
    enum State: Equatable { case empty, checking, syncing, cancelling, authorization, pending, checkIncomplete, incomplete, failed, cancelled, synced, checked, cached }
    enum Action: Equatable { case none, authorize, sync, check }
    let state: State
    let title: String
    let detail: String
    let symbol: String
    let action: Action
    let needsAttention: Bool

    init(hasSources: Bool, active: DesignSyncOperation?, cancelling: Bool,
         hasCredential: Bool, needsUnlock: Bool, pendingRemote: Int,
         incompleteFiles: Int, hasCheckpoint: Bool, record: DesignSyncRecord,
         mode: FigmaBackgroundMode) {
        func result(_ state: State, _ title: String, _ english: String, _ detail: String, _ detailEnglish: String,
                    _ symbol: String, _ action: Action = .none, _ attention: Bool = false) -> Self {
            Self(state: state, title: L10n.tr(title, english), detail: L10n.tr(detail, detailEnglish), symbol: symbol, action: action, needsAttention: attention)
        }
        if let active {
            if cancelling {
                self = result(.cancelling, "正在取消", "Cancelling", "已完成的批次会保留，请稍候。", "Completed batches will be preserved. Please wait.", "hourglass")
            } else if active == .checking {
                self = result(.checking, "正在检查远端版本", "Checking remote versions", "本次只检查版本，不下载设计内容。", "This checks versions only, without downloading design content.", "arrow.clockwise")
            } else {
                self = result(.syncing, "正在同步设计内容", "Syncing design content", "完成后会显示可直接查看的本地变更，无需重复点击同步。", "Local changes will be ready to review when complete. No need to sync again.", "arrow.triangle.2.circlepath")
            }
        } else if !hasSources {
            self = result(.empty, "尚未导入设计", "No designs imported", "导入后可在这里查看同步状态。", "Import designs to see their sync status here.", "tray")
        } else if !hasCredential {
            self = result(.authorization, needsUnlock ? "同步待授权确认" : "尚未连接 Figma", needsUnlock ? "Sync needs authorization" : "Figma is not connected",
                          "本机已保存的设计和变更可直接查看；继续同步需要确认 Figma 授权。", "Saved designs and changes remain available. Authorize Figma to continue syncing.", "lock", .authorize, pendingRemote > 0 || hasCheckpoint || incompleteFiles > 0)
        } else if record.lastOutcome == .failed || record.lastOutcome == .cancelled {
            let failed = record.lastOutcome == .failed
            let check = record.lastOperation == .checking
            self = result(failed ? .failed : .cancelled,
                          check ? (failed ? "上次检查失败" : "上次检查已取消") : (failed ? "上次同步失败" : "上次同步已取消"),
                          check ? (failed ? "Last check failed" : "Last check cancelled") : (failed ? "Last sync failed" : "Last sync cancelled"),
                          "已有设计保留，尚未确认远端内容已完整同步。可重试；下方本地变更仍可查看。", "Saved designs are preserved. Complete synchronization is unconfirmed. Retry, or review existing local changes below.",
                          failed ? "exclamationmark.triangle" : "pause.circle", check && pendingRemote == 0 && incompleteFiles == 0 && !hasCheckpoint ? .check : .sync, true)
        } else if record.lastOutcome == .incomplete && record.lastOperation == .checking && incompleteFiles == 0 && !hasCheckpoint && pendingRemote == 0 {
            self = result(.checkIncomplete, "版本检查尚未完成", "Version check is incomplete", "部分文件没有返回有效版本，不能确认远端是否有更新。已有设计仍可查看，请重新检查。", "Some files returned no usable version, so remote updates are unconfirmed. Saved designs remain available; check again.", "questionmark.circle", .check, true)
        } else if incompleteFiles > 0 || hasCheckpoint || (record.lastOutcome == .incomplete && record.lastOperation == .syncing) {
            self = result(.incomplete, "设计内容尚未同步完整", "Design sync is incomplete", "已下载批次已保留，继续同步才能确认全部变更。", "Downloaded batches are saved. Resume syncing to identify all changes.", "arrow.clockwise.circle", .sync, true)
        } else if pendingRemote > 0 {
            let detail = mode == .fullSync ? "当前显示已有设计；下次自动同步会尝试下载，也可现在同步。" : "当前仅保存了旧版设计，需要点击「同步最新设计」下载新内容。"
            self = result(.pending, "\(pendingRemote) 个文件有新版本 · 尚未同步", "\(pendingRemote) files have new versions · Not synced", detail,
                          mode == .fullSync ? "Showing saved designs. The next automatic sync will try to download updates, or sync now." : "Showing previously saved designs. Choose Sync latest designs to download new content.", "arrow.down.circle", .sync, true)
        } else if record.lastOutcome == .succeeded && record.lastOperation == .checking {
            self = result(.checked, "检查完成 · 未发现新版本", "Checked · No new versions found", "本次只核对版本；最近完整同步时间见下方。预览图片按需加载。", "This checked versions only. The last complete sync is shown below. Previews load on demand.", "checkmark.circle", .sync)
        } else if record.lastSyncedAt != nil {
            self = result(.synced, "设计内容已同步到本机", "Design content is saved locally", "可直接查看设计与变更，无需为这批内容再次同步。预览图片按需加载。", "Review designs and changes directly. This batch needs no further sync. Previews load on demand.", "checkmark.icloud", .sync)
        } else {
            self = result(.cached, "本地设计可浏览", "Saved designs are available", "当前范围尚无完整同步记录；可查看已有资料，或同步以确认远端版本。", "No complete sync receipt exists for this scope. Browse saved material, or sync to verify the remote version.", "externaldrive", .sync)
        }
    }

    private init(state: State, title: String, detail: String, symbol: String, action: Action, needsAttention: Bool) {
        self.state = state; self.title = title; self.detail = detail; self.symbol = symbol; self.action = action; self.needsAttention = needsAttention
    }
    var actionTitle: String {
        switch action {
        case .none: return ""
        case .authorize: return L10n.tr("确认 Figma 授权", "Authorize Figma")
        case .sync: return state == .incomplete ? L10n.tr("继续同步", "Resume sync") : L10n.tr("同步最新设计", "Sync latest designs")
        case .check: return L10n.tr("重新检查", "Check again")
        }
    }
}

extension FigmaBackgroundMode {
    var clearTitle: String {
        switch self {
        case .manual: return L10n.tr("手动同步", "Manual sync")
        case .checkOnly: return L10n.tr("仅检查更新 · 需手动同步", "Check only · Sync manually")
        case .fullSync: return L10n.tr("检查并自动同步", "Check and automatically sync")
        }
    }
    var userExplanation: String {
        switch self {
        case .manual: return L10n.tr("需要时点击「同步」，不会自动检查或下载新设计。", "Click Sync when needed. New designs are not checked or downloaded automatically.")
        case .checkOnly: return L10n.tr("定期检查版本，有更新时提醒你点击「同步最新设计」；不会自动下载新内容。", "Versions are checked periodically. When updates appear, choose Sync latest designs to download them.")
        case .fullSync: return L10n.tr("定期检查并下载变化的设计内容；完成后直接查看变更即可。", "Changed design content is checked and downloaded periodically. Review changes directly when done.")
        }
    }
}

extension AppModel {
    var designSyncPresentation: DesignSyncPresentation {
        DesignSyncPresentation(hasSources: hasDesignSyncSources, active: activeSyncOperation, cancelling: syncCancelling,
            hasCredential: hasCredential, needsUnlock: credentialNeedsUnlock, pendingRemote: pendingRemoteUpdateCount,
            incompleteFiles: incompleteSyncFileCount, hasCheckpoint: !pendingSyncCheckpoints.isEmpty,
            record: syncStatusRecord, mode: requestSettings.backgroundMode)
    }
    func performSyncPresentationAction() {
        switch designSyncPresentation.action {
        case .none: break
        case .authorize: connectionPresented = true
        case .sync: Task { await syncNow() }
        case .check: Task { await checkRemoteUpdates() }
        }
    }
}
