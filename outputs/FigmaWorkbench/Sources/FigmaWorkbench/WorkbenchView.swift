import AppKit
import SwiftUI
import FigmaWorkbenchCore

struct WorkbenchView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var watch: WatchController
    @Environment(\.openWindow) private var openWindow
    @State private var presentation: SectionPresentation = .overview
    @State private var openedSection: ModuleRecord?
    @State private var openedLooseGroup: LooseSourceGroup?
    @State private var openedChange: DesignChange?
    @State private var projectManagerStartsWithNewProject = false
    @State private var filtersExpanded = false
    @State private var destination: WorkbenchDestination = .designs
    @State private var expandedSourceFileKeys: Set<String> = []

    var body: some View {
        NavigationSplitView {
                GeometryReader { column in
                    sidebar.frame(width: column.size.width, height: column.size.height, alignment: .top)
                }
                .navigationSplitViewColumnWidth(min: 205, ideal: 238, max: 285)
            } detail: {
                GeometryReader { column in
                VStack(spacing: 0) {
                    if model.isTestWorkspace {
                        Label(L10n.tr("测试工作区 · 合成验收数据", "Test workspace · Synthetic acceptance data"), systemImage: "testtube.2")
                            .font(.system(size: 14, weight: .semibold)).foregroundStyle(.orange)
                            .frame(maxWidth: .infinity).padding(9)
                            .background(Color.orange.opacity(0.10))
                    }
                    if destination == .designs {
                        contentHeader
                        visibilityFeedback
                        designUpdateBanner
                        Divider()
                        if model.showChanges { changesContent }
                        else if model.filter == .unclassified {
                            looseSourceContent.browseBackGesture(enabled: canBrowseBack, navigate: model.navigateUp)
                        }
                        else if model.modules.isEmpty && model.visibleFolders.isEmpty {
                            emptyContent.browseBackGesture(enabled: canBrowseBack, navigate: model.navigateUp)
                        }
                        else { SectionBoardView(presentation: presentation, onOpen: openSection, browseBackEnabled: canBrowseBack) }
                    } else {
                        managementHeader
                        Divider()
                        managementContent.id(model.selectedProjectID)
                    }
                    activityBar
                        .fixedSize(horizontal: false, vertical: true)
                        .layoutPriority(1)
                }
                .frame(width: column.size.width, height: column.size.height, alignment: .top)
                .background(Color(nsColor: .windowBackgroundColor))
                }
            }
            .navigationTitle(model.windowTitle)
            .navigationSubtitle(L10n.tr("设计归位，开发就绪。", "Designs in place. Ready to build."))
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button { model.importPresented = true } label: { Label(L10n.tr("导入设计", "Import designs"), systemImage: "plus") }
                        .labelStyle(.titleAndIcon)
                        .keyboardShortcut("i", modifiers: .command)
                        .disabled(model.isBusy)
                        .help(L10n.tr("粘贴一个完整 Figma 文件或项目链接", "Paste a complete Figma file or project URL"))
                    Button { Task { await model.syncNow() } } label: { Label(L10n.tr("同步", "Sync"), systemImage: "arrow.triangle.2.circlepath") }
                        .labelStyle(.titleAndIcon)
                        .disabled(model.isBusy || !model.hasDesignSyncSources)
                        .keyboardShortcut("r", modifiers: .command)
                        .help(L10n.tr("更新已导入的设计，保留你的进度和备注", "Update imported designs while preserving progress and notes"))
                    Menu {
                        Button(L10n.tr("整理当前列表…", "Organize this list…")) { model.presentAIOrganization(modules: model.modules) }
                            .disabled(model.isBusy || model.modules.isEmpty)
                        Button(L10n.tr("打开 AI 聊天", "Open AI chat")) { model.aiChatSection = nil; openWindow(id: "ai-chat") }
                        if model.aiUndoAvailable {
                            Button(L10n.tr("撤销上次 AI 整理", "Undo last AI organization")) { Task { await model.undoAIOrganization() } }.disabled(model.isBusy)
                        }
                    } label: { Label("AI", systemImage: "sparkles") }.help(L10n.tr("整理资料或自由聊天", "Organize material or chat"))
                    Menu {
                        Picker(L10n.tr("同步方式", "Sync mode"), selection: Binding(
                            get: { model.requestSettings.backgroundMode },
                            set: { model.requestSettings.backgroundMode = $0; model.saveRequestSettings() }
                        )) {
                            ForEach(FigmaBackgroundMode.allCases) { Text($0.clearTitle).tag($0) }
                        }.disabled(model.isBusy)
                        if model.sectionBatchUndoAvailable {
                            Button(L10n.tr("撤销上次分区操作", "Undo last section operation")) { model.undoSectionBatch() }
                                .disabled(model.isBusy)
                        }
                        Button(L10n.tr("检查远端更新", "Check remote updates")) { Task { await model.checkRemoteUpdates() } }
                            .disabled(model.isBusy || model.sources.isEmpty)
                        Divider()
                        Button(L10n.tr("管理加载范围…", "Manage loading scope…")) { Task { await model.manageFocusScopes() } }.disabled(model.isBusy)
                        Button(L10n.tr("导入本地 JSON 快照…", "Import local JSON snapshot…"), action: model.importLocalFile)
                        Button(L10n.tr("导出本地备份…", "Export local backup…"), action: model.exportBackup).disabled(model.sources.isEmpty)
                        Divider()
                        Button(L10n.tr("管理 Figma 授权…", "Manage Figma access…")) { model.connectionPresented = true }
                        Button(L10n.tr("设置…", "Settings…")) { model.settingsPresented = true }
                    } label: { Image(systemName: "ellipsis.circle") }
                        .help(L10n.tr("同步设置、快照、备份和授权", "Sync options, snapshots, backups and access")).accessibilityLabel(L10n.tr("更多操作", "More actions"))
                    if destination == .designs {
                        HStack(spacing: 4) {
                            TextField(model.selectedFolder != nil ? L10n.tr("搜索当前文件夹", "Search this folder") : L10n.tr("搜索文件夹、分区或说明", "Search folders, sections or summaries"), text: $model.query)
                                .textFieldStyle(.roundedBorder)
                                .accessibilityLabel(model.selectedFolder != nil ? L10n.tr("搜索当前文件夹", "Search this folder") : L10n.tr("搜索文件夹、分区或说明", "Search folders, sections or summaries"))
                            if !model.query.isEmpty {
                                Button { model.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                                    .buttonStyle(.plain).help(L10n.tr("清除搜索", "Clear search"))
                                    .accessibilityLabel(L10n.tr("清除搜索", "Clear search"))
                            }
                        }.frame(minWidth: 150, idealWidth: 230, maxWidth: 280)
                    }
                }
            }
        // Keep NavigationSplitView at the window root so it owns the title-bar
        // safe area. The activity footer belongs to the detail column and cannot
        // cover the sidebar's connection controls.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .font(.system(size: 14))
        .environment(\.locale, L10n.locale)
        .onReceive(watch.$state) { state in model.excludedModuleIDs = Set(state.hiddenSections.filter { $0.projectID == model.selectedProjectID }.map { $0.fileKey + ":" + $0.nodeID }) }
        .sheet(item: $model.folderSheet) { request in SectionFolderSheet(request: request) }
        .sheet(item: $model.folderAIExportReview) { review in FolderAIExportScopeSheet(review: review) }
        .sheet(item: $model.sectionInfoEditor) { request in SectionInfoEditor(request: request) }
        .sheet(item: $openedSection) { module in SectionDetailSheet(module: module, projectID: model.selectedProjectID) }
        .sheet(item: $openedLooseGroup) { group in LooseSourceSheet(group: group) }
        .sheet(item: $openedChange) { change in ChangeRecordSheet(change: change, onOpen: openSection) }
        .sheet(isPresented: $model.connectionPresented) { ConnectionSheet() }
        .sheet(isPresented: $model.importPresented) { ImportLinkSheet() }
        .sheet(isPresented: $model.focusPresented) { FocusScopeView() }
        .sheet(isPresented: $model.projectManagementPresented) {
            ProjectManagementView(startCreating: projectManagerStartsWithNewProject)
        }
        .sheet(item: $model.organizationSession) { session in AIOrganizationReviewHost(session: session) }
        .sheet(isPresented: $model.settingsPresented) { FigmanSettingsView() }
        .sheet(isPresented: $model.projectPRDPresented) {
            PRDManagementView(projectDirectory: model.projectDirectory, automaticPDF: model.preferences.automaticPRDPDF, isBusy: model.isBusy) { item in
                model.generatePRDPDF(item, project: model.projectDirectory)
            }
        }
        .onChange(of: model.selectedProjectID) { _, _ in
            model.excludedModuleIDs = watch.hiddenModuleIDs(projectID: model.selectedProjectID)
            closeProjectDetails()
        }
        .alert(L10n.tr("操作未完成", "Action not completed"), isPresented: Binding(
            get: { model.errorMessage != nil && !model.connectionPresented && !model.importPresented && !model.projectManagementPresented && !model.focusPresented },
            set: { if !$0 { model.clearError() } }
        )) { Button(L10n.tr("知道了", "OK"), action: model.clearError) }
        message: { Text(model.errorMessage ?? L10n.tr("请稍后重试。", "Try again later.")) }
        .alert(L10n.tr("设计已更新，请复核", "Design updated — Review needed"), isPresented: Binding(
            get: { model.designAlertMessage != nil && !model.isBusy },
            set: { if !$0 { model.designAlertMessage = nil } }
        )) {
            Button(L10n.tr("查看更新", "View updates")) { model.designAlertMessage = nil; destination = .designs; model.showDesignUpdates() }
            Button(L10n.tr("稍后复核", "Review later"), role: .cancel) { model.designAlertMessage = nil }
        } message: { Text(model.designAlertMessage ?? L10n.tr("已有新的设计变化，原有进度保留。", "New design changes are available. Existing progress is preserved.")) }
    }

    private var canBrowseBack: Bool {
        openedSection == nil && destination == .designs && presentation != .board &&
        model.canNavigateUp && !model.isBusy && !model.showChanges
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 11) {
                FigmanMark().frame(width: 33, height: 35)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Layrune").font(.system(size: 21, weight: .bold))
                    Text(L10n.tr("设计归位，开发就绪。", "Designs in place. Ready to build.")).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
            }.padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 17)
            projectSwitcher.padding(.horizontal, 17).padding(.bottom, 13)
            if !model.loadingGroups.isEmpty {
                HStack {
                    Picker(L10n.tr("工作分组", "Work group"), selection: Binding(get: { model.activeLoadingGroupID ?? "" }, set: { id in
                        Task { await model.switchLoadingGroup(id) }
                    })) {
                        ForEach(model.loadingGroups) { Text($0.name).tag($0.id) }
                    }.labelsHidden().id("workbench.loadingGroup.\(L10n.language.rawValue)")
                    Button { Task { await model.manageFocusScopes() } } label: { Image(systemName: "slider.horizontal.3") }
                        .help(L10n.tr("增选内容、重命名或新建工作分组", "Add content, rename or create a work group"))
                }.padding(.horizontal, 17).padding(.bottom, 9).disabled(model.isBusy)
            }
            List {
                Section(L10n.tr("工作空间", "Workspace")) {
                    Button { watch.managerPresented = true } label: {
                        sidebarRow(L10n.tr("更新与通知", "Updates & notifications"), icon: "bell.badge", selected: false, badge: watch.state.unreadCount)
                    }.buttonStyle(.plain)
                        .help(L10n.tr("查看更新、管理订阅与通知，或恢复已隐藏的分区", "View updates, manage subscriptions and notifications, or restore hidden sections"))
                    filterButton(.all, L10n.tr("全部分区", "All sections"), "square.grid.2x2")
                    filterButton(.starred, L10n.tr("已关注", "Starred"), "star")
                    filterButton(.hidden, L10n.tr("已隐藏", "Hidden"), "eye.slash")
                    filterButton(.needsReview, L10n.tr("待复核", "Needs review"), "arrow.triangle.branch")
                    filterButton(.unclassified, L10n.tr("待整理来源", "Unsorted sources"), "tray.full")
                    Button { destination = .designs; model.showDesignUpdates() } label: {
                        sidebarRow(L10n.tr("近期变更", "Recent changes"), icon: "clock.arrow.circlepath", selected: destination == .designs && model.showChanges, badge: model.unreadChangeCount)
                    }.buttonStyle(.plain)
                }
                Section {
                    Button { destination = .designs; model.selectFolder(nil, unfiled: true) } label: {
                        sidebarRow(L10n.tr("未归档分区", "Unfiled sections"), icon: "tray", selected: destination == .designs && model.showsUnfiledSections)
                    }.buttonStyle(.plain)
                    ForEach(model.sectionFolders) { folder in
                        Button { destination = .designs; model.selectFolder(folder.id) } label: {
                            sidebarRow(folder.title, icon: "folder", selected: destination == .designs && model.selectedFolderID == folder.id, badge: folder.sectionIDs.count)
                        }.buttonStyle(.plain)
                            .contextMenu { SectionFolderActions(folder: folder).disabled(model.isBusy) }
                    }
                } header: {
                    HStack {
                        Text(L10n.tr("分区文件夹", "Section folders"))
                        Spacer()
                        Button { model.folderSheet = .init(kind: .create, projectID: model.selectedProjectID) } label: { Image(systemName: "plus") }
                            .buttonStyle(.plain).disabled(model.isBusy)
                            .help(L10n.tr("新建分区文件夹", "New section folder"))
                            .accessibilityLabel(L10n.tr("新建分区文件夹", "New section folder"))
                    }
                }
                Section(L10n.tr("项目管理", "Project management")) {
                    Button { destination = .prd } label: {
                        sidebarRow(L10n.tr("PRD 资料", "PRD documents"), icon: "doc.text", selected: destination == .prd)
                    }.buttonStyle(.plain)
                    Button { destination = .requirements } label: {
                        sidebarRow(L10n.tr("需求与版本", "Requirements & versions"), icon: "square.stack.3d.up", selected: destination == .requirements)
                    }.buttonStyle(.plain)
                }
                Section(L10n.tr("来源文件", "Source files")) {
                    if model.sources.isEmpty {
                        Text(L10n.tr("导入后在这里按页面浏览", "Browse imported designs by page here")).font(.system(size: 12)).foregroundStyle(.secondary).padding(.vertical, 8)
                    }
                    ForEach(model.sources) { source in
                        let expansionKey = model.selectedProjectID + ":" + source.fileKey
                        let selected = destination == .designs && !model.showChanges && !model.hasFolderScope && model.selectedFileKey == source.fileKey && model.selectedPageID == nil && model.selectedSectionParentID == nil
                        DisclosureGroup(isExpanded: Binding(
                            get: { expandedSourceFileKeys.contains(expansionKey) },
                            set: { value in
                                if value { expandedSourceFileKeys.insert(expansionKey) }
                                else { expandedSourceFileKeys.remove(expansionKey) }
                            }
                        )) {
                            Button {
                                destination = .designs
                                model.filter = .all
                                model.selectFile(source.fileKey)
                            } label: {
                                sidebarRow(L10n.tr("全部页面", "All pages"), icon: "square.stack", selected: selected)
                            }.buttonStyle(.plain)
                            ForEach(source.pages) { page in
                                Button {
                                    destination = .designs
                                    model.selectPage(page.id, fileKey: source.fileKey)
                                } label: {
                                    sidebarRow(page.name, icon: "doc", selected: destination == .designs && !model.showChanges && model.selectedFileKey == source.fileKey && model.selectedPageID == page.id)
                                }.buttonStyle(.plain).help(page.name)
                            }
                        } label: {
                            Button {
                                destination = .designs
                                model.filter = .all
                                model.selectFile(source.fileKey)
                                expandedSourceFileKeys.insert(expansionKey)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(source.name).font(.system(size: 14, weight: .medium)).lineLimit(2)
                                    Text(L10n.tr("\(source.pages.count) 页", "\(source.pages.count) pages") + " · " + (source.isComplete ? L10n.tr("已缓存", "Cached") : source.isCompleteForScope ? L10n.tr("所选范围已缓存", "Selected scope cached") : L10n.tr("部分读取", "Partially loaded")))
                                        .font(.system(size: 12)).foregroundStyle(selected ? FigmanStyle.selectionText : Color.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 9).padding(.horizontal, 10)
                                .foregroundStyle(selected ? FigmanStyle.selectionText : Color.primary)
                                .background(selected ? FigmanStyle.selection : .clear, in: RoundedRectangle(cornerRadius: 8))
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                                .accessibilityLabel(L10n.tr("\(source.name)，全部页面", "\(source.name), all pages"))
                                .accessibilityAddTraits(selected ? .isSelected : [])
                                .help(L10n.tr("查看全部页面并展开页面列表", "Show all pages and expand the page list"))
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .frame(minHeight: 0, maxHeight: .infinity)
            VStack(spacing: 13) {
                Divider()
                Button { model.connectionPresented = true } label: {
                    HStack(spacing: 10) {
                        Image(systemName: model.hasCredential ? "person.crop.circle.badge.checkmark" : "person.crop.circle")
                            .font(.title2).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(model.connectedUser ?? (model.hasCredential ? L10n.tr("授权已保存", "Access saved") : model.credentialNeedsUnlock ? L10n.tr("确认 Figma 授权", "Confirm Figma access") : L10n.tr("连接 Figma", "Connect Figma")))
                                .font(.system(size: 14, weight: .medium)).lineLimit(2)
                                .help(model.connectedUser ?? (model.hasCredential ? L10n.tr("授权已保存", "Access saved") : L10n.tr("连接 Figma", "Connect Figma")))
                            Text(model.hasCredential ? L10n.tr("连接保存在本机钥匙串", "Stored in this Mac’s Keychain") : L10n.tr("导入与更新你的设计", "Import and update designs"))
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            .padding(17)
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(1)
        }
    }

    private var projectSwitcher: some View {
        Menu {
            ForEach(model.projects) { project in
                Button {
                    guard project.id != model.selectedProjectID else { return }
                    closeProjectDetails()
                    Task { await model.switchProject(id: project.id) }
                } label: {
                    if project.id == model.selectedProjectID {
                        Label(project.name, systemImage: "checkmark")
                    } else { Text(project.name) }
                }
            }
            Divider()
            Button(L10n.tr("新建项目…", "New project…")) { showProjectManager(creating: true) }
            Button(L10n.tr("管理项目…", "Manage projects…")) { showProjectManager(creating: false) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "folder").font(.system(size: 14))
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.tr("当前项目", "Current project")).font(.system(size: 12)).foregroundStyle(.secondary)
                    Text(model.currentProjectName).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            .padding(11).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.065), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .disabled(model.isBusy)
        .help(L10n.tr("切换、新建或管理项目", "Switch, create or manage projects"))
        .accessibilityLabel(L10n.tr("当前项目：\(model.currentProjectName)。切换或管理项目", "Current project: \(model.currentProjectName). Switch or manage projects"))
    }

    private func showProjectManager(creating: Bool) {
        closeProjectDetails()
        projectManagerStartsWithNewProject = creating
        model.projectManagementPresented = true
    }

    private func closeProjectDetails() {
        openedSection = nil; openedLooseGroup = nil; openedChange = nil
        presentation = .overview
    }

    private var managementHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 20) {
                Text(destination == .prd ? L10n.tr("PRD 资料", "PRD documents") : L10n.tr("需求与版本", "Requirements & versions"))
                    .font(.system(size: 24, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                Picker(L10n.tr("所属项目", "Project"), selection: Binding(get: { model.selectedProjectID }, set: { id in
                    guard id != model.selectedProjectID else { return }
                    closeProjectDetails()
                    Task { await model.switchProject(id: id) }
                })) {
                    ForEach(model.projects) { Text($0.name).tag($0.id) }
                }.font(.system(size: 14)).frame(maxWidth: 300).disabled(model.isBusy).id("workbench.project.\(L10n.language.rawValue)")
            }
            Text(destination == .prd ? L10n.tr("文档与 PDF，关联到项目或设计分区。", "Documents and PDFs linked to projects or design sections.") : L10n.tr("PRD 与设计组成需求，按版本跟进交付。", "Combine PRDs and designs into requirements, then track delivery by version."))
                .font(.system(size: 14)).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24).padding(.vertical, 18)
    }

    @ViewBuilder private var managementContent: some View {
        if destination == .prd {
            PRDManagementView(projectDirectory: model.projectDirectory, automaticPDF: model.preferences.automaticPRDPDF,
                              isBusy: model.isBusy, embedded: true, onOpenRequirements: { destination = .requirements }) { item in
                model.generatePRDPDF(item, project: model.projectDirectory)
            }
        } else {
            RequirementManagementView(projectDirectory: model.projectDirectory, isBusy: model.isBusy) { id in
                if let module = model.groupForID(id)?.module { openSection(module) }
            }
        }
    }

    private func filterButton(_ filter: ModuleFilter, _ title: String, _ icon: String) -> some View {
        Button {
            destination = .designs
            if filter == .needsReview { model.showReviewQueue() }
            else {
                if filter == .hidden { clearSourceFilters() }
                model.filter = filter; model.selectedSectionParentID = nil
                model.showChanges = false; model.selectFile(nil)
            }
        } label: {
            sidebarRow(title, icon: icon, selected: destination == .designs && !model.showChanges && model.filter == filter && model.selectedFileKey == nil && !model.hasFolderScope,
                badge: filter == .needsReview ? model.reviewPendingCount : filter == .hidden ? model.excludedModuleIDs.count : nil)
        }.buttonStyle(.plain)
    }

    private func sidebarRow(_ title: String, icon: String, selected: Bool, badge: Int? = nil) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).frame(width: 18)
            Text(title).font(.system(size: 14, weight: selected ? .semibold : .regular)).lineLimit(2)
            Spacer(minLength: 0)
            if let badge, badge > 0 {
                Text("\(badge)").font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.13), in: Capsule())
                    .accessibilityLabel(L10n.tr("\(badge) 条", "\(badge) items"))
            }
        }
        .foregroundStyle(selected ? FigmanStyle.selectionText : Color.primary)
        .padding(.vertical, 9).padding(.horizontal, 10)
        .background(selected ? FigmanStyle.selection : .clear, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var visibilityFeedback: some View {
        if watch.hiddenBatchUndoProjectID == model.selectedProjectID, let message = watch.hiddenBatchMessage {
            HStack(spacing: 12) {
                Label(message, systemImage: "eye.slash").lineLimit(2)
                Spacer(minLength: 4)
                Button(L10n.tr("撤销", "Undo")) { watch.undoHiddenBatch(projectID: model.selectedProjectID) }
                    .disabled(!watch.canUndoHiddenBatch(projectID: model.selectedProjectID) || model.isBusy)
                if model.filter != .hidden {
                    Button(L10n.tr("查看已隐藏", "View hidden")) { model.selectFolder(nil); model.filter = .hidden }
                }
            }.font(.system(size: 13)).padding(.horizontal, 24).padding(.vertical, 10)
                .background(FigmanStyle.accent.opacity(0.07))
        }
        if let error = watch.errorMessage {
            Label(error, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 24).padding(.bottom, 8)
        }
    }

    @ViewBuilder private var designUpdateBanner: some View {
        let status = model.designSyncPresentation
        let localChanges = model.unreadChangeCount > 0 || model.reviewPendingCount > 0
        let showTransport = status.needsAttention || (model.activeSyncOperation != nil && (localChanges || model.pendingRemoteUpdateCount > 0))
        if showTransport || localChanges {
            VStack(alignment: .leading, spacing: 14) {
                if showTransport {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 16) { syncTransportSummary(status); Spacer(minLength: 10); syncTransportAction(status) }
                            .fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: 12) { syncTransportSummary(status); syncTransportAction(status) }
                    }
                }
                if showTransport && localChanges { Divider() }
                if localChanges {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 16) { designUpdateSummary; Spacer(minLength: 10); designUpdateActions }
                            .fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: 12) { designUpdateSummary; designUpdateActions }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(16)
            .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.orange.opacity(model.preferences.strongDesignAlerts ? 0.8 : 0.25), lineWidth: model.preferences.strongDesignAlerts ? 2 : 1))
            .padding(.horizontal, 26).padding(.bottom, 18)
        }
    }

    private func syncTransportSummary(_ status: DesignSyncPresentation) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: status.symbol).font(.system(size: 20)).foregroundStyle(.orange)
                .frame(width: 38, height: 38)
            VStack(alignment: .leading, spacing: 5) {
                Text(status.title).font(.system(size: 14, weight: .semibold))
                Text(status.detail).font(.system(size: 12)).foregroundStyle(.secondary)
            }.fixedSize(horizontal: false, vertical: true)
        }
    }
    @ViewBuilder private func syncTransportAction(_ status: DesignSyncPresentation) -> some View {
        if status.action != .none {
            Button(status.actionTitle, action: model.performSyncPresentationAction)
                .buttonStyle(FigmanPrimaryButtonStyle()).disabled(model.isBusy).fixedSize()
        } else { ProgressView().controlSize(.small).accessibilityLabel(status.title) }
    }

    private var designUpdateSummary: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(Color.black).frame(width: 38, height: 38)
                .background(Color.orange, in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 5) {
                Text(model.unreadChangeCount > 0
                     ? L10n.tr("\(model.unreadChangeCount) 条变更已保存到本机", "\(model.unreadChangeCount) changes are saved locally")
                     : L10n.tr("本地设计已更新 · \(model.reviewPendingCount) 个分区待复核", "Saved designs updated · \(model.reviewPendingCount) sections need review"))
                    .font(.system(size: 14, weight: .semibold))
                Text(L10n.tr("直接查看即可，无需为这批变更再次同步。\(model.reviewPendingCount) 个分区待复核。", "Review directly; this batch needs no further sync. \(model.reviewPendingCount) sections need review."))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }.fixedSize(horizontal: false, vertical: true)
        }
    }

    private var designUpdateActions: some View {
        HStack(spacing: 12) {
            if model.unreadChangeCount > 0 {
                Button(L10n.tr("查看变更", "Review changes"), action: model.showDesignUpdates).buttonStyle(FigmanPrimaryButtonStyle())
                Button(L10n.tr("本批已阅", "Mark updates read"), action: model.markChangesRead)
                    .buttonStyle(.bordered).foregroundStyle(Color.primary).fixedSize()
                    .disabled(model.isBusy)
                    .help(L10n.tr("只清除未读更新提醒，不代表已逐个完成分区复核", "Clears unread reminders only; sections still need individual review"))
            } else {
                Button(L10n.tr("查看待复核", "Review sections"), action: model.showReviewQueue).buttonStyle(FigmanPrimaryButtonStyle())
            }
        }
    }

    private var parentSection: ModuleRecord? {
        guard let id = model.selectedSectionParentID else { return nil }
        return model.allModules.first { $0.id == id || $0.nodeID == id }
    }
    private var scopeTitle: String {
        if model.showChanges { return L10n.tr("近期变更", "Recent changes") }
        if model.filter == .unclassified { return L10n.tr("待整理来源", "Unsorted sources") }
        if let parentSection { return model.displayTitle(for: parentSection) }
        if let folder = model.selectedFolder { return folder.title }
        if model.showsUnfiledSections { return L10n.tr("未归档分区", "Unfiled sections") }
        if let page = model.sources.flatMap(\.pages).first(where: { $0.id == model.selectedPageID }) { return page.name }
        if let source = model.sources.first(where: { $0.fileKey == model.selectedFileKey }) { return source.name }
        switch model.filter {
        case .hidden: return L10n.tr("已隐藏的分区", "Hidden sections")
        case .starred: return L10n.tr("已关注的分区", "Starred sections")
        case .needsReview: return L10n.tr("待复核的分区", "Sections needing review")
        default: return L10n.tr("全部分区", "All sections")
        }
    }

    private var contentHeader: some View {
        VStack(alignment: .leading, spacing: 14) {
            if model.hasFolderScope && parentSection == nil {
                Button { model.selectFolder(nil, preservingFilters: true) } label: {
                    Label(L10n.tr("全部分区", "All sections"), systemImage: "chevron.left")
                }.buttonStyle(.plain).foregroundStyle(FigmanStyle.accent)
            }
            if parentSection != nil {
                HStack(spacing: 9) {
                    Button { model.leaveSection() } label: { Label(L10n.tr("返回上一级", "Back to parent"), systemImage: "chevron.left") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                    Text("/").foregroundStyle(.tertiary)
                    Text(L10n.tr("子分区", "Nested sections")).foregroundStyle(.secondary)
                }.font(.system(size: 12))
            }
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(scopeTitle).font(.system(size: 24, weight: .semibold)).lineLimit(2)
                    if model.showChanges || model.filter == .unclassified {
                        Text(model.showChanges ? L10n.tr("查看改动，复核受影响的分区。", "Inspect changes and review affected sections.") : L10n.tr("分区外的页面、说明与零散图层。", "Pages, notes and loose layers outside sections."))
                            .font(.system(size: 14)).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if !model.showChanges && model.filter != .unclassified {
                    Picker(L10n.tr("展示方式", "View"), selection: $presentation) {
                        ForEach(SectionPresentation.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                    }.pickerStyle(.segmented).frame(width: 244).id("workbench.presentation.\(L10n.language.rawValue)")
                }
            }
            if parentSection != nil || model.selectedFolder != nil {
                HStack(spacing: 14) {
                if let parentSection {
                    Button(L10n.tr("查看整体预览", "Preview whole section")) { openSection(parentSection) }.disabled(model.isBusy).fixedSize()
                }
                if let folder = model.selectedFolder, !model.showChanges {
                    Button { model.exportAIContext(for: folder) } label: { Label(L10n.tr("导出给 AI", "Export for AI"), systemImage: "square.and.arrow.up") }
                        .disabled(model.isBusy || model.exportPhase != nil || model.authorizingFeature || folder.sectionIDs.isEmpty).fixedSize()
                    SectionFolderStatusMenu(folder: folder)
                    if model.folderReviewCount(folder) > 0 {
                        SectionFolderReviewMenu(folder: folder, count: model.folderReviewCount(folder))
                            .foregroundStyle(.orange).fixedSize()
                    }
                    Button(L10n.tr("编辑成员", "Edit members")) { model.folderSheet = .init(kind: .members, projectID: model.selectedProjectID, folder: folder) }
                        .disabled(model.isBusy).fixedSize()
                    Menu { SectionFolderActions(folder: folder) } label: {
                        Label(L10n.tr("管理文件夹", "Manage folder"), systemImage: "folder.badge.gearshape")
                    }.disabled(model.isBusy).fixedSize()
                }
                    Spacer(minLength: 0)
                }
            }
            if let folder = model.selectedFolder {
                let loaded = Set(model.allModules.map(\.id))
                let missing = folder.sectionIDs.filter { !loaded.contains($0) }.count
                if missing > 0 {
                    Text(L10n.tr("另有 \(missing) 个成员不在当前加载范围；关联已保留，不会自动下载。", "\(missing) members are outside the loaded scope. Links are preserved without downloading."))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            if model.isFolderOverview && !model.sectionFolders.isEmpty {
                Text(model.statusFilter != nil ? L10n.tr("按文件夹整体状态筛选；进入后可按成员状态继续筛选。", "Filters folder status here; filter individual members after opening.") : model.hasSectionCriteria ? L10n.tr("文件夹显示匹配数量，打开后查看结果。", "Folders show matching counts. Open a folder to view results.") : L10n.tr("已归档的分区收在文件夹内，打开文件夹查看。", "Filed sections stay inside their folders. Open a folder to browse."))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            } else if model.filter == .hidden {
                Text(L10n.tr("隐藏只影响本机列表；选中后可批量恢复，设计与进度保留。", "Hidden sections stay on this Mac. Select to restore; designs and progress are preserved."))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            if !model.showChanges && model.filter != .unclassified {
                HStack(spacing: 15) {
                    Text(model.isBusy && model.sources.isEmpty ? L10n.tr("正在加载…", "Loading…") : model.isFolderOverview && !model.visibleFolders.isEmpty ? L10n.tr("\(model.visibleFolders.count) 个文件夹 · \(model.modules.count) 个未归档分区", "\(model.visibleFolders.count) folders · \(model.modules.count) unfiled sections") : L10n.tr("\(model.modules.count) 个分区", "\(model.modules.count) sections")).font(.system(size: 14, weight: .medium))
                    if hasSourceFilters {
                        Label(L10n.tr("已筛选", "Filtered"), systemImage: "line.3.horizontal.decrease.circle")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    if model.sources.contains(where: { !$0.isCompleteForScope }) {
                        Label(L10n.tr("部分内容未缓存", "Some content is not cached"), systemImage: "externaldrive")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if presentation == .overview {
                        Menu {
                            ForEach(SectionSort.allCases) { sort in
                                Button { model.sectionSort = sort } label: {
                                    if model.sectionSort == sort { Label(sort.title, systemImage: "checkmark") }
                                    else { Text(sort.title) }
                                }
                            }
                        } label: { Label(model.sectionSort.title, systemImage: "arrow.up.arrow.down") }
                            .menuStyle(.borderlessButton).fixedSize()
                            .accessibilityLabel(L10n.tr("排序：", "Sort: ") + model.sectionSort.title)
                    } else {
                        Text(L10n.tr("看板 · 手动顺序", "Board · manual order")).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                if hasSourceFilters && !filtersExpanded { activeFilterSummary }
                VStack(alignment: .leading, spacing: 0) {
                    Button { filtersExpanded.toggle() } label: {
                        HStack(spacing: 6) {
                            Image(systemName: filtersExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                            Text(L10n.tr("筛选与排序", "Filter & sort")).font(.system(size: 14, weight: .medium))
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.tr("筛选与排序", "Filter & sort"))
                    .accessibilityValue(filtersExpanded ? L10n.tr("已展开", "Expanded") : L10n.tr("已收起", "Collapsed"))
                    if filtersExpanded {
                        sourceFilters.padding(.top, 12)
                    }
                }
            }
        }
        .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 16)
    }

    private struct ActiveSourceFilter: Identifiable {
        let id: String
        let title: String
        let clear: () -> Void
    }
    private var activeSourceFilters: [ActiveSourceFilter] {
        var result: [ActiveSourceFilter] = []
        if let value = model.platformFilter { result.append(.init(id: "platform", title: platformTitle(value), clear: { model.platformFilter = nil })) }
        if let value = model.statusFilter { result.append(.init(id: "status", title: value.title, clear: { model.statusFilter = nil })) }
        if model.visibilityFilter != .all { result.append(.init(id: "visibility", title: model.visibilityFilter.title, clear: { model.visibilityFilter = .all })) }
        if model.prdAssociationFilter != .all { result.append(.init(id: "prd", title: model.prdAssociationFilter.title, clear: { model.prdAssociationFilter = .all })) }
        if model.userEditFilter != .all { result.append(.init(id: "edits", title: L10n.tr("本地编辑：", "Local edits: ") + model.userEditFilter.title, clear: { model.userEditFilter = .all })) }
        if !model.query.isEmpty { result.append(.init(id: "query", title: L10n.tr("搜索：", "Search: ") + model.query, clear: { model.query = "" })) }
        return result
    }
    private var activeFilterSummary: some View {
        let filters = activeSourceFilters
        return HStack(spacing: 8) {
            ForEach(Array(filters.prefix(2))) { filter in
                Button(action: filter.clear) {
                    HStack(spacing: 5) { Text(filter.title).lineLimit(1); Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)) }
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(FigmanStyle.selection, in: Capsule())
                }.buttonStyle(.plain).foregroundStyle(FigmanStyle.selectionText)
                    .accessibilityLabel(L10n.tr("移除筛选：", "Remove filter: ") + filter.title)
                    .help(L10n.tr("移除筛选：", "Remove filter: ") + filter.title)
            }
            if filters.count > 2 {
                Menu(L10n.tr("另 \(filters.count - 2) 条", "\(filters.count - 2) more")) {
                    ForEach(Array(filters.dropFirst(2))) { filter in
                        Button(L10n.tr("移除：", "Remove: ") + filter.title, action: filter.clear)
                    }
                }.fixedSize()
            }
            Spacer(minLength: 4)
            Button(L10n.tr("清除筛选", "Clear filters"), action: clearSourceFilters).fixedSize()
        }.font(.system(size: 12)).frame(height: 30)
    }

    private var hasSourceFilters: Bool {
        model.platformFilter != nil || model.statusFilter != nil || model.visibilityFilter != .all || model.prdAssociationFilter != .all || model.userEditFilter != .all || !model.query.isEmpty
    }

    private var sourceFilters: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 290), spacing: 20, alignment: .leading)], alignment: .leading, spacing: 12) {
            Menu {
                Button(L10n.tr("全部平台", "All platforms")) { model.platformFilter = nil }
                Divider()
                ForEach(sectionPlatformTags, id: \.id) { tag in
                    Button(tag.title) { model.platformFilter = tag.id }
                }
            } label: {
                Label(model.platformFilter.map(platformTitle) ?? L10n.tr("全部平台", "All platforms"), systemImage: "tag")
            }.menuStyle(.borderlessButton).frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                Button(L10n.tr("全部状态", "All statuses")) { model.statusFilter = nil }
                Divider()
                ForEach(sectionStatuses) { status in
                    Button(status.title) { model.statusFilter = status }
                }
            } label: {
                Label(model.statusFilter?.title ?? L10n.tr("全部状态", "All statuses"), systemImage: "circle.lefthalf.filled")
            }.menuStyle(.borderlessButton).frame(maxWidth: .infinity, alignment: .leading)
            Picker(L10n.tr("显示范围", "Visibility"), selection: $model.visibilityFilter) {
                ForEach(SourceVisibilityFilter.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.menu).id("workbench.visibilityFilter.\(L10n.language.rawValue)")
            Picker(L10n.tr("关联 PRD", "Linked PRD"), selection: $model.prdAssociationFilter) {
                ForEach(PRDAssociationFilter.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.menu).id("workbench.prdAssociationFilter.\(L10n.language.rawValue)")
            Picker(L10n.tr("本地编辑", "Local edits"), selection: $model.userEditFilter) {
                ForEach(SectionUserEditFilter.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.menu).id("workbench.userEditFilter.\(L10n.language.rawValue)")
                .help(L10n.tr("按是否自定义标题、资料摘要、开发备注或平台标签筛选；AI 整理应用后也计入本地编辑。", "Filter by custom titles, material summaries, development notes or platform tags. Applied AI suggestions also count as local edits."))
            if presentation == .overview {
                Picker(L10n.tr("排序", "Sort"), selection: $model.sectionSort) {
                    ForEach(SectionSort.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.menu).id("workbench.sectionSort.\(L10n.language.rawValue)")
            } else {
                Text(L10n.tr("看板按手动顺序排列", "Board uses manual order")).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Button(L10n.tr("清除筛选", "Clear filters"), action: clearSourceFilters).disabled(!hasSourceFilters)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .font(.system(size: 14)).controlSize(.regular)
    }

    private func clearSourceFilters() {
        model.query = ""; model.platformFilter = nil; model.statusFilter = nil; model.visibilityFilter = .all; model.prdAssociationFilter = .all; model.userEditFilter = .all
    }

    private var emptyContent: some View {
        let paused = !model.state.snapshots.isEmpty && model.state.snapshots.values.allSatisfy { $0.focusScope.isEmpty }
        return VStack(spacing: 15) {
            Spacer()
            if model.isBusy && model.sources.isEmpty {
                ProgressView().controlSize(.large)
                Text(L10n.tr("正在准备工作台", "Preparing workspace")).font(.title2.weight(.semibold))
                Text(model.activityText).font(.system(size: 14)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            } else if model.filter == .hidden && !hasSourceFilters {
                Image(systemName: "eye").font(.system(size: 40)).foregroundStyle(.secondary)
                Text(model.excludedModuleIDs.isEmpty ? L10n.tr("没有已隐藏的分区", "No hidden sections") : L10n.tr("隐藏记录不在当前加载范围", "Hidden records are outside the loaded scope")).font(.title2.weight(.semibold))
                Text(model.excludedModuleIDs.isEmpty ? L10n.tr("恢复的分区已回到原文件夹或全部分区。", "Restored sections return to their folder or All sections.") : L10n.tr("还有 \(model.excludedModuleIDs.count) 条隐藏记录，可直接管理，无需加载设计。", "\(model.excludedModuleIDs.count) hidden records remain. Manage them without loading designs.")).foregroundStyle(.secondary)
                if !model.excludedModuleIDs.isEmpty {
                    Button(L10n.tr("管理隐藏记录", "Manage hidden records")) { watch.managerInitialTab = 2; watch.managerPresented = true }
                }
                Button(L10n.tr("返回全部分区", "Back to All sections")) { model.selectFolder(nil) }
            } else if model.hasFolderScope && !hasSourceFilters {
                Image(systemName: "folder").font(.system(size: 44)).foregroundStyle(FigmanStyle.accent)
                Text(model.selectedFolder == nil ? L10n.tr("当前没有未归档分区", "No unfiled sections") : L10n.tr("文件夹里暂无可显示的分区", "No loaded sections in this folder")).font(.title2.weight(.semibold))
                Text(L10n.tr("可从全部分区批量移入，或在「管理成员」中选择。", "Move sections here from All sections, or choose Manage members.")).foregroundStyle(.secondary)
                if let folder = model.selectedFolder {
                    Button(L10n.tr("管理成员", "Manage members")) { model.folderSheet = .init(kind: .members, projectID: model.selectedProjectID, folder: folder) }
                        .buttonStyle(FigmanPrimaryButtonStyle()).disabled(model.isBusy)
                }
                Button(L10n.tr("查看全部分区", "View all sections")) { model.selectFolder(nil) }
            } else {
                FigmanMark().frame(width: 61, height: 67)
                Text(paused ? L10n.tr("已暂停加载设计", "Design loading paused") : model.sources.isEmpty ? L10n.tr("把设计收进 Layrune", "Bring designs into Layrune") : L10n.tr("当前没有匹配的分区", "No matching sections")).font(.title2.weight(.semibold))
                Text(paused ? L10n.tr("开发状态与备注已保留，选择加载范围即可继续。", "Progress and notes are preserved. Choose a loading scope to continue.") : model.sources.isEmpty ? L10n.tr("一个链接，选择你需要的页面和分区，随时找到需要的画面。", "Paste one URL, choose the pages and sections you need, and find any screen quickly.") : hasSourceFilters ? L10n.tr("没有分区符合当前筛选。可清除筛选，或调整本地编辑、状态等条件。", "No sections match these filters. Clear them or adjust conditions such as local edits and status.") : L10n.tr("试试其他页面；分区外的图层保留在“待整理来源”。", "Try another page. Layers outside sections remain in Unsorted sources."))
                .font(.system(size: 14)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                if model.sources.isEmpty && !paused {
                    Button(L10n.tr("导入 Figma 链接", "Import Figma URL")) { model.importPresented = true }
                        .buttonStyle(FigmanPrimaryButtonStyle())
                } else if paused {
                    Button(L10n.tr("选择加载范围", "Choose loading scope")) { Task { await model.manageFocusScopes() } }.disabled(model.isBusy)
                } else {
                    Button(L10n.tr("清除筛选", "Clear filters"), action: clearSourceFilters)
                }
            }
            Spacer()
        }.padding(40).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var looseSourceContent: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 290, maximum: 450), spacing: 18)], spacing: 18) {
                ForEach(model.looseSourceGroups) { group in
                    Button { openedLooseGroup = group } label: {
                        VStack(alignment: .leading, spacing: 18) {
                            HStack {
                                Image(systemName: "tray.full").font(.system(size: 34, weight: .ultraLight)).foregroundStyle(.secondary)
                                Spacer()
                                Text("\(group.nodes.count)").font(.system(size: 28, weight: .light, design: .rounded)).monospacedDigit()
                            }
                            VStack(alignment: .leading, spacing: 6) {
                                Text(group.pageName).font(.headline)
                                Text(L10n.tr("分区外的直属来源 · 可逐层展开", "Direct sources outside sections · Expand to inspect")).font(.system(size: 12)).foregroundStyle(.secondary)
                            }
                            HStack { Text(L10n.tr("查看来源", "View source")).font(.system(size: 14)); Spacer(); Image(systemName: "arrow.up.right").font(.system(size: 12)) }
                        }
                        .padding(22).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.secondary.opacity(0.14)))
                    }.buttonStyle(.plain)
                }
            }.padding(24)
        }
    }

    private var matchingChanges: [DesignChange] {
        let query = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.changes.filter { query.isEmpty || $0.moduleName.localizedCaseInsensitiveContains(query) || $0.nodeID.contains(query) || $0.summary.localizedCaseInsensitiveContains(query) }
    }

    private var changesContent: some View {
        VStack(spacing: 0) {
            if model.removedReviewCount > 0 {
                HStack(spacing: 12) {
                    Label(L10n.tr("\(model.removedReviewCount) 个已移除分区待确认", "\(model.removedReviewCount) removed sections need acknowledgement"), systemImage: "archivebox")
                        .font(.system(size: 14, weight: .medium))
                    Spacer()
                    Button(L10n.tr("查看待确认移除", "Review removed sections")) { openedChange = model.removedReviewChanges.first }
                        .disabled(model.isBusy)
                }
                .padding(16)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal, 24).padding(.top, 16)
            }
            if matchingChanges.isEmpty {
                ContentUnavailableView(L10n.tr("暂无设计变更", "No design changes yet"), systemImage: "clock.badge.checkmark", description: Text(L10n.tr("首次导入建立来源基线。之后同步出现新增、修改或移除，会在这里记录。", "The first import creates a baseline. Later additions, edits and removals appear here after sync.")))
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(matchingChanges) { change in
                            Button { openedChange = change } label: {
                                HStack(alignment: .top, spacing: 18) {
                                    ChangeBadge(kind: change.kind)
                                    VStack(alignment: .leading, spacing: 7) {
                                        Text(change.moduleName).font(.body.weight(.medium))
                                        Text(change.summary).font(.system(size: 14)).foregroundStyle(.secondary).lineLimit(2)
                                    }
                                    Spacer(minLength: 12)
                                    Text(change.date, format: .dateTime.month().day().hour().minute())
                                        .font(.system(size: 12)).foregroundStyle(.secondary)
                                    Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(.tertiary)
                                }
                                .padding(18).frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
                                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.12)))
                            }.buttonStyle(.plain)
                        }
                    }.padding(24)
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var activityBar: some View {
        let exporting = model.exportPhase != nil
        let busy = model.isBusy || exporting
        let status = model.exportPhase ?? (busy ? model.activityText : (model.infoMessage ?? L10n.tr("设计快照与开发记录保存在本机", "Design snapshots and development records are stored locally")))
        let total = max(0, model.exportTotal)
        let completed = min(total, max(0, model.exportCompleted))
        return VStack(spacing: 0) {
            Divider()
            HStack(spacing: 9) {
                if busy {
                    ProgressView().controlSize(.regular).frame(width: 18, height: 18)
                        .accessibilityHidden(true)
                }
                else { Image(systemName: "externaldrive").foregroundStyle(.secondary) }
                VStack(alignment: .leading, spacing: 5) {
                    Text(status).fontWeight(busy ? .medium : .regular)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true).help(status)
                    if exporting && total > 0 {
                        HStack(spacing: 9) {
                            ProgressView(value: Double(completed), total: Double(total))
                                .frame(maxWidth: 160).tint(Color.accentColor)
                                .accessibilityLabel(L10n.tr("导出项目进度", "Export progress"))
                                .accessibilityValue(L10n.tr("\(completed) / \(total) 项", "\(completed) / \(total) items"))
                            Text(L10n.tr("\(completed) / \(total) 项", "\(completed) / \(total) items")).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
                if exporting {
                    if let startedAt = model.exportStartedAt { ExportElapsedTime(startedAt: startedAt).fixedSize() }
                    Button(model.exportCancelling ? L10n.tr("正在取消…", "Cancelling…") : L10n.tr("取消导出", "Cancel export"), action: model.cancelExport)
                        .disabled(model.exportCancelling).controlSize(.small).fixedSize()
                } else if model.syncStartedAt != nil {
                    Button(model.syncCancelling ? L10n.tr("正在取消…", "Cancelling…") : L10n.tr("取消同步", "Cancel sync"), action: model.cancelSync)
                        .disabled(!model.canCancelSync)
                        .fixedSize()
                }
                if model.lastAIExportURL != nil {
                    Button(L10n.tr("查看 AI 导出", "Show AI export"), action: model.showAIExportInFinder).buttonStyle(.link)
                        .fixedSize()
                }
                Spacer(minLength: 12)
                DesignSyncStatusButton().frame(maxWidth: 245, alignment: .trailing).layoutPriority(1)
            }.font(.system(size: 12)).padding(.horizontal, 18).padding(.vertical, 10).background(.bar)
        }
    }

    private func openSection(_ module: ModuleRecord) {
        model.openSection(module)
        openedSection = module
    }
}

private enum WorkbenchDestination { case designs, prd, requirements }

// Keep the local wrapper name so existing call sites stay unchanged.
// Geometry comes from the same source as the website mark and macOS icon.
private struct FigmanMark: View {
    var body: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            LayruneBrandMark(size: side)
                .frame(width: geometry.size.width, height: geometry.size.height)
        }.accessibilityHidden(true)
    }
}

