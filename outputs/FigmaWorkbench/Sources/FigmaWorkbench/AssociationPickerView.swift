import SwiftUI
import FigmaWorkbenchCore

/// A local draft: cancellation never writes; only a successful Save invokes the caller.
struct SectionAssociationPicker: View {
    let title: String
    let initialIDs: [String]
    let allowsProjectWide: Bool
    let onSave: ([String]) throws -> Void
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var selectedIDs: Set<String>
    @State private var projectWide: Bool
    @State private var query = ""
    @State private var selectedOnly = false
    @State private var folders: [AssociationFolderOption] = []
    @State private var loadingFolders = false
    @State private var folderError: String?
    @State private var saveError: String?
    @State private var openedDirectory: URL?
    @State private var openedProjectName = ""
    @State private var saving = false
    @FocusState private var searchFocused: Bool

    init(title: String, initialIDs: [String], allowsProjectWide: Bool = true,
         onSave: @escaping ([String]) throws -> Void) {
        self.title = title; self.initialIDs = initialIDs; self.allowsProjectWide = allowsProjectWide; self.onSave = onSave
        _selectedIDs = State(initialValue: Set(initialIDs))
        _projectWide = State(initialValue: allowsProjectWide && initialIDs.isEmpty)
    }

    private var projectChanged: Bool { openedDirectory.map { $0 != model.projectDirectory } ?? false }
    private var unavailable: Bool { model.isBusy || saving || projectChanged }
    private var modules: [ModuleRecord] { projectChanged ? [] : model.allModules }
    private var moduleByID: [String: ModuleRecord] {
        Dictionary(modules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }
    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var visibleModules: [ModuleRecord] {
        modules.filter { (!selectedOnly || selectedIDs.contains($0.id)) &&
            (term.isEmpty || [model.displayTitle(for: $0), $0.name, $0.pageName, $0.path, $0.id].contains { $0.localizedCaseInsensitiveContains(term) }) }
    }
    private var missingIDs: [String] { selectedIDs.subtracting(Set(modules.map(\.id))).sorted() }
    private var visibleMissingIDs: [String] { missingIDs.filter { term.isEmpty || $0.localizedCaseInsensitiveContains(term) } }
    private var visibleFolders: [AssociationFolderOption] {
        folders.filter { term.isEmpty || $0.title.localizedCaseInsensitiveContains(term) }
    }
    private var orderedSelection: [String] {
        var seen = Set<String>()
        return (initialIDs + modules.map(\.id) + selectedIDs.sorted()).filter { selectedIDs.contains($0) && seen.insert($0).inserted }
    }
    private var summary: String {
        if projectWide { return L10n.tr("项目共用 · 随本项目每个分区导出", "Project-wide · included with every section in this project") }
        if selectedIDs.isEmpty { return L10n.tr("尚未选择分区", "No sections selected") }
        return L10n.tr("已选 \(selectedIDs.count) 个分区", "\(selectedIDs.count) sections selected") +
            (missingIDs.isEmpty ? "" : L10n.tr(" · \(missingIDs.count) 个暂未加载", " · \(missingIDs.count) not loaded"))
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.title2.weight(.semibold))
                Label(openedProjectName.isEmpty ? model.currentProjectName : openedProjectName, systemImage: "folder")
                    .font(.system(size: 14)).foregroundStyle(.secondary)
                if allowsProjectWide {
                    Picker(L10n.tr("关联范围", "Linked scope"), selection: $projectWide) {
                        Text(L10n.tr("指定分区", "Selected sections")).tag(false)
                        Text(L10n.tr("项目共用", "Project-wide")).tag(true)
                    }.pickerStyle(.segmented).disabled(unavailable)
                }
                if projectChanged {
                    Label(L10n.tr("当前项目已切换，请取消后在目标项目重新打开。", "The current project changed. Cancel and reopen in the intended project."), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red).font(.system(size: 14))
                }
            }.padding(22).fixedSize(horizontal: false, vertical: true)
            Divider()
            if projectWide {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Label(L10n.tr("本项目所有分区均可使用", "Available to every section in this project"), systemImage: "square.stack.3d.up")
                            .font(.headline)
                        Text(L10n.tr("保存后按“项目共用”处理，不逐个绑定分区。以后新增的分区也会使用这份关联；其他项目不受影响。", "Saving uses project-wide scope rather than individual section links. New sections in this project will also use it; other projects are unaffected."))
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        if !selectedIDs.isEmpty {
                            Text(L10n.tr("当前草稿中的 \(selectedIDs.count) 个单独关联将被项目共用范围替代。切回“指定分区”可继续编辑。", "The \(selectedIDs.count) individual links in this draft will be replaced by project-wide scope. Switch back to continue editing them."))
                                .font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
                        }
                    }.padding(22).frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                selectionContent
            }
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Text(L10n.tr("保存预览", "Save preview")).font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                Text(summary).font(.system(size: 15, weight: .medium)).accessibilityIdentifier("association.summary")
                if !projectWide && !selectedIDs.isEmpty {
                    Text(orderedSelection.prefix(3).map { moduleByID[$0].map { model.displayTitle(for: $0) } ?? L10n.tr("未加载分区 · \($0)", "Unloaded section · \($0)") }.joined(separator: "、") +
                         (selectedIDs.count > 3 ? L10n.tr(" 等 \(selectedIDs.count) 项；勾选“只看已选”查看全部。", " and \(selectedIDs.count - 3) more; use Selected only to review all.") : ""))
                        .font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(3)
                }
                if let saveError { Label(saveError, systemImage: "exclamationmark.circle").foregroundStyle(.red).font(.system(size: 14)) }
                HStack {
                    if !projectWide && selectedIDs.isEmpty && allowsProjectWide {
                        Text(L10n.tr("请选择分区，或明确切换为“项目共用”。", "Select sections or explicitly choose Project-wide."))
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 12)
                    Button(L10n.tr("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
                    Button(L10n.tr("保存关联", "Save links"), action: save)
                        .buttonStyle(FigmanPrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                        .disabled(unavailable || (allowsProjectWide && !projectWide && selectedIDs.isEmpty))
                }
            }.padding(20).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 14))
        .figmanSheetFrame(width: 740, preferredHeight: 750)
        .interactiveDismissDisabled(saving)
        .task {
            guard openedDirectory == nil else { return }
            openedDirectory = model.projectDirectory; openedProjectName = model.currentProjectName
            searchFocused = true
            await loadFolders()
        }
    }

    private var selectionContent: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                TextField(L10n.tr("搜索分区、页面、文件夹或节点 ID", "Search sections, pages, folders or node IDs"), text: $query)
                    .textFieldStyle(.roundedBorder).focused($searchFocused)
                    .accessibilityLabel(L10n.tr("搜索关联分区", "Search linked sections"))
                HStack(spacing: 14) {
                    Toggle(L10n.tr("只看已选", "Selected only"), isOn: $selectedOnly).toggleStyle(.checkbox)
                    Spacer()
                    Button(L10n.tr("全选当前结果（\(visibleModules.count)）", "Select results (\(visibleModules.count))")) {
                        selectedIDs.formUnion(visibleModules.map(\.id)); saveError = nil
                    }.disabled(unavailable || visibleModules.isEmpty)
                    Button(L10n.tr("清空选择", "Clear selection")) { selectedIDs.removeAll(); saveError = nil }
                        .disabled(unavailable || selectedIDs.isEmpty)
                }.font(.system(size: 13))
            }.padding(.horizontal, 22).padding(.vertical, 14)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if !selectedOnly {
                        if loadingFolders { ProgressView(L10n.tr("读取本地文件夹…", "Loading local folders…")) }
                        if let folderError { Label(folderError, systemImage: "exclamationmark.circle").foregroundStyle(.secondary) }
                        if !visibleFolders.isEmpty {
                            Text(L10n.tr("从本地文件夹整组选取", "Select a local folder’s members")).font(.system(size: 14, weight: .semibold))
                            ForEach(visibleFolders) { folder in folderRow(folder) }
                            Text(L10n.tr("加入文件夹当前的全部成员；之后移动分区不会自动改动这次关联。", "Adds all current folder members. Later folder moves do not change these links."))
                                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            Divider().padding(.vertical, 4)
                        }
                    }
                    Text(L10n.tr("分区 · \(visibleModules.count) 个结果", "Sections · \(visibleModules.count) results")).font(.system(size: 14, weight: .semibold))
                    ForEach(visibleModules) { module in
                        Toggle(isOn: selectionBinding(module.id)) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(model.displayTitle(for: module)).font(.system(size: 14, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                                Text(module.pageName).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }.padding(.vertical, 5)
                        }.toggleStyle(.checkbox).disabled(unavailable)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("association.section.\(module.id)")
                    }
                    if !visibleMissingIDs.isEmpty {
                        Divider().padding(.vertical, 4)
                        Text(L10n.tr("已关联但暂未加载", "Linked but not loaded")).font(.system(size: 14, weight: .semibold))
                        Text(L10n.tr("保留原有关联。仅在你取消勾选并保存后移除。", "Existing links are preserved unless you deselect them and save."))
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                        ForEach(visibleMissingIDs, id: \.self) { id in
                            Toggle(L10n.tr("未加载分区 · \(id)", "Unloaded section · \(id)"), isOn: selectionBinding(id))
                                .toggleStyle(.checkbox).disabled(unavailable).padding(.vertical, 4)
                        }
                    }
                    if visibleModules.isEmpty && visibleMissingIDs.isEmpty {
                        Text(L10n.tr("没有匹配分区。可清除搜索，或关闭“只看已选”。", "No matching sections. Clear search or turn off Selected only."))
                            .foregroundStyle(.secondary).padding(.vertical, 18)
                    }
                }.padding(22)
            }.frame(minHeight: 0, maxHeight: .infinity)
        }
    }

    private func selectionBinding(_ id: String) -> Binding<Bool> {
        Binding(get: { selectedIDs.contains(id) }, set: { value in
            if value { selectedIDs.insert(id) } else { selectedIDs.remove(id) }
            saveError = nil
        })
    }

    private func folderRow(_ folder: AssociationFolderOption) -> some View {
        let ids = Set(folder.sectionIDs), count = selectedIDs.intersection(ids).count
        return HStack(spacing: 12) {
            Image(systemName: "folder").foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(folder.title).font(.system(size: 14, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                Text(L10n.tr("已选 \(count) / \(ids.count) 个分区", "\(count) / \(ids.count) sections selected"))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button(count == ids.count && !ids.isEmpty ? L10n.tr("取消整组", "Deselect group") : L10n.tr("加入整组（\(ids.count)）", "Add group (\(ids.count))")) {
                if count == ids.count { selectedIDs.subtract(ids) } else { selectedIDs.formUnion(ids) }
                saveError = nil
            }.disabled(unavailable || ids.isEmpty)
        }.padding(12).background(Color.secondary.opacity(0.055), in: RoundedRectangle(cornerRadius: 9))
    }

    private func loadFolders() async {
        guard let directory = openedDirectory else { return }
        loadingFolders = true; defer { loadingFolders = false }
        do {
            let result = try await Task.detached(priority: .utility) {
                try SectionFolderStore(directory: directory).list().map {
                    AssociationFolderOption(id: $0.id, title: $0.title, sectionIDs: $0.sectionIDs)
                }
            }.value
            guard !Task.isCancelled, !projectChanged else { return }
            folders = result
        } catch { folderError = L10n.tr("本地文件夹暂不可读，仍可逐个选择分区。", "Local folders could not be read; individual sections remain available.") }
    }

    private func save() {
        guard !unavailable, projectWide || !allowsProjectWide || !selectedIDs.isEmpty else { return }
        saving = true; defer { saving = false }
        do { try onSave(projectWide ? [] : orderedSelection); dismiss() }
        catch { saveError = error.localizedDescription }
    }
}

private struct AssociationFolderOption: Identifiable, Sendable {
    let id: String
    let title: String
    let sectionIDs: [String]
}
