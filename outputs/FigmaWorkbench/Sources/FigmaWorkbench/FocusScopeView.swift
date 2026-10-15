import SwiftUI
import FigmaWorkbenchCore

struct FocusScopeView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var scopes: [String: FileFocusScope] = [:]
    @State private var search = ""
    @State private var groupID = ""
    @State private var groupName = ""
    @State private var knownPageNames: [String: [String: String]] = [:]
    @State private var knownRootNames: [String: [String: String]] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.tr("项目加载范围", "Project loading scope")).font(.title2.bold())
                HStack {
                    Picker(L10n.tr("工作分组", "Work group"), selection: $groupID) {
                        ForEach(model.loadingGroups) { Text($0.name).tag($0.id) }
                        Text(L10n.tr("新建分组…", "New group…")).tag("")
                    }.frame(maxWidth: 320)
                    TextField(L10n.tr("分组名称", "Group name"), text: $groupName).textFieldStyle(.roundedBorder)
                }
                Text(L10n.tr("各组单独保存选择，只加载当前组；重叠设计共用进度与缓存。", "Each group keeps its own selection. Only the active group loads; overlapping designs share progress and caches."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                TextField(L10n.tr("查找文件、页面或分区", "Find files, pages or sections"), text: $search).textFieldStyle(.roundedBorder)
            }.padding(22).fixedSize(horizontal: false, vertical: true).layoutPriority(1)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    Text(L10n.tr("只加载你需要的页面或页面直属分区，子页面与设计说明一起保留。范围外不自动同步、不加载预览；已有开发状态与备注保留。", "Load selected pages or direct sections, including their screens and notes. Sources outside this scope do not sync or load previews; progress and notes are preserved."))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    ImportResourceWarning(selection: resourceSelectionText, broad: hasBroadSelection)
                    ForEach(model.focusOutlines, id: \.fileKey) { file in fileRows(file) }
                    if let error = model.errorMessage {
                        Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                            .font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                }.padding(22)
            }.frame(minHeight: 0, maxHeight: .infinity)
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                if missingSelectionCount > 0 {
                    Label(L10n.tr("有 \(missingSelectionCount) 项已不在最新目录，请取消对应选择后保存。", "\(missingSelectionCount) selections are missing from the latest outline. Deselect them before saving."), systemImage: "exclamationmark.triangle")
                        .font(.caption).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Text(model.focusIsNewImport ? L10n.tr("新文件默认不全选，先勾选工作范围。", "New files start unselected. Choose your work scope.") : L10n.tr("减少范围无需重新下载；扩大范围会读取新增内容。", "Reducing scope needs no download. Expanding scope loads added content."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 12)
                    Button(L10n.tr("取消", "Cancel")) { model.clearError(); dismiss() }.keyboardShortcut(.cancelAction).disabled(model.isBusy)
                    Button(model.isBusy ? L10n.tr("正在处理…", "Working…") : model.focusIsNewImport ? L10n.tr("读取所选内容", "Load selection") : L10n.tr("保存加载范围", "Save scope")) {
                        let choices = scopes
                        let selectedGroupID = groupID.isEmpty ? UUID().uuidString : groupID
                        Task { await model.applyFocusScopes(choices, groupID: selectedGroupID, groupName: groupName) }
                    }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(model.isBusy || groupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !model.focusLoadingKeys.isEmpty || missingSelectionCount > 0 || (model.focusIsNewImport && !scopes.values.contains { !$0.isEmpty }))
                }
                if model.isBusy {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(model.activityText).font(.callout).lineLimit(2)
                    }
                }
            }.padding(20).fixedSize(horizontal: false, vertical: true).layoutPriority(1)
        }
        .figmanSheetFrame(width: 800, preferredHeight: 730)
        .interactiveDismissDisabled(model.isBusy)
        .onAppear {
            groupID = model.activeLoadingGroupID ?? ""
            groupName = model.loadingGroups.first(where: { $0.id == groupID })?.name ?? L10n.tr("工作范围", "Work group")
            scopes = model.focusDraftScopes; rememberNames(model.focusOutlines)
        }
        .onChange(of: groupID) { _, id in
            if let group = model.loadingGroups.first(where: { $0.id == id }) {
                scopes = group.scopes; groupName = group.name
            } else {
                scopes = [:]; groupName = L10n.tr("新工作分组", "New work group")
            }
        }
        .onChange(of: model.focusOutlines) { old, new in
            // Retain labels for items that disappear after a successful directory refresh.
            rememberNames(old); rememberNames(new)
        }
    }

    private var selectionCounts: (files: Int, pages: Int, roots: Int) {
        scopes.values.reduce(into: (files: 0, pages: 0, roots: 0)) { counts, scope in
            if scope.isAll { counts.files += 1 }
            else { counts.pages += scope.selectedPageIDs.count; counts.roots += scope.selectedRootIDs.count }
        }
    }
    private var hasBroadSelection: Bool { selectionCounts.files > 0 || selectionCounts.pages > 1 || selectionCounts.roots > 10 }
    private var resourceSelectionText: String {
        let count = selectionCounts
        return L10n.tr("已选：\(count.files) 个完整文件 · \(count.pages) 个整页 · \(count.roots) 个单独分区/节点", "Selected: \(count.files) whole files · \(count.pages) whole pages · \(count.roots) individual sections/nodes")
    }

    @ViewBuilder private func fileRows(_ file: FileFocusOutline) -> some View {
        let matchesFile = search.isEmpty || file.name.localizedCaseInsensitiveContains(search)
        let pages = file.pages.filter { matchesFile || $0.name.localizedCaseInsensitiveContains(search) || $0.roots.contains { $0.name.localizedCaseInsensitiveContains(search) } }
        let missing = missingSelections(in: file)
        // Invalid selections stay visible even when the current search would hide their file.
        if matchesFile || !pages.isEmpty || !missing.pages.isEmpty || !missing.roots.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    Image(systemName: "doc.on.doc").foregroundStyle(.secondary)
                    Text(file.name).font(.headline).textSelection(.enabled)
                    Spacer()
                    if !file.version.isEmpty {
                        Button(L10n.tr("刷新目录", "Refresh outline")) { Task { await model.loadFocusOutline(fileKey: file.fileKey) } }
                            .disabled(model.focusLoadingKeys.contains(file.fileKey) || model.isBusy)
                    }
                    Toggle(L10n.tr("整个文件", "Entire file"), isOn: Binding(get: { scope(file).isAll }, set: {
                        scopes[file.fileKey] = $0 ? .all : .selected(pageIDs: [], rootIDs: [])
                    })).toggleStyle(.checkbox).fixedSize()
                }
                if model.focusLoadingKeys.contains(file.fileKey) {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text(L10n.tr("正在读取最新目录…", "Loading latest outline…")).font(.caption).foregroundStyle(.secondary) }
                }
                if !missing.pages.isEmpty || !missing.roots.isEmpty {
                    missingRows(file, pages: missing.pages, roots: missing.roots)
                }
                if file.version.isEmpty {
                    Button(L10n.tr("选择页面与分区…", "Choose pages & sections…")) { Task { await model.loadFocusOutline(fileKey: file.fileKey) } }
                        .disabled(model.focusLoadingKeys.contains(file.fileKey))
                } else {
                    ForEach(pages) { page in
                        DisclosureGroup {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(page.roots.filter { matchesFile || page.name.localizedCaseInsensitiveContains(search) || $0.name.localizedCaseInsensitiveContains(search) }) { root in
                                    Toggle(isOn: Binding(get: { rootSelected(root.id, page: page, file: file) }, set: { setRoot(root.id, selected: $0, page: page, file: file) })) {
                                        HStack(alignment: .top) {
                                            Image(systemName: root.type == "SECTION" ? "square.dashed" : "rectangle")
                                            Text(root.name).fixedSize(horizontal: false, vertical: true)
                                            Spacer()
                                            Text(root.type == "SECTION" ? L10n.tr("分区", "Section") : root.type).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }.toggleStyle(.checkbox)
                                }
                                if page.roots.isEmpty { Text(L10n.tr("空页面", "Empty page")).font(.caption).foregroundStyle(.secondary) }
                            }.padding(.leading, 22).padding(.top, 8)
                        } label: {
                            Toggle(isOn: Binding(get: { scope(file).isAll || scope(file).selectedPageIDs.contains(page.id) }, set: { setPage(page, selected: $0, file: file) })) {
                                Text(L10n.tr("\(page.name) · \(page.roots.count) 项", "\(page.name) · \(page.roots.count) items")).font(.body.weight(.medium))
                            }.toggleStyle(.checkbox)
                        }
                    }
                }
                Text(L10n.tr("整页选择会包含以后新增的直属分区；单独选择只跟踪这些来源。页面外的文字、说明和小节点也可单独选择。", "A whole-page selection includes future sections. Individual selections track those sources only. Text, notes and small nodes can also be selected."))
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(16).background(Color.secondary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
                .disabled(model.isBusy || model.focusLoadingKeys.contains(file.fileKey))
        }
    }

    private func missingRows(_ file: FileFocusOutline, pages: Set<String>, roots: Set<String>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Label(L10n.tr("已不在最新目录", "Missing from latest outline"), systemImage: "exclamationmark.triangle").font(.callout.weight(.semibold))
                Spacer(minLength: 12)
                Button(L10n.tr("取消这些选择", "Deselect missing items")) { removeMissing(file, pages: pages, roots: roots) }.buttonStyle(.borderless)
            }
            Text(L10n.tr("以下来源可能已移动、移除，或不再是页面直属项。取消选择只调整本次加载范围，原有开发状态与备注保留。", "These sources may have moved or been removed. Deselecting them only changes the loading scope; progress and notes are preserved."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(pages.sorted(), id: \.self) { id in
                Toggle(isOn: Binding(get: { scope(file).selectedPageIDs.contains(id) }, set: { selected in
                    if !selected { removeMissing(file, pages: [id], roots: []) }
                })) {
                    missingLabel(name: knownPageNames[file.fileKey]?[id] ?? L10n.tr("未记录名称的页面", "Unnamed page"), id: id, kind: L10n.tr("页面", "Page"))
                }.toggleStyle(.checkbox)
            }
            ForEach(roots.sorted(), id: \.self) { id in
                Toggle(isOn: Binding(get: { scope(file).selectedRootIDs.contains(id) }, set: { selected in
                    if !selected { removeMissing(file, pages: [], roots: [id]) }
                })) {
                    missingLabel(name: knownRootNames[file.fileKey]?[id] ?? L10n.tr("未记录名称的直属来源", "Unnamed direct source"), id: id, kind: L10n.tr("直属来源", "Direct source"))
                }.toggleStyle(.checkbox)
            }
        }.padding(12).background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    private func missingLabel(name: String, id: String, kind: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).fixedSize(horizontal: false, vertical: true)
            Text(L10n.tr("\(kind) · \(id) · 已不在最新目录", "\(kind) · \(id) · Missing from latest outline")).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var missingSelectionCount: Int {
        model.focusOutlines.reduce(0) { count, file in
            let missing = missingSelections(in: file)
            return count + missing.pages.count + missing.roots.count
        }
    }

    private func missingSelections(in file: FileFocusOutline) -> (pages: Set<String>, roots: Set<String>) {
        // An unread placeholder is not evidence that selected sources have disappeared.
        guard !file.version.isEmpty else { return ([], []) }
        let selected = scope(file)
        return (selected.selectedPageIDs.subtracting(file.pages.map(\.id)),
                selected.selectedRootIDs.subtracting(file.pages.flatMap { $0.roots.map(\.id) }))
    }

    private func removeMissing(_ file: FileFocusOutline, pages: Set<String>, roots: Set<String>) {
        let selected = scope(file)
        guard !selected.isAll else { return }
        scopes[file.fileKey] = .selected(pageIDs: selected.selectedPageIDs.subtracting(pages),
                                        rootIDs: selected.selectedRootIDs.subtracting(roots))
        model.clearError()
    }

    private func rememberNames(_ outlines: [FileFocusOutline]) {
        for file in outlines {
            for page in file.pages {
                knownPageNames[file.fileKey, default: [:]][page.id] = page.name
                for root in page.roots { knownRootNames[file.fileKey, default: [:]][root.id] = "\(page.name) / \(root.name)" }
            }
        }
    }

    private func scope(_ file: FileFocusOutline) -> FileFocusScope { scopes[file.fileKey] ?? .selected(pageIDs: [], rootIDs: []) }
    private func components(_ file: FileFocusOutline) -> (Set<String>, Set<String>) {
        let selected = scope(file)
        return selected.isAll ? (Set(file.pages.map(\.id)), []) : (selected.selectedPageIDs, selected.selectedRootIDs)
    }
    private func rootSelected(_ id: String, page: FileFocusOutline.Page, file: FileFocusOutline) -> Bool {
        let selected = scope(file)
        return selected.isAll || selected.selectedPageIDs.contains(page.id) || selected.selectedRootIDs.contains(id)
    }
    private func setPage(_ page: FileFocusOutline.Page, selected: Bool, file: FileFocusOutline) {
        var (pages, roots) = components(file)
        if selected { pages.insert(page.id) } else { pages.remove(page.id) }
        roots.subtract(page.roots.map(\.id))
        scopes[file.fileKey] = .selected(pageIDs: pages, rootIDs: roots)
    }
    private func setRoot(_ id: String, selected: Bool, page: FileFocusOutline.Page, file: FileFocusOutline) {
        var (pages, roots) = components(file)
        if pages.remove(page.id) != nil { roots.formUnion(page.roots.map(\.id)) }
        if selected { roots.insert(id) } else { roots.remove(id) }
        scopes[file.fileKey] = .selected(pageIDs: pages, rootIDs: roots)
    }
}