private struct LooseSourceSheet: View {
    @Environment(\.dismiss) private var dismiss
    let group: LooseSourceGroup
    @State private var query = ""
    @State private var limit = 50
    @State private var inspected: SourceNode?
    private var filtered: [SourceNode] { group.nodes.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.id.contains(query) } }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Text(group.pageName).font(.title2.weight(.semibold))
                    Text(L10n.tr("\(group.nodes.count) 个分区外直属来源 · 展开可查看深层内容", "\(group.nodes.count) sources outside sections · Expand to inspect nested content")).font(.system(size: 14)).foregroundStyle(.secondary)
                }
                Spacer()
                Button(L10n.tr("关闭", "Close")) { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(24)
                .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
            TextField(L10n.tr("搜索本层名称或 nodeId", "Search names or node IDs at this level"), text: $query).textFieldStyle(.roundedBorder).padding(.horizontal, 24).padding(.bottom, 16)
                .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(filtered.prefix(limit))) { node in
                        SourceTreeNode(fileKey: group.fileKey, node: node) { inspected = $0 }
                        Divider()
                    }
                    if filtered.count > limit {
                        Button(L10n.tr("继续显示（剩余 \(filtered.count - limit)）", "Show more (\(filtered.count - limit) remaining)")) { limit += 50 }.padding(.vertical, 14)
                    }
                }.padding(24)
            }
            .frame(minHeight: 0, maxHeight: .infinity)
            Divider()
            Text(L10n.tr("这些来源没有变成开发任务，也未因隐藏、重名或缺少分区而被丢弃。", "These sources are preserved as reference data, including hidden, duplicate-name and unsectioned layers."))
                .font(.system(size: 12)).foregroundStyle(.secondary).padding(14)
                .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
        }
        .figmanSheetFrame(width: 1040, preferredHeight: 760)
        .sheet(item: $inspected) { node in NodeImageSheet(fileKey: group.fileKey, node: node) }
        .onChange(of: query) { _, _ in limit = 50 }
    }
}

