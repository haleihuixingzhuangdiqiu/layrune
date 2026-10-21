import SwiftUI
import FigmaWorkbenchCore

/// A context click on a selected card targets the visible selection in display order.
/// A click elsewhere targets only that card; stale or filtered IDs never participate.
enum SectionContextSelection {
    static func ids(clickedID: String, selectedIDs: Set<String>, visibleIDs: [String]) -> [String] {
        guard !clickedID.isEmpty, visibleIDs.contains(clickedID) else { return [] }
        guard selectedIDs.contains(clickedID) else { return [clickedID] }
        var seen: Set<String> = []
        return visibleIDs.filter { !$0.isEmpty && selectedIDs.contains($0) && seen.insert($0).inserted }
    }
}

struct SectionSelectionContextActions: View {
    let modules: [ModuleRecord]
    let presentation: SectionPresentation
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var watch: WatchController

    private var busy: Bool { model.isBusy || watch.saving }
    private var visibleModules: [ModuleRecord] {
        presentation == .overview ? model.modules : sectionStatuses.flatMap { model.orderedModules(status: $0) }
    }
    private var scopedModules: [ModuleRecord] {
        let selected = Set(modules.map(\.id))
        var seen: Set<String> = []
        return visibleModules.filter { selected.contains($0.id) && seen.insert($0.id).inserted }
    }

    var body: some View {
        let selected = scopedModules
        Group {
            Button(L10n.tr("已选 \(selected.count) 个分区", "\(selected.count) sections selected")) { }
                .disabled(true)
            Divider()
            selectionActions(selected).disabled(selected.isEmpty)
            if model.sectionBatchUndoAvailable || watch.canUndoHiddenBatch(projectID: model.selectedProjectID) {
                Divider()
                if model.sectionBatchUndoAvailable {
                    Button {
                        guard !busy else { return }
                        model.undoSectionBatch()
                    } label: { Label(L10n.tr("撤销批量操作", "Undo batch"), systemImage: "arrow.uturn.backward") }
                }
                if watch.canUndoHiddenBatch(projectID: model.selectedProjectID) {
                    Button {
                        guard !busy else { return }
                        watch.undoHiddenBatch(projectID: model.selectedProjectID)
                    } label: { Label(L10n.tr("撤销隐藏或恢复", "Undo hide or restore"), systemImage: "arrow.uturn.backward.circle") }
                }
            }
        }.disabled(busy)
    }

    @ViewBuilder private func selectionActions(_ selected: [ModuleRecord]) -> some View {
        let pending = model.pendingReviewIDs(in: selected.map(\.id))
        if !pending.isEmpty {
            Menu(L10n.tr("复核所选（\(pending.count)）", "Review selected (\(pending.count))")) {
                SectionReviewDecisionActions { model.batchAcknowledge(ids: pending, needsWork: $0) }
            }
            Divider()
        }
        Menu {
            ForEach(sectionStatuses) { status in
                Button {
                    perform { model.batchSetStatus(ids: $0.map(\.id), status: status) }
                } label: { Label(status.title, systemImage: sectionStatusIcon(status)) }
            }
        } label: { Label(L10n.tr("修改状态", "Set status"), systemImage: "circle.lefthalf.filled") }
        Button {
            perform {
                model.folderSheet = .init(kind: .move, projectID: model.selectedProjectID, sectionIDs: $0.map(\.id))
            }
        } label: { Label(L10n.tr("归档到文件夹…", "Move to folder…"), systemImage: "folder.badge.plus") }
        Button {
            perform { watch.setHidden(modules: $0, projectID: model.selectedProjectID, hidden: model.filter != .hidden) }
        } label: {
            Label(model.filter == .hidden ? L10n.tr("恢复显示", "Unhide") : L10n.tr("隐藏", "Hide"),
                  systemImage: model.filter == .hidden ? "eye" : "eye.slash")
        }
        Divider()
        Menu {
            ForEach(sectionPlatformTags, id: \.id) { tag in
                Menu(tag.title) {
                    Button(L10n.tr("添加标签", "Add tag")) {
                        perform { model.batchSetPlatformTag(ids: $0.map(\.id), tag: tag.id, enabled: true) }
                    }
                    Button(L10n.tr("移除标签", "Remove tag")) {
                        perform { model.batchSetPlatformTag(ids: $0.map(\.id), tag: tag.id, enabled: false) }
                    }
                }
            }
        } label: { Label(L10n.tr("平台", "Platforms"), systemImage: "tag") }
        Menu {
            Button(L10n.tr("关注所选分区", "Star selected")) {
                perform { model.batchSetStarred(ids: $0.map(\.id), starred: true) }
            }
            Button(L10n.tr("取消关注", "Unstar selected")) {
                perform { model.batchSetStarred(ids: $0.map(\.id), starred: false) }
            }
        } label: { Label(L10n.tr("关注", "Star"), systemImage: "star") }
        Menu {
            Button(L10n.tr("移到最前", "Move to start")) { moveToEdge(end: false) }
            Button(L10n.tr("移到最后", "Move to end")) { moveToEdge(end: true) }
        } label: { Label(L10n.tr("排序", "Reorder"), systemImage: "arrow.up.arrow.down") }
        .disabled(presentation == .board && Set(selected.map { model.status(for: $0) }).count > 1)
        .help(L10n.tr("看板内仅支持同一状态列排序，跨列请修改状态或拖动。", "Reorder within one status column. Change status or drag to move across columns."))
        Divider()
        Button {
            perform {
                guard $0.count <= 20 else { return }
                model.presentAIOrganization(modules: $0, preselectAll: true)
            }
        } label: { Label(L10n.tr("AI 整理…", "Organize with AI…"), systemImage: "sparkles") }
        .disabled(selected.count > 20)
        .help(L10n.tr("每次最多 20 个分区，生成后先对比确认。", "Up to 20 sections per batch. Review changes before applying."))
    }

    private func perform(_ action: ([ModuleRecord]) -> Void) {
        guard !busy else { return }
        let current = scopedModules
        guard !current.isEmpty else { return }
        action(current)
    }

    private func moveToEdge(end: Bool) {
        perform { selected in
            let ids = selected.map(\.id), selectedIDs = Set(ids)
            if presentation == .overview {
                let before = end ? nil : visibleModules.first { !selectedIDs.contains($0.id) }?.id
                model.reorderModules(ids: ids, beforeID: before)
            } else {
                guard let first = selected.first else { return }
                let status = model.status(for: first)
                guard selected.allSatisfy({ model.status(for: $0) == status }) else { return }
                let before = end ? nil : model.orderedModules(status: status).first { !selectedIDs.contains($0.id) }?.id
                model.moveModules(ids: ids, to: status, beforeID: before)
            }
        }
    }
}

/// Shared wording for card, selection and explicit folder review scopes.
struct SectionReviewDecisionActions: View {
    let acknowledge: (Bool) -> Void
    var body: some View {
        Button { acknowledge(false) } label: {
            Label(L10n.tr("确认无影响（保留进度）", "No impact (keep status)"), systemImage: "checkmark.circle")
        }
        Button { acknowledge(true) } label: {
            Label(L10n.tr("需要修改（设为进行中）", "Needs changes (set in progress)"), systemImage: "pencil.circle")
        }
    }
}
