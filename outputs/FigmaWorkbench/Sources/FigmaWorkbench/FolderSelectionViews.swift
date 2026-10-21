import AppKit
import SwiftUI
import FigmaWorkbenchCore

/// Mixed selection exposes separate actions so folder status never cascades to members.
struct WorkspaceSelectionContextActions: View {
    let modules: [ModuleRecord]
    let folders: [SectionFolder]
    let presentation: SectionPresentation
    var body: some View {
        if !folders.isEmpty && !modules.isEmpty {
            Text(L10n.tr("已选 \(folders.count) 个文件夹 · \(modules.count) 个分区", "\(folders.count) folders · \(modules.count) sections selected"))
            Menu(L10n.tr("文件夹（\(folders.count)）", "Folders (\(folders.count))")) {
                FolderSelectionContextActions(folders: folders)
            }
            Menu(L10n.tr("分区（\(modules.count)）", "Sections (\(modules.count))")) {
                SectionSelectionContextActions(modules: modules, presentation: presentation)
            }
        } else if !folders.isEmpty {
            FolderSelectionContextActions(folders: folders)
        } else if !modules.isEmpty {
            SectionSelectionContextActions(modules: modules, presentation: presentation)
        }
    }
}

struct FolderSelectionContextActions: View {
    let folders: [SectionFolder]
    @EnvironmentObject private var model: AppModel
    private var scopedIDs: [String] {
        let ids = Set(folders.map(\.id))
        return model.visibleFolders.map(\.id).filter { ids.contains($0) }
    }
    var body: some View {
        Text(L10n.tr("已选 \(scopedIDs.count) 个文件夹", "\(scopedIDs.count) folders selected"))
        FolderBatchStatusMenu(ids: folders.map(\.id))
        Menu(L10n.tr("排序", "Reorder")) {
            Button(L10n.tr("移到最前", "Move to start")) { move(end: false) }
            Button(L10n.tr("移到最后", "Move to end")) { move(end: true) }
        }.disabled(scopedIDs.isEmpty || model.isBusy)
        if model.folderBatchUndoAvailable {
            Divider()
            Button(L10n.tr("撤销文件夹操作", "Undo folder action")) { model.undoFolderBatch() }
                .disabled(model.isBusy)
        }
    }
    private func move(end: Bool) {
        guard !model.isBusy, !scopedIDs.isEmpty else { return }
        let ids = scopedIDs
        let selected = Set(ids)
        let before = end ? nil : model.visibleFolders.first { !selected.contains($0.id) }?.id
        model.reorderFolders(ids: ids, beforeID: before)
    }
}

struct FolderBatchStatusMenu: View {
    let ids: [String]
    @EnvironmentObject private var model: AppModel
    var body: some View {
        Menu {
            ForEach(sectionStatuses) { status in
                Button {
                    let visible = Set(model.visibleFolders.map(\.id))
                    model.batchSetFolderStatus(ids: ids.filter { visible.contains($0) }, status: status)
                } label: { Label(status.title, systemImage: sectionStatusIcon(status)) }
            }
        } label: { Label(L10n.tr("文件夹状态", "Folder status"), systemImage: "folder.badge.gearshape") }
        .disabled(ids.isEmpty || model.isBusy).fixedSize()
        .help(L10n.tr("只修改所选文件夹，内部成员进度保留", "Changes selected folders only; member progress stays unchanged"))
    }
}

struct SelectableFolderCard: View {
    let folder: SectionFolder
    let detail: String
    let reviewCount: Int
    var selected = false
    var selectionMode = false
    var targeted = false
    var disabled = false
    var previewOnly = false
    var coordinates: SectionCanvasCoordinates?
    var onClick: ((NSEvent.ModifierFlags) -> Void)?
    var onContext: (() -> Void)?
    var onDrag: ((CGPoint, CGPoint) -> Void)?
    var onEnd: ((CGPoint) -> Void)?
    var onCancel: (() -> Void)?
    var actions: AnyView = AnyView(EmptyView())
    @EnvironmentObject private var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Button { onClick?(NSEvent.modifierFlags) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "folder.fill").font(.system(size: 28)).foregroundStyle(FigmanStyle.accent)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(folder.title).font(.system(size: 15, weight: .semibold)).lineLimit(2)
                            Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityLabel(L10n.tr("打开文件夹 \(folder.title)", "Open folder \(folder.title)"))
                    .overlay { pointer() }
                if !previewOnly {
                    Button { onClick?(NSEvent.modifierFlags.union(.command)) } label: {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 22)).foregroundStyle(selected ? FigmanStyle.accent : .secondary)
                            .frame(width: 30, height: 30)
                    }.buttonStyle(.plain)
                        .accessibilityLabel(selected ? L10n.tr("取消选择文件夹 \(folder.title)", "Deselect folder \(folder.title)") : L10n.tr("选择文件夹 \(folder.title)", "Select folder \(folder.title)"))
                }
            }
            HStack {
                if previewOnly || selectionMode { SectionStatusBadge(status: folder.status) }
                else { SectionFolderStatusMenu(folder: folder) }
                Spacer(minLength: 4)
                Image(systemName: "line.3.horizontal").frame(width: 28, height: 26)
                    .foregroundStyle(.secondary).background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
                    .overlay { pointer(dragOnly: true) }
                    .accessibilityLabel(L10n.tr("拖动文件夹 \(folder.title)", "Drag folder \(folder.title)"))
                if !previewOnly {
                    Menu { actions } label: { Image(systemName: "ellipsis").frame(width: 25, height: 24) }
                        .menuStyle(.borderlessButton).fixedSize()
                        .accessibilityLabel(L10n.tr("管理文件夹 \(folder.title)", "Manage folder \(folder.title)"))
                }
            }
            if reviewCount > 0 {
                if selectionMode || previewOnly { reviewLabel }
                else {
                    SectionFolderReviewMenu(folder: folder, count: reviewCount)
                        .menuStyle(.borderlessButton).font(.system(size: 12, weight: .semibold)).foregroundStyle(.orange)
                        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
                }
            }
        }.padding(16).frame(maxWidth: .infinity, minHeight: 114, alignment: .topLeading)
            .background(targeted || selected ? FigmanStyle.selection : Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected || targeted ? FigmanStyle.accent : Color.secondary.opacity(0.18), lineWidth: selected || targeted ? 2 : 1))
            .allowsHitTesting(!previewOnly)
            .contextMenu { if !previewOnly { actions } }
            .disabled(disabled)
            .accessibilityValue(selected ? L10n.tr("已选中", "Selected") : L10n.tr("未选中", "Not selected"))
    }
    private var reviewLabel: some View {
        Label(L10n.tr("\(reviewCount) 项待复核", "\(reviewCount) need review"), systemImage: "arrow.triangle.branch")
            .font(.system(size: 12, weight: .semibold)).foregroundStyle(.orange)
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
    }
    @ViewBuilder private func pointer(dragOnly: Bool = false) -> some View {
        if let coordinates, !previewOnly {
            SectionPointerSurface(coordinates: coordinates, enabled: !disabled, dragOnly: dragOnly, contextClick: onContext,
                click: { onClick?($0) }, dragChanged: { onDrag?($0, $1) },
                dragEnded: { onEnd?($0) }, dragCancelled: { onCancel?() })
                .accessibilityHidden(true)
        }
    }
}