private struct ChangeRecordSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let change: DesignChange
    let onOpen: (ModuleRecord) -> Void
    private var retainedProgress: ModuleProgress? { model.state.progress[change.fileKey + ":" + change.nodeID] }
    var body: some View {
        VStack(spacing: 0) {
            HStack { ChangeBadge(kind: change.kind); Spacer(); Button(L10n.tr("关闭", "Close")) { dismiss() }.keyboardShortcut(.cancelAction) }
                .padding(.horizontal, 28).padding(.vertical, 20)
                .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(change.moduleName).font(.title.weight(.semibold)).textSelection(.enabled)
                    Text(change.summary).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    LabeledContent(L10n.tr("记录时间", "Recorded"), value: L10n.date(change.date))
                    LabeledContent(L10n.tr("来源节点", "Source node"), value: change.nodeID).textSelection(.enabled)
                    if let module = model.allModules.first(where: { $0.fileKey == change.fileKey && $0.nodeID == change.nodeID }) {
                        Button(L10n.tr("打开分区", "Open section")) {
                            dismiss()
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(250))
                                onOpen(module)
                            }
                        }.buttonStyle(FigmanPrimaryButtonStyle())
                    } else if change.kind == .removed {
                        VStack(alignment: .leading, spacing: 13) {
                            Label(L10n.tr("来源暂不可用，本地记录仍保留", "Source unavailable · Local records preserved"), systemImage: "archivebox")
                                .font(.headline)
                            Text(L10n.tr("同步检测到来源已移除。这里保留的是你的开发记录，不把来源移除当作工作完成或进度删除。", "Sync detected that the source was removed. Development records are retained; source removal does not complete work or erase progress."))
                                .font(.system(size: 14)).foregroundStyle(.secondary)
                            if let progress = retainedProgress {
                                LabeledContent(L10n.tr("统一状态", "Overall status"), value: progress.platforms["general"]?.status.title ?? L10n.tr("未设置", "Not set"))
                                LabeledContent(L10n.tr("关注", "Star"), value: progress.starred ? L10n.tr("已关注", "Starred") : L10n.tr("未关注", "Not starred"))
                                if progress.platforms["general"]?.needsReview == true {
                                    HStack {
                                        Text(L10n.tr("保留待复核标记", "Review flag preserved")).font(.system(size: 12)).foregroundStyle(.orange)
                                        Spacer()
                                        if model.canAcknowledgeRemoval(change) {
                                            Button(L10n.tr("确认已知悉移除", "Acknowledge removal")) { model.acknowledgeRemoval(change) }
                                                .disabled(model.isBusy)
                                        }
                                    }
                                }
                                Text(L10n.tr("保留备注", "Preserved notes")).font(.system(size: 14, weight: .medium))
                                Text(progress.notes.isEmpty ? L10n.tr("未记录备注", "No notes recorded") : progress.notes)
                                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            } else { Text(L10n.tr("此前没有记录开发状态或备注。", "No previous development status or notes were recorded.")).font(.system(size: 14)).foregroundStyle(.secondary) }
                        }
                        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                    }
                    if let url = nodeURL(fileKey: change.fileKey, nodeID: change.nodeID) { Link(L10n.tr("查看 Figma 来源 ↗", "View Figma source ↗"), destination: url).font(.system(size: 12)) }
                }
                .padding(28)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 0, maxHeight: .infinity)
        }.figmanSheetFrame(width: 720, preferredHeight: 600)
    }
}

