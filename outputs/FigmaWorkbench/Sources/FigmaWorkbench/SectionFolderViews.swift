import SwiftUI
import FigmaWorkbenchCore

struct SectionFolderSheetRequest: Identifiable {
    enum Kind { case create, rename, members, associations, move }
    let id = UUID()
    let kind: Kind
    let projectID: String
    var folder: SectionFolder?
    var sectionIDs: [String] = []
}

struct SectionFolderSheet: View {
    @EnvironmentObject var model: AppModel
    let request: SectionFolderSheetRequest
    var body: some View {
        Group {
            switch request.kind {
            case .create, .rename:
                FolderNameEditor(request: request)
            case .members:
                SectionAssociationPicker(title: L10n.tr("管理文件夹成员", "Manage folder members"), initialIDs: request.folder?.sectionIDs ?? [], allowsProjectWide: false) { ids in
                    guard let folder = request.folder else { throw CancellationError() }
                    try model.saveFolderMembers(id: folder.id, members: ids, projectID: request.projectID)
                }
            case .associations:
                FolderAssociationSheet(request: request)
            case .move:
                FolderMoveSheet(request: request)
            }
        }
    }
}

private struct FolderNameEditor: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let request: SectionFolderSheetRequest
    @State private var title = ""
    @State private var error: String?
    @FocusState private var focused: Bool
    private var isGrouping: Bool { request.kind == .create && request.sectionIDs.count >= 2 }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(isGrouping ? L10n.tr("合并到文件夹", "Group into folder") : request.kind == .create ? L10n.tr("新建分区文件夹", "New section folder") : L10n.tr("重命名文件夹", "Rename folder")).font(.title2.bold())
            TextField(L10n.tr("例如：登录与账号安全", "For example: Sign-in & account security"), text: $title).textFieldStyle(.roundedBorder).focused($focused)
            if request.kind == .create {
                Text(L10n.tr("收纳 \(request.sectionIDs.count) 个分区；保留各自的预览和开发进度。", "Group \(request.sectionIDs.count) sections while preserving their previews and progress.")).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text(L10n.tr("仅在本机归组，Figma 原稿及已有 PRD、需求关联保持不变。", "Local organization only; Figma designs and existing PRD and requirement links stay unchanged.")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button(L10n.tr("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(isGrouping ? L10n.tr("合并到文件夹", "Group into folder") : L10n.tr("保存", "Save")) {
                    do {
                        try model.saveFolderName(id: request.folder?.id, title: title, members: request.sectionIDs, projectID: request.projectID)
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.buttonStyle(FigmanPrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.isBusy)
            }
        }.padding(26).frame(width: 480)
            .onAppear { title = request.folder?.title ?? ""; focused = true }
    }
}

struct MoveSectionsToFolderMenu: View {
    @EnvironmentObject var model: AppModel
    let ids: [String]
    var body: some View {
        Button {
            model.folderSheet = .init(kind: .move, projectID: model.selectedProjectID, sectionIDs: ids)
        } label: { Label(L10n.tr("移入文件夹…", "Move to folder…"), systemImage: "folder.badge.plus") }
            .disabled(ids.isEmpty || model.isBusy).fixedSize()
    }
}

private struct FolderMoveSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let request: SectionFolderSheetRequest
    @State private var query = ""
    @State private var selectedID: String?
    @State private var newName = ""
    @State private var error: String?
    private var folders: [SectionFolder] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.sectionFolders.filter { term.isEmpty || $0.title.localizedCaseInsensitiveContains(term) }
    }
    private var canMoveOut: Bool { model.sectionFolders.contains { !Set($0.sectionIDs).isDisjoint(with: request.sectionIDs) } }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.tr("移动 \(request.sectionIDs.count) 个分区", "Move \(request.sectionIDs.count) sections")).font(.title2.bold())
            Text(L10n.tr("移入后从总览收起，打开文件夹查看。进度与关联保留。", "Filed sections stay inside the folder. Progress and links are preserved."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField(L10n.tr("搜索文件夹", "Search folders"), text: $query).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(folders) { folder in
                        Button { selectedID = folder.id; newName = "" } label: {
                            HStack(spacing: 10) {
                                Image(systemName: selectedID == folder.id ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selectedID == folder.id ? FigmanStyle.accent : .secondary)
                                Image(systemName: "folder")
                                Text(folder.title).lineLimit(2)
                                Spacer()
                                Text(L10n.tr("\(folder.sectionIDs.count) 项", "\(folder.sectionIDs.count) items")).foregroundStyle(.secondary)
                            }.padding(12).contentShape(Rectangle())
                                .background(selectedID == folder.id ? FigmanStyle.selection : Color.secondary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                        }.buttonStyle(.plain).accessibilityLabel(L10n.tr("选择文件夹 \(folder.title)", "Choose folder \(folder.title)"))
                            .accessibilityValue(selectedID == folder.id ? L10n.tr("已选择", "Selected") : "")
                    }
                    if folders.isEmpty {
                        Text(model.sectionFolders.isEmpty ? L10n.tr("还没有文件夹，可在下方新建。", "No folders yet. Create one below.") : L10n.tr("没有匹配的文件夹", "No matching folders"))
                            .foregroundStyle(.secondary).padding(18)
                    }
                }
            }.frame(height: 220)
            if newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let selectedID, let folder = model.sectionFolders.first(where: { $0.id == selectedID }) {
                Text(L10n.tr("移入：\(folder.title)", "Destination: \(folder.title)")).font(.callout.weight(.medium)).lineLimit(2)
            }
            Divider()
            HStack {
                TextField(L10n.tr("新文件夹名称", "New folder name"), text: $newName).textFieldStyle(.roundedBorder)
                Button(L10n.tr("新建并移入", "Create & move")) {
                    createFolder()
                }.disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.isBusy)
            }
            if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button(L10n.tr("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.tr("移出文件夹", "Move out")) { move(nil) }.disabled(!canMoveOut || model.isBusy)
                Spacer()
                Button(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? L10n.tr("移入所选文件夹", "Move to selected folder") : L10n.tr("新建并移入", "Create & move")) {
                    if newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { move(selectedID) } else { createFolder() }
                }
                    .buttonStyle(FigmanPrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                    .disabled((selectedID == nil && newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) || model.isBusy)
            }
        }.padding(24).frame(width: 540)
    }
    private func createFolder() {
        do {
            try model.saveFolderName(id: nil, title: newName, members: request.sectionIDs, projectID: request.projectID)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
    private func move(_ id: String?) {
        guard request.projectID == model.selectedProjectID else { return }
        if model.moveToFolder(ids: request.sectionIDs, folderID: id) { dismiss() }
        else { error = model.errorMessage ?? L10n.tr("移动未完成，请重试。", "Move failed. Try again.") }
    }
}

struct SectionFolderStatusMenu: View {
    @EnvironmentObject var model: AppModel
    let folder: SectionFolder
    var body: some View {
        Menu {
            ForEach(sectionStatuses) { status in
                Button { model.setFolderStatus(status, folderID: folder.id) } label: {
                    Label(status.title, systemImage: folder.status == status ? "checkmark" : sectionStatusIcon(status))
                }
            }
        } label: { SectionStatusBadge(status: folder.status, filled: false) }
            .fixedSize().disabled(model.isBusy)
            .accessibilityLabel(L10n.tr("文件夹状态：\(folder.title)，\(folder.status.title)", "Folder status: \(folder.title), \(folder.status.title)"))
            .help(L10n.tr("只修改文件夹整体状态，成员进度单独管理", "Changes the folder status only; member progress is managed separately"))
    }
}

struct SectionFolderActions: View {
    @EnvironmentObject var model: AppModel
    let folder: SectionFolder
    var body: some View {
        Button { model.exportAIContext(for: folder) } label: { Label(L10n.tr("导出给 AI", "Export for AI"), systemImage: "square.and.arrow.up") }
            .disabled(model.isBusy || model.exportPhase != nil || model.authorizingFeature || folder.sectionIDs.isEmpty)
        Button(L10n.tr("关联 PRD / 需求…", "Link PRDs / requirement…")) { present(.associations) }
            .disabled(folder.sectionIDs.isEmpty)
        Button(L10n.tr("管理成员…", "Manage members…")) { present(.members) }
        Button(L10n.tr("重命名…", "Rename…")) { present(.rename) }
        Divider()
        Button(L10n.tr("解散文件夹，保留分区", "Dissolve folder, keep sections")) { model.dissolveFolder(folder.id) }
    }
    private func present(_ kind: SectionFolderSheetRequest.Kind) {
        model.folderSheet = .init(kind: kind, projectID: model.selectedProjectID, folder: folder)
    }
}

/// Associations are explicit snapshots of folder members. Moving a section later must
/// never change a requirement's scope or convert a document to project-wide implicitly.
private struct FolderAssociationSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let request: SectionFolderSheetRequest
    @State private var mode = 0
    @State private var query = ""
    @State private var title = ""
    @State private var prds: [PRDAttachment] = []
    @State private var requirements: [RequirementRecord] = []
    @State private var selectedPRDs: Set<String> = []
    @State private var requirementID = ""
    @State private var error: String?
    private var ids: [String] { request.folder?.sectionIDs ?? [] }
    private var shownPRDs: [PRDAttachment] { prds.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) } }
    private var shownRequirements: [RequirementRecord] { requirements.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) } }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
          ScrollView {
           VStack(alignment: .leading, spacing: 16) {
            Text(L10n.tr("整组关联", "Link folder contents")).font(.title2.bold())
            Label(request.folder?.title ?? "", systemImage: "folder.fill").font(.headline)
            Text(L10n.tr("\(model.currentProjectName) · 当前 \(ids.count) 个分区", "\(model.currentProjectName) · \(ids.count) sections")).foregroundStyle(.secondary)
            DisclosureGroup(L10n.tr("查看本次关联的 \(ids.count) 个分区", "Review \(ids.count) sections in this link")) {
                let loaded = Dictionary(model.allModules.map { ($0.id, model.displayTitle(for: $0)) }, uniquingKeysWith: { first, _ in first })
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(ids, id: \.self) { id in
                        Label(loaded[id] ?? L10n.tr("未加载分区 · \(id)", "Unloaded section · \(id)"), systemImage: loaded[id] == nil ? "externaldrive" : "square.dashed")
                            .font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
            }
            Picker(L10n.tr("关联方式", "Action"), selection: $mode) {
                Text(L10n.tr("新建需求", "New requirement")).tag(0)
                Text(L10n.tr("关联已有需求", "Existing requirement")).tag(1)
                Text(L10n.tr("关联 PRD", "Link PRDs")).tag(2)
            }.pickerStyle(.segmented)
            if mode == 0 { TextField(L10n.tr("需求标题", "Requirement title"), text: $title).textFieldStyle(.roundedBorder) }
            TextField(mode == 1 ? L10n.tr("搜索当前项目的需求", "Search project requirements") : L10n.tr("搜索当前项目的 PRD", "Search project PRDs"), text: $query).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 9) {
                    if mode == 1 {
                        ForEach(shownRequirements) { item in
                            Button { requirementID = item.id } label: {
                                HStack {
                                    Image(systemName: requirementID == item.id ? "largecircle.fill.circle" : "circle")
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.title).foregroundStyle(.primary)
                                        Text(item.isProjectWide ? L10n.tr("项目共用 · 已覆盖所有分区", "Project-wide · Already covers all sections") : L10n.tr("已关联 \(item.sectionIDs.count) 个分区", "\(item.sectionIDs.count) linked sections")).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }.padding(10).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                        if shownRequirements.isEmpty { emptyMessage(L10n.tr("当前项目没有匹配的需求", "No matching requirements in this project")) }
                    } else {
                        ForEach(shownPRDs) { item in
                            Toggle(isOn: Binding(get: { selectedPRDs.contains(item.id) }, set: { if $0 { selectedPRDs.insert(item.id) } else { selectedPRDs.remove(item.id) } })) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.title)
                                    Text(item.isProjectWide ? L10n.tr("项目共用", "Project-wide") : L10n.tr("关联 \(item.sectionIDs.count) 个分区", "Linked to \(item.sectionIDs.count) sections")).font(.caption).foregroundStyle(.secondary)
                                }
                            }.toggleStyle(.checkbox).padding(9)
                        }
                        if shownPRDs.isEmpty { emptyMessage(L10n.tr("当前项目没有匹配的 PRD。可先到左侧「PRD 资料」添加。", "No matching PRDs. Add documents from PRD documents in the sidebar.")) }
                    }
                }
            }.frame(height: 210)
            Text(mode == 1 ? L10n.tr("保存后向已有需求补充分区，保留其原有成员、PRD、状态和版本。", "Adds sections to the existing requirement, preserving its members, PRDs, status and version.") : mode == 2 ? L10n.tr("向所选文档补充这些分区，保留原关联；项目共用文档已包含全部分区。", "Adds these sections to selected documents, preserving existing links. Project-wide documents already cover all sections.") : L10n.tr("将所选 PRD 和这组设计组成一条需求。", "Combines the selected PRDs and these designs into one requirement.")).font(.callout).fixedSize(horizontal: false, vertical: true)
            Text(L10n.tr("关联使用当前成员；以后移动分区不会自动改动需求。", "Links use the current members; moving sections later will not change requirements automatically.")).font(.caption).foregroundStyle(.secondary)
           }.frame(maxWidth: .infinity, alignment: .leading)
          }
            if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            Divider()
            HStack {
                Button(L10n.tr("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Text(mode == 1 ? L10n.tr("已选 \(requirementID.isEmpty ? 0 : 1) 条需求", "\(requirementID.isEmpty ? 0 : 1) requirement selected") : L10n.tr("已选 \(selectedPRDs.count) 份 PRD", "\(selectedPRDs.count) PRDs selected")).font(.caption).foregroundStyle(.secondary)
                Button(L10n.tr("确认关联", "Save links"), action: save).buttonStyle(FigmanPrimaryButtonStyle())
                    .disabled(model.isBusy || ids.isEmpty || (mode == 1 ? requirementID.isEmpty : selectedPRDs.isEmpty) || (mode == 0 && title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }.padding(24).figmanSheetFrame(width: 660, preferredHeight: 760)
            .onAppear {
                title = request.folder?.title ?? ""
                do { prds = try PRDStore(directory: model.projectDirectory).list(); requirements = try RequirementStore(directory: model.projectDirectory).list() }
                catch { self.error = error.localizedDescription }
            }
            .onChange(of: mode) { _, _ in query = "" }
    }
    private func emptyMessage(_ message: String) -> some View {
        Text(message).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 120).padding()
    }
    private func save() {
        guard request.projectID == model.selectedProjectID, !model.isBusy else { error = L10n.tr("项目已切换，请重新打开关联窗口。", "Project changed. Reopen this window."); return }
        do {
            let store = RequirementStore(directory: model.projectDirectory)
            if mode == 0 {
                if let existing = try store.list().first(where: { Set($0.sourcePRDIDs) == selectedPRDs && Set($0.sectionIDs) == Set(ids) }) {
                    error = L10n.tr("这些资料已组成需求「\(existing.title)」。请切到“关联已有需求”，或到需求列表编辑标题。", "These materials already form the requirement ‘\(existing.title)’. Choose Existing requirement, or edit its title in the requirements list.")
                    return
                }
                _ = try store.create(title: title, sourcePRDIDs: prds.filter { selectedPRDs.contains($0.id) }.map(\.id), sectionIDs: ids)
            } else if mode == 1 {
                guard let current = try store.list().first(where: { $0.id == requirementID }) else { throw CancellationError() }
                if !current.isProjectWide { _ = try store.setSectionLinks(id: current.id, sectionIDs: current.sectionIDs + ids) }
            } else {
                _ = try PRDStore(directory: model.projectDirectory).appendSectionLinks(ids: selectedPRDs.sorted(), sectionIDs: ids)
            }
            NotificationCenter.default.post(name: .init("FigmanPRDUpdated"), object: nil)
            model.infoMessage = mode == 0
                ? L10n.tr("已创建需求「\(title)」，关联 \(ids.count) 个分区。", "Created ‘\(title)’ with \(ids.count) linked sections.")
                : L10n.tr("关联已保存，已有进度与版本保持不变。", "Links saved; existing progress and versions preserved.")
            dismiss()
        } catch { self.error = L10n.tr("关联未完成，可检查后重试：", "Linking did not complete; check and retry: ") + error.localizedDescription }
    }
}

struct SectionFolderReviewMenu: View {
    @EnvironmentObject var model: AppModel
    let folder: SectionFolder
    let count: Int
    var body: some View {
        Menu {
            SectionReviewDecisionActions { model.acknowledgeFolder(folder, needsWork: $0) }
            Divider()
            Button(L10n.tr("查看待复核", "View pending")) { model.showFolderReview(folder) }
        } label: {
            Label(L10n.tr("\(count) 项待复核", "\(count) need review"), systemImage: "arrow.triangle.branch")
        }
        .disabled(model.isBusy || count == 0)
        .accessibilityLabel(L10n.tr("复核文件夹 \(folder.title) 中的 \(count) 个分区", "Review \(count) sections in folder \(folder.title)"))
        .help(L10n.tr("仅处理当前范围内已加载的待复核分区（含子分区），可撤销。", "Reviews only loaded pending sections in the current scope, including descendants. Can be undone."))
    }
}
