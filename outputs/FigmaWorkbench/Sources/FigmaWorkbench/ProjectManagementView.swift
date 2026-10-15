import SwiftUI
import FigmaWorkbenchCore

struct ProjectManagementView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @FocusState private var nameFocused: Bool
    @State private var selectedID: String?
    @State private var creating: Bool
    @State private var nameDraft = ""
    @State private var feedback: String?
    @State private var confirmation: ProjectConfirmation?

    init(startCreating: Bool = false) {
        _creating = State(initialValue: startCreating)
    }

    private var selectedProject: WorkspaceProject? {
        model.projects.first { $0.id == selectedID }
    }
    private var trimmedName: String { nameDraft.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(L10n.tr("项目管理", "Project management")).font(.title2.weight(.semibold))
                    Text(L10n.tr("每个项目分别保存设计、进度和备注。", "Each project keeps its own designs, progress and notes."))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Text(L10n.tr("\(model.projects.count) 个项目", "\(model.projects.count) projects")).font(.caption).foregroundStyle(.secondary)
            }.padding(24)
            Divider()
            HStack(spacing: 0) {
                projectList.frame(width: 220)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 23) {
                        if creating { createForm }
                        else if let project = selectedProject { projectForm(project) }
                        else {
                            ContentUnavailableView(L10n.tr("选择一个项目", "Choose a project"), systemImage: "folder", description: Text(L10n.tr("在左侧选择项目，或新建一个项目。", "Select a project on the left, or create one.")))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(24)
                }
            }
            Divider()
            footer
        }
        .figmanSheetFrame(width: 850, preferredHeight: 720)
        .interactiveDismissDisabled(model.isBusy)
        .onAppear {
            model.clearError()
            if creating { nameFocused = true }
            else { select(model.selectedProjectID) }
        }
        .onChange(of: model.projects.map(\.id)) { _, ids in
            if !creating, selectedID == nil || !ids.contains(selectedID ?? "") {
                select(model.selectedProjectID)
            }
        }
        .alert(confirmation?.title ?? L10n.tr("确认项目操作", "Confirm project action"), isPresented: Binding(
            get: { confirmation != nil },
            set: { if !$0 { confirmation = nil } }
        ), presenting: confirmation) { action in
            Button(action.buttonTitle, role: .destructive) { perform(action) }
            Button(L10n.tr("取消", "Cancel"), role: .cancel) { confirmation = nil }
        } message: { action in Text(action.message) }
    }

    private var projectList: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(spacing: 5) {
                    ForEach(model.projects) { project in
                        Button { select(project.id) } label: {
                            HStack(spacing: 9) {
                                Image(systemName: "folder")
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(project.name).font(.callout.weight(.medium)).lineLimit(2)
                                    if project.id == model.selectedProjectID {
                                        Text(L10n.tr("当前项目", "Current project")).font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .foregroundStyle(!creating && selectedID == project.id ? Color.black : Color.primary)
                            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            .background(!creating && selectedID == project.id ? FigmanStyle.lime : .clear, in: RoundedRectangle(cornerRadius: 9))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).disabled(model.isBusy)
                        .help(project.name)
                        .accessibilityAddTraits(!creating && selectedID == project.id ? .isSelected : [])
                    }
                }.padding(12)
            }
            Divider()
            Button { beginCreate() } label: {
                Label(L10n.tr("新建项目", "New project"), systemImage: "plus").frame(maxWidth: .infinity)
            }
            .disabled(model.isBusy)
            .padding(14)
        }
        .background(Color.secondary.opacity(0.025))
    }

    private var createForm: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label(L10n.tr("新建项目", "New project"), systemImage: "folder.badge.plus").font(.title3.weight(.semibold))
            Text(L10n.tr("为一项产品或工作单独建一个项目，再导入它的 Figma 链接。", "Create a project for a product or client, then import its Figma designs."))
                .font(.callout).foregroundStyle(.secondary)
            nameField
            Button(L10n.tr("创建并进入", "Create and open")) { createProject() }
                .buttonStyle(FigmanPrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(trimmedName.isEmpty || model.isBusy)
        }
    }

    private func projectForm(_ project: WorkspaceProject) -> some View {
        VStack(alignment: .leading, spacing: 21) {
            HStack {
                Text(project.id == model.selectedProjectID ? L10n.tr("当前项目", "Current project") : L10n.tr("项目设置", "Project settings"))
                    .font(.title3.weight(.semibold))
                Spacer()
                if project.id != model.selectedProjectID {
                    Button(L10n.tr("进入项目", "Open project")) {
                        Task {
                            model.clearError()
                            await model.switchProject(id: project.id)
                            if model.selectedProjectID == project.id && model.errorMessage == nil { dismiss() }
                        }
                    }.disabled(model.isBusy)
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                nameField
                Button(L10n.tr("保存名称", "Save name")) { rename(project) }
                    .disabled(model.isBusy || trimmedName.isEmpty || trimmedName == project.name)
            }
            Divider()
            projectAction(title: L10n.tr("清空预览缓存", "Clear preview cache"), description: L10n.tr("只清理下载的设计图片。设计目录、进度和备注继续保留；下次查看时重新加载。", "Clear downloaded images only. Designs, progress and notes remain; images reload when viewed.")) {
                Button(L10n.tr("清空预览缓存", "Clear preview cache")) {
                    Task {
                        model.clearError(); feedback = nil
                        if await model.clearPreviewCache(id: project.id) {
                            feedback = L10n.tr("「\(project.name)」的预览缓存已清空。", "Preview cache cleared for “\(project.name)”.")
                        }
                    }
                }.disabled(model.isBusy)
            }
            Divider()
            projectAction(title: L10n.tr("重新开始", "Start over"), description: L10n.tr("清空这个项目的本地内容，保留项目名称。清空前会备份。", "Clear this project’s local content while keeping its name. A backup is created first.")) {
                Button(L10n.tr("清空项目…", "Reset project…"), role: .destructive) {
                    confirmation = .reset(id: project.id, name: project.name)
                }.disabled(model.isBusy)
            }
            projectAction(title: L10n.tr("移除项目", "Remove project"), description: model.projects.count <= 1 ? L10n.tr("至少保留一个项目。需要从头开始时，可以清空项目。", "Keep at least one project. Reset it if you want to start over.") : L10n.tr("从项目列表移除，并备份此项目的本地内容。", "Remove this project from the list after backing up its local content.")) {
                Button(L10n.tr("移除项目…", "Remove project…"), role: .destructive) {
                    confirmation = .remove(id: project.id, name: project.name)
                }.disabled(model.isBusy || model.projects.count <= 1)
            }
        }
    }

    private var nameField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.tr("项目名称", "Project name")).font(.callout.weight(.medium))
            TextField(L10n.tr("例如：产品项目、客户项目", "e.g. Product or client project"), text: $nameDraft)
                .textFieldStyle(.roundedBorder).focused($nameFocused)
                .disabled(model.isBusy)
                .onSubmit {
                    if creating { createProject() }
                    else if let project = selectedProject { rename(project) }
                }
        }
    }

    private func projectAction<Actions: View>(title: String, description: String, @ViewBuilder actions: () -> Actions) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title).font(.callout.weight(.semibold))
            Text(description).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            actions()
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 11) {
            if let error = model.errorMessage {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            } else if let feedback {
                Label(feedback, systemImage: "checkmark.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let url = model.lastProjectBackupURL {
                HStack(spacing: 10) {
                    Label(L10n.tr("最近一次项目备份", "Latest project backup"), systemImage: "externaldrive.badge.checkmark")
                        .font(.caption).foregroundStyle(.secondary)
                    Button(L10n.tr("查看备份", "Show backup"), action: model.showProjectBackupInFinder).buttonStyle(.link)
                        .help(url.path)
                        .disabled(model.isBusy)
                }
            } else {
                Button(L10n.tr("打开项目备份文件夹", "Open project backups"), action: model.showProjectBackupInFinder)
                    .buttonStyle(.link).disabled(model.isBusy)
            }
            HStack {
                if model.isBusy {
                    ProgressView().controlSize(.small)
                    Text(model.activityText).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    Text(L10n.tr("这些操作不会修改 Figma 原稿或登录授权。", "These actions do not change Figma originals or sign-in access."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(L10n.tr("完成", "Done")) { dismiss() }.keyboardShortcut(.cancelAction).disabled(model.isBusy)
            }
        }.padding(20)
    }

    private func select(_ id: String) {
        guard !model.isBusy, let project = model.projects.first(where: { $0.id == id }) else { return }
        selectedID = id; creating = false; nameDraft = project.name; feedback = nil
        model.clearError()
    }
    private func beginCreate() {
        guard !model.isBusy else { return }
        creating = true; selectedID = nil; nameDraft = ""; feedback = nil
        model.clearError(); nameFocused = true
    }
    private func createProject() {
        guard !model.isBusy, !trimmedName.isEmpty else { return }
        let name = trimmedName
        Task {
            model.clearError(); feedback = nil
            if await model.createProject(name: name) { dismiss() }
        }
    }
    private func rename(_ project: WorkspaceProject) {
        guard !model.isBusy, !trimmedName.isEmpty, trimmedName != project.name else { return }
        model.clearError(); feedback = nil
        if model.renameProject(id: project.id, name: trimmedName) {
            nameDraft = trimmedName
            feedback = L10n.tr("项目名称已保存。", "Project name saved.")
        }
    }
    private func perform(_ action: ProjectConfirmation) {
        confirmation = nil
        guard !model.isBusy else { return }
        Task {
            model.clearError(); feedback = nil
            switch action {
            case .reset(let id, let name):
                if await model.resetProject(id: id) { feedback = L10n.tr("「\(name)」已清空，原内容已备份。", "“\(name)” was reset. Original content was backed up.") }
            case .remove(let id, let name):
                guard model.projects.count > 1 else { return }
                if await model.removeProject(id: id) {
                    select(model.selectedProjectID)
                    feedback = L10n.tr("「\(name)」已移除，原内容已备份。", "“\(name)” was removed. Original content was backed up.")
                }
            }
        }
    }
}

private enum ProjectConfirmation {
    case reset(id: String, name: String)
    case remove(id: String, name: String)

    var title: String {
        switch self {
        case .reset(_, let name): return L10n.tr("清空「\(name)」？", "Reset “\(name)”?")
        case .remove(_, let name): return L10n.tr("移除「\(name)」？", "Remove “\(name)”?")
        }
    }
    var buttonTitle: String {
        switch self { case .reset: return L10n.tr("备份并清空", "Back up and reset"); case .remove: return L10n.tr("备份并移除", "Back up and remove") }
    }
    var message: String {
        switch self {
        case .reset:
            return L10n.tr("将清空这个项目的设计目录、预览图片、开发进度、备注和本地设置，保留项目名称。操作前会创建可恢复备份。\n\n其他项目、Figma 原稿和登录授权不受影响。", "This clears the project’s design catalog, previews, progress, notes and local settings while keeping its name. A recoverable backup is created first.\n\nOther projects, Figma originals and sign-in access are unchanged.")
        case .remove:
            return L10n.tr("将从 Layrune 移除这个项目及其本地设计、预览、进度和备注。操作前会创建可恢复备份。\n\n其他项目、Figma 原稿和登录授权不受影响。", "This removes the project and its local designs, previews, progress and notes from Layrune. A recoverable backup is created first.\n\nOther projects, Figma originals and sign-in access are unchanged.")
        }
    }
}