private struct ChangeBadge: View {
    let kind: ChangeKind
    private var color: Color { switch kind { case .added: return .green; case .modified: return .blue; case .removed: return .orange } }
    var body: some View {
        Text(kind.title).font(.system(size: 12, weight: .medium)).foregroundStyle(color)
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(color.opacity(0.09), in: Capsule())
    }
}

/// Draw the disabled state explicitly: a disabled native prominent/default button can
/// lose both its fill and label against a light sheet on the current macOS runtime.
struct FigmanPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(isEnabled ? FigmanStyle.onAccent : Color(nsColor: .secondaryLabelColor))
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .background {
                RoundedRectangle(cornerRadius: 7)
                    .fill(isEnabled ? FigmanStyle.accent : Color(nsColor: .controlBackgroundColor))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(isEnabled ? Color.clear : Color(nsColor: .separatorColor), lineWidth: 1)
            }
            .opacity(isEnabled && configuration.isPressed ? 0.82 : 1)
            .fixedSize(horizontal: true, vertical: false)
    }
}

struct ConnectionSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var token = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 7) {
                Label(L10n.tr("连接 Figma", "Connect Figma"), systemImage: "person.crop.circle.badge.checkmark")
                    .font(.title2.weight(.semibold))
                Text(L10n.tr("连接后读取你有权限的设计，本地项目与进度保持独立。", "Read designs you can access. Local projects and progress remain independent."))
                    .foregroundStyle(.secondary)
            }
            Form {
                if model.hasCredential {
                    LabeledContent(L10n.tr("当前账号", "Current account"), value: model.connectedUser ?? L10n.tr("已保存到本机钥匙串", "Saved in this Mac’s Keychain"))
                    LabeledContent(L10n.tr("连接方式", "Connection method"), value: model.currentAuthenticationTitle)
                }
                if model.credentialNeedsUnlock || model.checkingSavedCredential {
                    Section(L10n.tr("恢复已有授权", "Restore existing access")) {
                        if model.checkingSavedCredential {
                            Label(L10n.tr("正在检查已保存的授权，本地内容可以继续使用。", "Checking saved access. Local content remains available."), systemImage: "key")
                                .font(.system(size: 13))
                        }
                        Text(L10n.tr("macOS 需要确认新版应用的钥匙串访问。点击下方按钮后，请在系统窗口完成确认，无需重新填写 PAT。", "macOS needs to confirm Keychain access for the updated app. Click below and confirm in the system dialog. You do not need to re-enter the PAT."))
                            .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                        Button(L10n.tr("确认已有 Figma 授权", "Confirm existing Figma access")) {
                            Task { if await model.unlockSavedCredential() { dismiss() } }
                        }.disabled(model.isBusy)
                    }
                }
                Section(L10n.tr("网页登录", "Browser sign-in")) {
                    Text(model.webSignInSetupMessage)
                        .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                    if model.webSignInBusy {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text(model.webSignInStatus).font(.system(size: 13))
                        }
                        Button(L10n.tr("取消网页登录", "Cancel sign-in")) { model.cancelWebSignIn() }
                            .disabled(model.webSignInCommitting)
                    } else {
                        Button(L10n.tr("使用浏览器登录 Figma", "Sign in to Figma in browser")) { model.beginWebSignIn() }
                            .disabled(!model.webSignInAvailable || model.isBusy)
                    }
                    if let configuration = model.oauthConfiguration {
                        LabeledContent(L10n.tr("授权服务", "Authorization service"), value: configuration.brokerBaseURL.host ?? "")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    } else {
                        DisclosureGroup(L10n.tr("网页登录还缺什么", "Browser sign-in setup")) {
                            Text(L10n.tr("需由 Layrune 提供方登记 Figma OAuth 应用，配置 HTTPS 回调与换票/续期服务，再把公开配置加入安装包。Client Secret 仅留在服务端，不需要普通用户填写。", "The Layrune provider must register a Figma OAuth app, configure HTTPS callbacks and token exchange/refresh, then include the public settings in the app. Client secrets stay on the server; users never enter them."))
                                .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                            Link(L10n.tr("查看 Figma 官方接入要求 ↗", "Figma integration requirements ↗"), destination: URL(string: "https://developers.figma.com/docs/rest-api/oauth-apps/")!)
                        }
                    }
                }
                Section(L10n.tr("个人访问令牌 · 支持项目目录", "Personal access token · Directory support")) {
                    SecureField(L10n.tr("个人访问令牌（PAT）", "Personal access token (PAT)"), text: $token)
                        .textContentType(.password)
                        .textFieldStyle(.roundedBorder)
                        .disabled(model.isBusy)
                    Text(L10n.tr("令牌只保存到 macOS 钥匙串，不会写入工作区、备份或日志。", "Tokens are stored only in macOS Keychain, never in workspaces, backups or logs."))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Section(L10n.tr("如何准备", "Get started")) {
                    Text(L10n.tr("在 Figma 设置的 Security 中生成个人访问令牌，勾选 current_user:read、file_content:read。导入项目或团队目录还需 folders:read。无需编辑文件的权限。", "Generate a PAT in Figma Settings → Security with current_user:read and file_content:read. Directory import also needs folders:read. File editing permission is not needed."))
                        .font(.system(size: 14))
                    Link(L10n.tr("打开 Figma 令牌设置说明 ↗", "Figma token setup guide ↗"), destination: URL(string: "https://developers.figma.com/docs/rest-api/authentication/")!)
                    Text(L10n.tr("公开 OAuth 不支持整目录读取。PAT 或具备 folders:read 的团队私有 OAuth 可从你提供的一个目录链接读取可见文件；无法自动列出整个账号的所有团队。", "Public OAuth cannot read entire directories. A PAT or private team OAuth app with folders:read can discover visible files from a supplied directory URL; it cannot automatically list every team in your account."))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .frame(minHeight: 260, idealHeight: 440, maxHeight: 520)
            if let error = model.errorMessage {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.system(size: 14)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if model.hasCredential {
                    Button(L10n.tr("断开当前授权", "Disconnect access"), role: .destructive) {
                        Task { await model.disconnect(); token = "" }
                    }
                    .disabled(model.isBusy)
                }
                Spacer()
                Button(L10n.tr("取消", "Cancel")) { token = ""; dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.isBusy)
                Button {
                    Task {
                        let candidate = token.trimmingCharacters(in: .whitespacesAndNewlines)
                        model.clearError()
                        if await model.connect(token: candidate) {
                            token = ""
                            dismiss()
                        }
                    }
                } label: {
                    if model.isBusy {
                        HStack(spacing: 7) {
                            ProgressView().controlSize(.small)
                            Text(L10n.tr("正在验证…", "Verifying…"))
                        }
                    }
                    else { Text(L10n.tr("验证并保存授权", "Verify and save access")) }
                }
                .buttonStyle(FigmanPrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.isBusy)
            }
        }
        .padding(24)
        .frame(width: 640)
        .interactiveDismissDisabled(model.isBusy)
        .onAppear { model.clearError() }
        .onDisappear { token = "" }
    }
}

private struct ImportLinkSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var attempted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Label(L10n.tr("导入设计", "Import designs"), systemImage: "link")
                    .font(.title2.weight(.semibold))
                Text(L10n.tr("复制 Figma 浏览器地址栏中的文件或文件夹链接，导入到当前 Layrune 项目。", "Copy a Figma file or folder URL from your browser and import it into this Layrune project."))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.tr("Figma 链接", "Figma URL")).font(.system(size: 14, weight: .medium))
                TextField("https://www.figma.com/design/…", text: $input)
                    .textFieldStyle(.roundedBorder)
                    .disabled(model.isBusy)
                    .accessibilityLabel(L10n.tr("Figma 文件或项目文件夹链接", "Figma file or project folder URL"))
                Text(L10n.tr("先读取目录，再选择需要关注的页面或分区。只加载所选内容，不用逐个复制模块链接。", "Discover the catalog, then choose pages and sections. Only selected content is loaded; no need to copy each module URL."))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            ImportResourceWarning()
            if !model.hasCredential {
                HStack(alignment: .top, spacing: 9) {
                    Image(systemName: "person.crop.circle.badge.exclamationmark")
                    Text(L10n.tr("首次使用需要连接 Figma。连接后会继续导入，链接不用再填。", "Connect Figma first. Import resumes afterward with the same URL."))
                }
                .font(.system(size: 14)).foregroundStyle(.secondary)
            }
            if model.isBusy {
                ImportProgressView()
            }
            if let error = model.errorMessage {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.system(size: 14)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(minHeight: 0, maxHeight: .infinity)
            HStack {
                Spacer()
                Button(model.isBusy ? (model.syncCancelling ? L10n.tr("正在取消…", "Cancelling…") : L10n.tr("取消导入", "Cancel import")) : L10n.tr("关闭", "Close")) {
                    if model.isBusy { model.cancelSync() } else { model.clearError(); dismiss() }
                }
                .keyboardShortcut(.cancelAction)
                .disabled(model.isBusy && !model.canCancelSync)
                if !model.isBusy && !model.hasCredential {
                    Button(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? L10n.tr("连接 Figma", "Connect Figma") : L10n.tr("连接并导入", "Connect and import")) {
                        let pendingLink = input.trimmingCharacters(in: .whitespacesAndNewlines)
                        dismiss()
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(250))
                            if pendingLink.isEmpty {
                                model.connectionPresented = true
                            } else {
                                await model.importURL(pendingLink)
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                } else if !model.isBusy {
                    Button(attempted ? L10n.tr("重试导入", "Retry import") : L10n.tr("读取并导入", "Read and import")) {
                        attempted = true
                        Task {
                            model.clearError()
                            await model.importURL(input)
                            if model.errorMessage == nil { dismiss() }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.isBusy)
                }
            }
            .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
        }
        .padding(24)
        .figmanSheetFrame(width: 620, preferredHeight: 610)
        .interactiveDismissDisabled(model.isBusy)
        .onAppear { model.clearError() }
    }
}

private struct ImportProgressView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                ProgressView().controlSize(.small)
                Text(model.activityText).font(.system(size: 14, weight: .medium)).fixedSize(horizontal: false, vertical: true)
            }
            if let total = model.syncTotalBatches, total > 0 {
                ProgressView(value: Double(model.syncCompletedBatches), total: Double(total))
                    .accessibilityLabel(L10n.tr("设计批次进度：\(model.syncCompletedBatches)/\(total)", "Design batch progress: \(model.syncCompletedBatches)/\(total)"))
                Text(L10n.tr("按完成批次数显示；每批设计大小不同，不代表剩余时间。", "Progress reflects completed batches, not remaining time; batch sizes vary."))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            } else if let received = model.syncDownloadBytes, let total = model.syncDownloadTotal, total > 0 {
                ProgressView(value: min(Double(received), Double(total)), total: Double(total))
                    .accessibilityLabel(L10n.tr("当前页面下载进度", "Current page download progress"))
            }
            Text(model.syncDetail).font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let startedAt = model.syncStartedAt {
                TimelineView(.periodic(from: startedAt, by: 1)) { context in
                    let seconds = max(0, Int(context.date.timeIntervalSince(startedAt)))
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.tr("已用时 \(seconds / 60) 分 \(seconds % 60) 秒", "Elapsed \(seconds / 60)m \(seconds % 60)s"))
                            .font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
                        if seconds >= 25 {
                            Text(L10n.tr("首次读取较大的设计会更久。这里显示实际进度；取消或失败都不会清空已有设计和开发状态。", "Large designs take longer on the first import. Progress is live. Cancellation or failure preserves existing designs and progress."))
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }
}

