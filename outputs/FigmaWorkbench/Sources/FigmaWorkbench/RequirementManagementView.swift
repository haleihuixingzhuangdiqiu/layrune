import AppKit
import SwiftUI
import FigmaWorkbenchCore

/// Shared by the main workspace and a section's PRD sheet. Requirement/version changes never write Figma progress.
struct RequirementManagementView: View {
    let projectDirectory: URL
    let sectionID: String?
    let isBusy: Bool
    let onOpenSection: ((String) -> Void)?
    @EnvironmentObject private var model: AppModel

    @State private var records: [RequirementRecord] = []
    @State private var releases: [ReleaseRecord] = []
    @State private var sources: [String: PRDAttachment] = [:]
    @State private var designs: [String: ModuleRecord] = [:]
    @State private var designFileNames: [String: String] = [:]
    @State private var mode: RequirementViewMode = .list
    @State private var query = ""
    @State private var statusFilter: WorkStatus?
    @State private var sourcePRDFilter: String?
    @State private var associationFilter: RequirementAssociationFilter = .all
    @State private var designFileFilter: String?
    @State private var designSectionFilter: String?
    @State private var versionFilter: String?
    @State private var filtersExpanded = false
    @State private var sort: RequirementViewSort = .updated
    @State private var showArchived = false
    @State private var working = false
    @State private var storageFailed = false
    @State private var feedback: String?
    @State private var errorMessage: String?
    @State private var designWarning: String?
    @State private var editingRequirement: RequirementRecord?
    @State private var managingAssociations: RequirementRecord?
    @State private var creatingRequirement = false
    @State private var expandedRequirementIDs: Set<String> = []
    @State private var versionEditor: RequirementVersionEditor?
    @State private var confirmation: RequirementManagementConfirmation?
    @State private var columnFrames: [String: CGRect] = [:]
    @State private var draggedID: String?
    @State private var cancelledDragID: String?
    @State private var dragPoint: CGPoint = .zero
    @State private var targetColumn: String?

    private static let unassigned = "__unassigned"
    private static let missingVersion = "__missing_version"
    private static let boardSpace = "FigmanRequirementVersionBoard"

    init(projectDirectory: URL, sectionID: String? = nil, isBusy: Bool = false,
         onOpenSection: ((String) -> Void)? = nil) {
        self.projectDirectory = projectDirectory; self.sectionID = sectionID
        self.isBusy = isBusy; self.onOpenSection = onOpenSection
    }

    private var requirementStore: RequirementStore { RequirementStore(directory: projectDirectory) }
    private var releaseStore: ReleaseStore { ReleaseStore(directory: projectDirectory) }
    private var prdStore: PRDStore { PRDStore(directory: projectDirectory) }
    private var unavailable: Bool { working || isBusy || model.isBusy || storageFailed || model.projectDirectory != projectDirectory }
    private var scopedRecords: [RequirementRecord] {
        records.filter { sectionID == nil || $0.applies(to: sectionID) }
    }
    private var releaseByID: [String: ReleaseRecord] {
        Dictionary(releases.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }
    private var visibleRecords: [RequirementRecord] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let statusOrder = Dictionary(uniqueKeysWithValues: WorkStatus.allCases.enumerated().map { ($0.element, $0.offset) })
        return scopedRecords.filter { record in
            if let statusFilter, record.status != statusFilter { return false }
            if let sourcePRDFilter, !record.sourcePRDIDs.contains(sourcePRDFilter) { return false }
            if associationFilter == .projectWide && !record.isProjectWide { return false }
            if associationFilter == .section && record.isProjectWide { return false }
            if associationFilter == .multiple && record.sectionIDs.count < 2 { return false }
            if let designFileFilter, !record.sectionIDs.contains(where: { designs[$0]?.fileKey == designFileFilter }) { return false }
            if let designSectionFilter, !record.sectionIDs.contains(designSectionFilter) { return false }
            if let versionFilter, columnID(record) != versionFilter { return false }
            if !showArchived, let version = record.versionID, releaseByID[version]?.archivedAt != nil { return false }
            if term.isEmpty { return true }
            let source = record.sourcePRDIDs.compactMap { sources[$0]?.title }.joined(separator: " ")
            let design = record.sectionIDs.compactMap { designs[$0] }.map { "\(designFileNames[$0.fileKey] ?? "") \($0.pageName) \($0.name)" }.joined(separator: " ")
            let version = record.versionID.flatMap { releaseByID[$0]?.title } ?? ""
            return [record.title, record.detail, source, design, version, record.sectionIDs.joined(separator: " ")]
                .contains { $0.localizedCaseInsensitiveContains(term) }
        }.sorted { a, b in
            switch sort {
            case .updated:
                if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
            case .created:
                if a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
            case .name:
                let order = a.title.localizedStandardCompare(b.title)
                if order != .orderedSame { return order == .orderedAscending }
            case .status:
                if statusOrder[a.status] != statusOrder[b.status] { return (statusOrder[a.status] ?? 0) < (statusOrder[b.status] ?? 0) }
            }
            return a.id < b.id
        }
    }
    private var visibleReleases: [ReleaseRecord] {
        releases.filter { (showArchived || $0.archivedAt == nil) && (versionFilter == nil || versionFilter == $0.id) }
    }
    private var hasFilters: Bool {
        !query.isEmpty || statusFilter != nil || sort != .updated || sourcePRDFilter != nil || associationFilter != .all || designFileFilter != nil || designSectionFilter != nil || versionFilter != nil
    }
    private var linkedPRDIDs: [String] { Array(Set(scopedRecords.flatMap(\.sourcePRDIDs))).sorted { (sources[$0]?.title ?? $0).localizedStandardCompare(sources[$1]?.title ?? $1) == .orderedAscending } }
    private var linkedFileIDs: [String] {
        Array(Set(scopedRecords.flatMap { $0.sectionIDs.compactMap { designs[$0]?.fileKey } })).sorted {
            (designFileNames[$0] ?? $0).localizedStandardCompare(designFileNames[$1] ?? $1) == .orderedAscending
        }
    }
    private var linkedSectionIDs: [String] {
        Array(Set(scopedRecords.flatMap(\.sectionIDs))).filter {
            designFileFilter == nil || designs[$0]?.fileKey == designFileFilter
        }.sorted { (designs[$0]?.path ?? $0).localizedStandardCompare(designs[$1]?.path ?? $1) == .orderedAscending }
    }

    var body: some View {
        VStack(spacing: 0) {
            controls
            Divider()
            if scopedRecords.isEmpty && mode == .list {
                ContentUnavailableView(L10n.tr("还没有需求", "No requirements yet"), systemImage: "square.stack.3d.up",
                    description: Text(L10n.tr("点击“新建需求”，选择当前项目的 PRD 和设计分区，也可以按本地文件夹整组选取。", "Choose New requirement to connect this project’s PRDs and sections, individually or by local folder.")))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if mode == .list {
                requirementList
            } else {
                versionBoard
            }
            Divider()
            statusBar
        }
        .font(.system(size: 14))
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: projectDirectory.path) { resetView(); refresh(); refreshDesigns() }
        .onReceive(NotificationCenter.default.publisher(for: .init("FigmanPRDUpdated"))) { _ in refresh() }
        .onChange(of: isBusy) { _, busy in
            if busy { cancelDrag() }
            else { refresh(); refreshDesigns() }
        }
        .onChange(of: model.allModules) { _, _ in refreshDesigns() }
        .onChange(of: model.state.snapshots.mapValues(\.name)) { _, _ in refreshDesigns() }
        .onChange(of: mode) { _, _ in cancelDrag(); columnFrames = [:] }
        .onChange(of: showArchived) { _, _ in
            clearHiddenVersionFilter(); cancelDrag(); columnFrames = [:]
        }
        .onChange(of: designFileFilter) { _, _ in designSectionFilter = nil; cancelDrag() }
        .onChange(of: versionFilter) { _, _ in cancelDrag(); columnFrames = [:] }
        .onExitCommand { cancelDrag(preventContinuation: true) }
        .onDisappear { cancelDrag() }
        .sheet(item: $editingRequirement) { record in
            RequirementTextEditor(title: L10n.tr("编辑需求", "Edit requirement"), nameLabel: L10n.tr("需求名称", "Requirement name"), detailLabel: L10n.tr("需求说明", "Requirement details"),
                initialTitle: record.title, initialDetail: record.detail, disabled: isBusy) { title, detail in
                    guard !unavailable else { throw RequirementViewError.unavailable }
                    _ = try requirementStore.update(id: record.id, title: title, detail: detail)
                    didChange(L10n.tr("需求已保存。", "Requirement saved."))
                }
        }
        .sheet(item: $managingAssociations) { record in
            let directory = projectDirectory
            SectionAssociationPicker(title: L10n.tr("管理关联 · \(record.title)", "Manage links · \(record.title)"), initialIDs: record.sectionIDs) { ids in
                guard !unavailable, model.projectDirectory == directory else { throw RequirementAssociationError.projectUnavailable }
                _ = try RequirementStore(directory: directory).setSectionLinks(id: record.id, sectionIDs: ids)
                didChange(L10n.tr("需求关联已保存；PRD 原范围与分区进度保持不变。", "Requirement links saved. PRD scopes and section progress are unchanged."))
            }
        }
        .sheet(isPresented: $creatingRequirement) {
            RequirementCreationSheet(projectDirectory: projectDirectory, initialSectionIDs: sectionID.map { [$0] } ?? [],
                initialVersionID: versionFilter.flatMap { releaseByID[$0]?.archivedAt == nil ? releaseByID[$0]?.id : nil }, isBusy: isBusy) {
                    refresh(); feedback = L10n.tr("需求已创建。", "Requirement created.")
                }
        }
        .sheet(item: $versionEditor) { editor in
            RequirementTextEditor(title: editor.release == nil ? L10n.tr("新建版本", "New version") : L10n.tr("重命名版本", "Rename version"),
                nameLabel: L10n.tr("版本名称", "Version name"), detailLabel: L10n.tr("版本说明", "Version details"), initialTitle: editor.release?.title ?? "",
                initialDetail: editor.release?.detail ?? "", disabled: isBusy,
                saveTitle: editor.requirementID == nil ? L10n.tr("保存版本", "Save version") : L10n.tr("创建并关联", "Create and link")) { title, detail in
                    try saveVersion(editor, title: title, detail: detail)
                }
        }
        .confirmationDialog(confirmation?.title ?? L10n.tr("确认操作", "Confirm action"), isPresented: Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }), titleVisibility: .visible) {
                if let confirmation {
                    Button(confirmation.actionTitle, role: .destructive) { confirm(confirmation) }
                }
                Button(L10n.tr("取消", "Cancel"), role: .cancel) { confirmation = nil }
            } message: { Text(confirmation?.message ?? "") }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { viewModePicker; Spacer(minLength: 12); versionControls }
                VStack(alignment: .leading, spacing: 10) { viewModePicker; versionControls }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { requirementSearch.frame(minWidth: 240); quickFilters }
                VStack(alignment: .leading, spacing: 10) { requirementSearch; quickFilters }
            }
            RequirementMetadataLayout(spacing: 14) {
                Text(L10n.tr("\(visibleRecords.count) / \(scopedRecords.count) 条需求", "\(visibleRecords.count) / \(scopedRecords.count) requirements"))
                    .foregroundStyle(.secondary).monospacedDigit().fixedSize()
                Toggle(L10n.tr("显示归档版本", "Show archived versions"), isOn: $showArchived)
                    .toggleStyle(.checkbox).fixedSize()
                Button { filtersExpanded.toggle() } label: {
                    Label(L10n.tr("关联筛选", "Linked filters") + (hasFilters ? L10n.tr(" · 已筛选", " · Active") : ""),
                          systemImage: filtersExpanded ? "chevron.up" : "line.3.horizontal.decrease.circle")
                }.buttonStyle(.borderless).fixedSize()
                    .accessibilityValue(filtersExpanded ? L10n.tr("已展开", "Expanded") : L10n.tr("已收起", "Collapsed"))
                if sectionID != nil {
                    Text(L10n.tr("项目通用 + 当前分区", "Project-wide + current section")).foregroundStyle(.secondary).fixedSize()
                }
                if hasFilters {
                    Button(L10n.tr("清除筛选", "Clear filters"), action: clearFilters).buttonStyle(.link).fixedSize()
                }
                Button { refresh(); refreshDesigns() } label: { Image(systemName: "arrow.clockwise") }
                    .help(L10n.tr("刷新需求和关联资料", "Refresh requirements and references"))
                    .accessibilityLabel(L10n.tr("刷新需求和关联资料", "Refresh requirements and references"))
                    .disabled(working || isBusy).fixedSize()
            }.font(.system(size: 13))
            if filtersExpanded { associationControls.padding(.top, 2) }
        }.padding(.horizontal, 20).padding(.vertical, 14)
    }

    private var viewModePicker: some View {
        Picker(L10n.tr("查看方式", "View"), selection: $mode) {
            ForEach(RequirementViewMode.allCases) { Text($0.title).tag($0) }
        }.pickerStyle(.segmented).labelsHidden().frame(width: 280)
            .accessibilityLabel(L10n.tr("需求查看方式", "Requirement view"))
            .id("requirements.viewMode.\(L10n.language.rawValue)")
    }

    private var versionControls: some View {
        HStack(spacing: 12) {
            versionManagementMenu
            Button { versionEditor = .init() } label: { Label(L10n.tr("新建版本", "New version"), systemImage: "plus") }
                .fixedSize().disabled(unavailable)
            Button { creatingRequirement = true } label: { Label(L10n.tr("新建需求", "New requirement"), systemImage: "plus") }
                .buttonStyle(FigmanPrimaryButtonStyle()).fixedSize().disabled(unavailable)
        }.fixedSize()
    }

    private var requirementSearch: some View {
        TextField(L10n.tr("搜索需求、PRD 或设计分区", "Search requirements, PRDs or design sections"), text: $query)
            .textFieldStyle(.roundedBorder)
            .accessibilityLabel(L10n.tr("搜索需求、PRD 或设计分区", "Search requirements, PRDs or design sections"))
    }

    private var quickFilters: some View {
        HStack(spacing: 14) {
            Picker(L10n.tr("状态", "Status"), selection: $statusFilter) {
                Text(L10n.tr("全部状态", "All statuses")).tag(Optional<WorkStatus>.none)
                ForEach(WorkStatus.allCases) { Text($0.title).tag(Optional($0)) }
            }.fixedSize().id("requirements.statusFilter.\(L10n.language.rawValue)")
            Picker(L10n.tr("排序", "Sort"), selection: $sort) {
                ForEach(RequirementViewSort.allCases) { Text($0.title).tag($0) }
            }.fixedSize().id("requirements.sort.\(L10n.language.rawValue)")
        }.fixedSize()
    }

    private var associationControls: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 20, alignment: .leading)], alignment: .leading, spacing: 12) {
                Picker(L10n.tr("来源 PRD", "Source PRD"), selection: $sourcePRDFilter) {
                    Text(L10n.tr("全部 PRD", "All PRDs")).tag(Optional<String>.none)
                    ForEach(linkedPRDIDs, id: \.self) { id in Text(sources[id]?.title ?? L10n.tr("已移除的 PRD", "Removed PRD")).tag(Optional(id)) }
                }.id("requirements.sourcePRDFilter.\(L10n.language.rawValue)")
                Picker(L10n.tr("关联范围", "Linked scope"), selection: $associationFilter) {
                    ForEach(RequirementAssociationFilter.allCases) { Text($0.title).tag($0) }
                }.id("requirements.associationFilter.\(L10n.language.rawValue)")
                Picker(L10n.tr("版本", "Version"), selection: $versionFilter) {
                    Text(L10n.tr("全部版本", "All versions")).tag(Optional<String>.none)
                    Text(L10n.tr("未分配版本", "Unassigned")).tag(Optional(Self.unassigned))
                    ForEach(releases.filter { showArchived || $0.archivedAt == nil }) { release in
                        Text(release.title + (release.archivedAt == nil ? "" : L10n.tr(" · 已归档", " · Archived"))).tag(Optional(release.id))
                    }
                    if scopedRecords.contains(where: { $0.versionID != nil && releaseByID[$0.versionID!] == nil }) {
                        Text(L10n.tr("版本关联缺失", "Missing version link")).tag(Optional(Self.missingVersion))
                    }
                }.id("requirements.versionFilter.\(L10n.language.rawValue)")
                Picker(L10n.tr("设计文件", "Design file"), selection: $designFileFilter) {
                    Text(L10n.tr("全部设计文件", "All design files")).tag(Optional<String>.none)
                    ForEach(linkedFileIDs, id: \.self) { id in Text(designFileNames[id] ?? id).tag(Optional(id)) }
                }.id("requirements.designFileFilter.\(L10n.language.rawValue)")
                Picker(L10n.tr("设计分区", "Design section"), selection: $designSectionFilter) {
                    Text(L10n.tr("全部设计分区", "All design sections")).tag(Optional<String>.none)
                    ForEach(linkedSectionIDs, id: \.self) { id in
                        Text(designs[id].map { "\($0.pageName) / \($0.name)" } ?? L10n.tr("设计关联缺失：\(id)", "Missing design link: \(id)")).tag(Optional(id))
                    }
                }.id("requirements.designSectionFilter.\(L10n.language.rawValue)")
        }.font(.system(size: 14)).controlSize(.regular)
    }

    private func clearFilters() {
        query = ""; statusFilter = nil; sort = .updated; sourcePRDFilter = nil; associationFilter = .all
        designFileFilter = nil; designSectionFilter = nil; versionFilter = nil
    }

    private func clearHiddenVersionFilter() {
        guard !showArchived, let id = versionFilter,
              releases.contains(where: { $0.id == id && $0.archivedAt != nil }) else { return }
        versionFilter = nil
    }

    private var versionManagementMenu: some View {
        Menu(L10n.tr("管理版本", "Manage versions")) {
            if releases.isEmpty { Text(L10n.tr("尚未创建版本", "No versions created")) }
            ForEach(releases) { release in
                Menu(release.title + (release.archivedAt == nil ? "" : L10n.tr(" · 已归档", " · Archived"))) {
                    versionActions(release)
                }
            }
        }.fixedSize().disabled(unavailable || releases.isEmpty)
    }

    private var requirementList: some View {
        Group {
            if visibleRecords.isEmpty {
                ContentUnavailableView(L10n.tr("没有匹配的需求", "No matching requirements"), systemImage: "line.3.horizontal.decrease.circle",
                    description: Text(L10n.tr("试着清除搜索或关联筛选，切换状态，或勾选「显示归档版本」。", "Clear search or association filters, choose another status, or show archived versions.")))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(visibleRecords) { record in
                            requirementCard(record, compact: false)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }
                .frame(minHeight: 0, maxHeight: .infinity)
            }
        }
    }

    private var versionBoard: some View {
        GeometryReader { viewport in
            ZStack(alignment: .topLeading) {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 14) {
                        if versionFilter == nil || versionFilter == Self.unassigned {
                            versionColumn(id: Self.unassigned, release: nil, height: viewport.size.height - 28)
                        }
                        ForEach(visibleReleases) { release in
                            versionColumn(id: release.id, release: release, height: viewport.size.height - 28)
                        }
                        if visibleRecords.contains(where: { $0.versionID != nil && releaseByID[$0.versionID!] == nil }) {
                            versionColumn(id: Self.missingVersion, release: nil, height: viewport.size.height - 28)
                        }
                    }.padding(14)
                }
                if let draggedID, let record = records.first(where: { $0.id == draggedID }) {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(record.title, systemImage: "line.3.horizontal").font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        Text(targetColumn == nil ? L10n.tr("拖至版本列 · Esc 取消", "Drag to a version column · Esc to cancel") : L10n.tr("松开，归入\(columnTitle(targetColumn!))", "Release to assign to \(columnTitle(targetColumn!))"))
                            .font(.system(size: 12))
                    }
                    .foregroundStyle(FigmanStyle.selectionText).padding(12).frame(width: 255, alignment: .leading)
                    .background(FigmanStyle.selection, in: RoundedRectangle(cornerRadius: 10))
                    .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
                    .position(x: min(max(132, dragPoint.x + 115), max(132, viewport.size.width - 132)),
                              y: min(max(34, dragPoint.y - 42), max(34, viewport.size.height - 34)))
                    .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .coordinateSpace(name: Self.boardSpace)
            .onPreferenceChange(RequirementColumnFramesKey.self) { columnFrames = $0 }
            .environment(\.requirementBoardViewport, viewport.size)
        }
    }

    private func versionColumn(id: String, release: ReleaseRecord?, height: CGFloat) -> some View {
        let all = scopedRecords.filter { columnID($0) == id }
        let shown = visibleRecords.filter { columnID($0) == id }
        let archived = release?.archivedAt != nil
        let completed = all.filter { $0.status == .done }.count
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Text(release?.title ?? columnTitle(id)).font(.system(size: 17, weight: .semibold))
                        .lineLimit(2).help(release?.title ?? columnTitle(id)).textSelection(.enabled)
                    Spacer(minLength: 0)
                    Text("\(all.count)").font(.system(size: 14, weight: .semibold).monospacedDigit())
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(Color.secondary.opacity(0.1), in: Capsule())
                        .accessibilityLabel(L10n.tr("\(all.count) 条需求", "\(all.count) requirements"))
                }
                if let release, !release.detail.isEmpty {
                    Text(release.detail).font(.system(size: 14)).foregroundStyle(.secondary)
                        .lineLimit(1).help(release.detail)
                }
                HStack(spacing: 8) {
                    Text(L10n.tr("已完成 \(completed) / \(all.count)", "Done \(completed) / \(all.count)"))
                        .font(.system(size: 13)).foregroundStyle(.secondary).monospacedDigit()
                    Spacer(minLength: 0)
                    if let release {
                        Button { versionEditor = .init(release: release) } label: {
                            Label(L10n.tr("重命名", "Rename"), systemImage: "pencil")
                        }.buttonStyle(.borderless).disabled(unavailable)
                            .accessibilityLabel(L10n.tr("编辑版本名称与说明：\(release.title)", "Edit version name and details: \(release.title)"))
                        Menu { versionActions(release) } label: { Image(systemName: "ellipsis") }
                            .menuStyle(.borderlessButton).fixedSize().disabled(unavailable)
                            .help(L10n.tr("管理版本 \(release.title)", "Manage version \(release.title)"))
                            .accessibilityLabel(L10n.tr("管理版本 \(release.title)", "Manage version \(release.title)"))
                    }
                }
                ProgressView(value: Double(completed), total: Double(max(1, all.count)))
                    .tint(FigmanStyle.accent)
                    .accessibilityLabel(L10n.tr("版本完成进度", "Version completion"))
                    .accessibilityValue(L10n.tr("\(all.count) 条需求，已完成 \(completed) 条", "\(completed) of \(all.count) requirements complete"))
                if archived {
                    Label(L10n.tr("已归档 · 保留关联", "Archived · Links retained"), systemImage: "archivebox")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                }
                if shown.count != all.count {
                    Text(L10n.tr("筛选后显示 \(shown.count) 条，进度按整列统计", "Showing \(shown.count) matches; progress covers this column"))
                        .font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }.padding(.horizontal, 4)
            Divider()
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(shown) { record in
                        RequirementDraggableCard(record: record, disabled: unavailable,
                            onChanged: { value, viewport in updateDrag(record, value: value, viewport: viewport) },
                            onEnded: { value, viewport in finishDrag(record, value: value, viewport: viewport) }) { handle in
                                requirementCard(record, compact: true, dragHandle: handle)
                            }
                            .opacity(draggedID == record.id ? 0.45 : 1)
                    }
                    if shown.isEmpty {
                        Text(all.isEmpty ? L10n.tr("暂无需求", "No requirements") : L10n.tr("没有匹配项", "No matches"))
                            .font(.system(size: 14)).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 24)
                    }
                }.padding(2)
            }
            if !archived && id != Self.missingVersion {
                Label(targetColumn == id ? L10n.tr("松开，放入此版本", "Release to assign to this version") : id == Self.unassigned ? L10n.tr("拖到这里取消版本关联", "Drag here to unassign version") : L10n.tr("拖到这里归入此版本", "Drag here to assign this version"),
                      systemImage: "arrow.down.to.line")
                    .font(.system(size: 12)).foregroundStyle(targetColumn == id ? Color.primary : Color.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 13)
                    .background(Color.secondary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(12).frame(width: 340, height: max(230, height), alignment: .top)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).stroke(targetColumn == id ? FigmanStyle.accent : Color.secondary.opacity(0.15),
                                                         lineWidth: targetColumn == id ? 2 : 1))
        .background(GeometryReader { proxy in
            Color.clear.preference(key: RequirementColumnFramesKey.self, value: [id: proxy.frame(in: .named(Self.boardSpace))])
        })
    }

    private func requirementCard(_ record: RequirementRecord, compact: Bool, dragHandle: AnyView? = nil) -> some View {
        let expanded = expandedRequirementIDs.contains(record.id)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                if let dragHandle { dragHandle }
                Text(record.title).font(.system(size: 16, weight: .semibold))
                    .textSelection(.enabled).lineLimit(compact && !expanded ? 3 : nil)
                    .fixedSize(horizontal: false, vertical: true).help(record.title)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !compact { editRequirementButton(record) }
                Menu {
                    Button(L10n.tr("编辑需求…", "Edit requirement…")) { editingRequirement = record }
                    Button(L10n.tr("管理关联…", "Manage links…")) { managingAssociations = record }
                    Divider()
                    Button(L10n.tr("移除需求…", "Remove requirement…"), role: .destructive) { confirmation = .requirement(record) }
                } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).fixedSize().disabled(unavailable)
                    .help(L10n.tr("管理需求 \(record.title)", "Manage requirement \(record.title)"))
                    .accessibilityLabel(L10n.tr("管理需求 \(record.title)", "Manage requirement \(record.title)"))
            }
            if !record.detail.isEmpty && !expanded {
                Text(record.detail).font(.system(size: 14)).foregroundStyle(.secondary)
                    .lineLimit(2).textSelection(.enabled)
            }
            RequirementMetadataLayout(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: statusSymbol(record.status)).accessibilityHidden(true)
                        .foregroundStyle(sectionStatusColor(record.status))
                    statusPicker(record)
                }.modifier(RequirementMetadataStyle())
                versionMenu(record, compact: compact).modifier(RequirementMetadataStyle())
                referenceToggle(record, expanded: expanded).modifier(RequirementMetadataStyle())
                designLink(record, compact: compact).modifier(RequirementMetadataStyle())
                Button { managingAssociations = record } label: { Label(L10n.tr("管理关联", "Manage links"), systemImage: "link") }
                    .buttonStyle(.borderless).disabled(unavailable).modifier(RequirementMetadataStyle())
                if compact { editRequirementButton(record) }
            }
            if expanded {
                Divider()
                if !record.detail.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(L10n.tr("需求说明", "Requirement details")).font(.system(size: 14, weight: .semibold))
                        Text(record.detail).font(.system(size: 14)).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                sourceSummary(record)
                Text(L10n.tr("更新于 \(L10n.date(record.updatedAt))", "Updated \(L10n.date(record.updatedAt))"))
                    .font(.system(size: 13)).foregroundStyle(.secondary)
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(Color.secondary.opacity(0.14)))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("requirement.card.\(record.id)")
    }

    private func editRequirementButton(_ record: RequirementRecord) -> some View {
        Button { editingRequirement = record } label: {
            Label(L10n.tr("编辑需求", "Edit requirement"), systemImage: "pencil")
        }.buttonStyle(.borderless).font(.system(size: 14)).disabled(unavailable)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel(L10n.tr("编辑需求名称与说明：\(record.title)", "Edit requirement name and details: \(record.title)"))
            .accessibilityIdentifier("requirement.edit.\(record.id)")
    }

    private func referenceToggle(_ record: RequirementRecord, expanded: Bool) -> some View {
        let missing = record.sourcePRDIDs.filter { sources[$0] == nil || sources[$0]?.removedAt != nil }.count
        return Button {
            if expanded { expandedRequirementIDs.remove(record.id) }
            else { expandedRequirementIDs.insert(record.id) }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: missing > 0 ? "exclamationmark.triangle" : "doc.text")
                    .foregroundStyle(missing > 0 ? Color.orange : Color.secondary)
                Text("\(record.sourcePRDIDs.count) PRD" + (missing > 0 ? L10n.tr(" · \(missing) 项失效", " · \(missing) unavailable") : ""))
                Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.system(size: 11, weight: .semibold))
            }.font(.system(size: 14))
        }.buttonStyle(.plain)
            .help(L10n.tr("展开需求说明、关联 PRD 和设计来源", "Expand details, linked PRDs and design sources"))
            .accessibilityLabel(L10n.tr("\(record.title) 的详情与 \(record.sourcePRDIDs.count) 份 PRD", "Details and \(record.sourcePRDIDs.count) PRDs for \(record.title)") +
                (missing > 0 ? L10n.tr("，其中 \(missing) 项失效", ", \(missing) unavailable") : ""))
            .accessibilityValue(expanded ? L10n.tr("已展开", "Expanded") : L10n.tr("已收起", "Collapsed"))
            .accessibilityIdentifier("requirement.references.\(record.id)")
    }

    @ViewBuilder private func designLink(_ record: RequirementRecord, compact: Bool) -> some View {
        if record.isProjectWide {
            Label(L10n.tr("项目共用", "Project-wide"), systemImage: "folder").foregroundStyle(.secondary)
        } else if record.sectionIDs.count == 1, let id = record.sectionIDs.first {
            if let module = designs[id] {
                Button { openDesign(module) } label: {
                    Label(module.name, systemImage: "rectangle.3.group")
                        .lineLimit(1).frame(maxWidth: compact ? 150 : 230, alignment: .leading)
                }.buttonStyle(.plain).disabled(isBusy)
                    .help(L10n.tr("查看设计：\(module.pageName) / \(module.name)", "View design: \(module.pageName) / \(module.name)"))
            } else {
                Label(L10n.tr("设计暂未加载", "Design not loaded"), systemImage: "rectangle.dashed")
                    .foregroundStyle(.secondary).help(id)
            }
        } else {
            Menu {
                ForEach(record.sectionIDs, id: \.self) { id in
                    if let module = designs[id] {
                        Button("\(module.pageName) / \(module.name)") { openDesign(module) }
                    } else {
                        Text(L10n.tr("未加载分区 · \(id)", "Unloaded section · \(id)"))
                    }
                }
            } label: { Label(L10n.tr("\(record.sectionIDs.count) 个分区", "\(record.sectionIDs.count) sections"), systemImage: "rectangle.3.group") }
                .menuStyle(.borderlessButton).disabled(isBusy)
                .accessibilityLabel(L10n.tr("查看 \(record.title) 关联的 \(record.sectionIDs.count) 个设计分区", "View \(record.sectionIDs.count) sections linked to \(record.title)"))
        }
    }

    private func openDesign(_ module: ModuleRecord) {
        guard !unavailable else { return }
        if let onOpenSection { onOpenSection(module.id) }
        else { openWeb(module.sourceURL) }
    }

    private func sourceSummary(_ record: RequirementRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.tr("关联资料", "Linked documents")).font(.system(size: 14, weight: .semibold))
            ForEach(record.sourcePRDIDs, id: \.self) { prdID in
                VStack(alignment: .leading, spacing: 8) {
                    if let source = sources[prdID] {
                        Label(source.title + (source.removedAt == nil ? "" : L10n.tr(" · 已移除", " · Removed")), systemImage: "doc.text")
                            .font(.system(size: 14)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        if source.removedAt == nil {
                            RequirementMetadataLayout(spacing: 12) {
                                if source.pdfFilename != nil { Button(L10n.tr("查看 PDF", "View PDF")) { openPRD(source, pdf: true) } }
                                if source.sourceURL != nil { Button(L10n.tr("打开 PRD", "Open PRD")) { openPRDLink(source) } }
                                else if source.localFilename != nil { Button(L10n.tr("打开 PRD", "Open PRD")) { openPRD(source, pdf: false) } }
                            }.font(.system(size: 14)).buttonStyle(.link)
                        }
                    } else {
                        Label(L10n.tr("PRD 关联缺失 · \(prdID)", "Missing PRD link · \(prdID)"), systemImage: "doc.badge.ellipsis")
                            .font(.system(size: 14)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                }
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
            }
            ForEach(record.sectionIDs, id: \.self) { id in
                if let module = designs[id] {
                    Label([designFileNames[module.fileKey], module.pageName, module.name].compactMap { $0 }.joined(separator: " / "), systemImage: "rectangle.3.group")
                        .font(.system(size: 14)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                } else {
                    Label(L10n.tr("设计分区缺失或尚未载入 · \(id)", "Design section missing or not loaded · \(id)"), systemImage: "rectangle.dashed")
                        .font(.system(size: 14)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
        }
    }

    private func statusSymbol(_ status: WorkStatus) -> String {
        switch status {
        case .notStarted: "circle"
        case .planned: "calendar.badge.clock"
        case .inProgress: "circle.lefthalf.filled"
        case .done: "checkmark.circle.fill"
        case .blocked: "exclamationmark.circle"
        }
    }

    private func statusPicker(_ record: RequirementRecord) -> some View {
        Picker(L10n.tr("需求状态", "Requirement status"), selection: Binding(get: { record.status }, set: { value in
            perform { _ = try requirementStore.setStatus(id: record.id, status: value) }
        })) {
            ForEach(WorkStatus.allCases) { Text($0.title).tag($0) }
        }.pickerStyle(.menu).labelsHidden().fixedSize().disabled(unavailable).id("requirements.recordStatus.\(record.id).\(L10n.language.rawValue)")
            .accessibilityLabel(L10n.tr("\(record.title) 的需求状态", "Requirement status for \(record.title)"))
    }

    private func versionMenu(_ record: RequirementRecord, compact: Bool) -> some View {
        Menu {
            Button { assign(record, versionID: nil) } label: {
                if record.versionID == nil { Label(L10n.tr("未归入版本", "Unassigned"), systemImage: "checkmark") }
                else { Text(L10n.tr("未归入版本", "Unassigned")) }
            }
            ForEach(releases.filter { $0.archivedAt == nil }) { release in
                Button { assign(record, versionID: release.id) } label: {
                    if record.versionID == release.id { Label(release.title, systemImage: "checkmark") }
                    else { Text(release.title) }
                }
            }
            Divider()
            Button(L10n.tr("新建版本并关联…", "Create and link a version…")) { versionEditor = .init(requirementID: record.id) }
        } label: {
            Label(record.versionID.map { columnTitle($0) } ?? L10n.tr("未归入版本", "Unassigned"), systemImage: "shippingbox")
                .lineLimit(1).frame(maxWidth: compact ? 100 : 210, alignment: .leading)
        }.menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true).disabled(unavailable)
            .help(record.versionID.map { columnTitle($0) } ?? L10n.tr("未归入版本", "Unassigned"))
            .accessibilityLabel(record.title + L10n.tr(" 的版本：", " version: ") + (record.versionID.map { columnTitle($0) } ?? L10n.tr("未归入版本", "Unassigned")))
    }

    @ViewBuilder private func versionActions(_ release: ReleaseRecord) -> some View {
        Button(L10n.tr("重命名版本…", "Rename version…")) { versionEditor = .init(release: release) }
        if release.archivedAt == nil {
            Button(L10n.tr("归档版本…", "Archive version…")) { confirmation = .release(release) }
        } else {
            Button(L10n.tr("恢复版本", "Restore version")) { perform { _ = try releaseStore.restore(id: release.id) } }
        }
    }

    private var statusBar: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.circle").foregroundStyle(.red)
            } else if let feedback {
                Label(feedback, systemImage: "checkmark.circle").foregroundStyle(.secondary)
            } else {
                Text(mode == .board ? L10n.tr("拖动手柄归入版本，也可使用版本菜单。", "Drag the handle to assign a version, or use the version menu.") : L10n.tr("需求状态单独记录，不改变设计分区的进度。", "Requirement status is independent of design progress."))
                    .foregroundStyle(.secondary)
            }
            if let designWarning { Text(designWarning).foregroundStyle(.secondary) }
        }.font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.vertical, 12)
    }

    private func refresh() {
        do {
            let nextRecords = try requirementStore.list()
            let nextReleases = try releaseStore.list(includeArchived: true)
            let nextSources = try prdStore.list(includeRemoved: true)
            records = nextRecords; releases = nextReleases
            sources = Dictionary(nextSources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            clearHiddenVersionFilter()
            storageFailed = false; errorMessage = nil
        } catch { storageFailed = true; errorMessage = error.localizedDescription }
    }

    private func refreshDesigns() {
        // AppModel already owns the loaded project and its section catalog. Reopening
        // requirements must not decode every snapshot again just to show names/filters.
        // This synchronous projection cannot publish a late result after a project swap.
        guard model.projectDirectory == projectDirectory else {
            designs = [:]; designFileNames = [:]
            designWarning = L10n.tr("当前项目已切换，请在目标项目重新打开需求。", "The project changed. Reopen requirements in the intended project.")
            return
        }
        designs = Dictionary(model.allModules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        designFileNames = model.state.snapshots.mapValues(\.name)
        designWarning = nil
    }

    private func resetView() {
        cancelDrag(); records = []; releases = []; sources = [:]; designs = [:]; designFileNames = [:]
        clearFilters(); feedback = nil; errorMessage = nil; designWarning = nil
        editingRequirement = nil; managingAssociations = nil; creatingRequirement = false; expandedRequirementIDs = []; versionEditor = nil; confirmation = nil; storageFailed = false
    }

    private func perform(_ action: () throws -> Void) {
        guard !unavailable else { return }
        working = true; defer { working = false }
        do { try action(); didChange(L10n.tr("已保存。", "Saved.")) }
        catch { errorMessage = error.localizedDescription }
    }

    private func didChange(_ message: String) {
        refresh(); feedback = message
        NotificationCenter.default.post(name: .init("FigmanPRDUpdated"), object: nil)
    }

    private func assign(_ record: RequirementRecord, versionID: String?) {
        guard record.versionID != versionID else { return }
        perform { _ = try requirementStore.setVersion(id: record.id, versionID: versionID) }
    }

    private func saveVersion(_ editor: RequirementVersionEditor, title: String, detail: String) throws {
        guard !unavailable else { throw RequirementViewError.unavailable }
        if let release = editor.release {
            _ = try releaseStore.rename(id: release.id, title: title, detail: detail)
        } else {
            let release = try releaseStore.create(title: title, detail: detail)
            if let id = editor.requirementID {
                do { _ = try requirementStore.setVersion(id: id, versionID: release.id) }
                catch { didChange(L10n.tr("版本已创建，需求尚未关联。", "Version created; requirement not yet linked.")); throw RequirementViewError.associationFailed }
            }
        }
        didChange(editor.requirementID == nil ? L10n.tr("版本已保存。", "Version saved.") : L10n.tr("版本已创建并关联。", "Version created and linked."))
    }

    private func confirm(_ action: RequirementManagementConfirmation) {
        confirmation = nil
        perform {
            switch action {
            case .requirement(let record): try requirementStore.remove(id: record.id)
            case .release(let release): _ = try releaseStore.archive(id: release.id)
            }
        }
    }

    private func openPRD(_ source: PRDAttachment, pdf: Bool) {
        do {
            let url: URL?
            if pdf { url = try prdStore.pdfFileURL(for: source) }
            else { url = try prdStore.localFileURL(for: source) }
            guard let url else { throw RequirementViewError.missingFile }
            if !NSWorkspace.shared.open(url) { throw RequirementViewError.missingFile }
        } catch { errorMessage = error.localizedDescription }
    }

    private func openPRDLink(_ source: PRDAttachment) {
        guard let link = source.sourceURL, let url = URL(string: link) else { return }
        openWeb(url)
    }

    private func openWeb(_ url: URL) {
        guard ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host != nil,
              url.user == nil, url.password == nil else { return }
        if !NSWorkspace.shared.open(url) { errorMessage = L10n.tr("无法打开来源链接，请检查默认浏览器。", "Could not open the source link. Check your default browser.") }
    }

    private func columnID(_ record: RequirementRecord) -> String {
        guard let id = record.versionID else { return Self.unassigned }
        return releaseByID[id] == nil ? Self.missingVersion : id
    }
    private func columnTitle(_ id: String) -> String {
        if id == Self.unassigned { return L10n.tr("未归入版本", "Unassigned") }
        guard let release = releaseByID[id] else { return L10n.tr("版本记录缺失", "Version record missing") }
        return release.title + (release.archivedAt == nil ? "" : L10n.tr(" · 已归档", " · Archived"))
    }
    private func dropTarget(at point: CGPoint, viewport: CGSize) -> String? {
        guard CGRect(origin: .zero, size: viewport).contains(point) else { return nil }
        return columnFrames.first { id, frame in
            frame.contains(point) && (id == Self.unassigned || (releaseByID[id]?.archivedAt == nil && releaseByID[id] != nil))
        }?.key
    }
    private func updateDrag(_ record: RequirementRecord, value: DragGesture.Value, viewport: CGSize) {
        guard !unavailable, cancelledDragID != record.id, draggedID == nil || draggedID == record.id else { return }
        draggedID = record.id; dragPoint = value.location
        targetColumn = dropTarget(at: value.location, viewport: viewport)
    }
    private func finishDrag(_ record: RequirementRecord, value: DragGesture.Value, viewport: CGSize) {
        if cancelledDragID == record.id { cancelledDragID = nil; return }
        guard draggedID == record.id else { return }
        let target = dropTarget(at: value.location, viewport: viewport)
        cancelDrag()
        guard !unavailable, let target, records.contains(where: { $0.id == record.id }) else { return }
        assign(record, versionID: target == Self.unassigned ? nil : target)
    }
    private func cancelDrag(preventContinuation: Bool = false) {
        if preventContinuation { cancelledDragID = draggedID }
        draggedID = nil; targetColumn = nil
    }
}

private enum RequirementAssociationFilter: String, CaseIterable, Identifiable {
    case all, projectWide, section, multiple
    var id: String { rawValue }
    var title: String { switch self { case .all: L10n.tr("全部关联范围", "All scopes"); case .projectWide: L10n.tr("项目共用", "Project-wide"); case .section: L10n.tr("已绑定分区", "Linked section"); case .multiple: L10n.tr("多个分区", "Multiple sections") } }
}
private enum RequirementViewMode: String, CaseIterable, Identifiable {
    case list, board
    var id: String { rawValue }
    var title: String { self == .list ? L10n.tr("需求列表", "Requirements") : L10n.tr("版本看板", "Version board") }
}
private enum RequirementViewSort: String, CaseIterable, Identifiable {
    case updated, name, status, created
    var id: String { rawValue }
    var title: String { switch self { case .updated: L10n.tr("最近更新", "Recently updated"); case .name: L10n.tr("名称 A–Z", "Name A–Z"); case .status: L10n.tr("开发状态", "Work status"); case .created: L10n.tr("创建时间", "Created") } }
}
private struct RequirementVersionEditor: Identifiable {
    let id = UUID()
    var release: ReleaseRecord? = nil
    var requirementID: String? = nil
}
private enum RequirementManagementConfirmation {
    case requirement(RequirementRecord), release(ReleaseRecord)
    var title: String {
        switch self { case .requirement(let item): return L10n.tr("移除需求「\(item.title)」？", "Remove requirement “\(item.title)”?")
        case .release(let item): return L10n.tr("归档版本「\(item.title)」？", "Archive version “\(item.title)”?") }
    }
    var actionTitle: String { switch self { case .requirement: return L10n.tr("移除需求", "Remove requirement"); case .release: return L10n.tr("归档版本", "Archive version") } }
    var message: String {
        switch self {
        case .requirement: return L10n.tr("需求将从当前列表移除，本地记录保留用于恢复。原 PRD、Figma 设计和分区开发状态不受影响。", "Remove this requirement from the active list. Local records remain recoverable. Original PRDs, Figma designs and section progress are unchanged.")
        case .release: return L10n.tr("归档后默认隐藏此版本及其需求，已有需求和关联全部保留。勾选「显示归档版本」可查看，也可以恢复版本。", "Archiving hides this version and its requirements by default, preserving all records and links. Enable Show archived versions to view or restore it.")
        }
    }
}
private enum RequirementViewError: LocalizedError {
    case unavailable, associationFailed, missingFile
    var errorDescription: String? {
        switch self {
        case .unavailable: return L10n.tr("当前正在读取或保存，请稍后再试。", "A read or save is in progress. Please try again shortly.")
        case .associationFailed: return L10n.tr("版本已创建，但需求关联未完成。请关闭此窗口，在需求的版本菜单中选择刚创建的版本。", "The version was created, but linking failed. Close this window and select the new version from the requirement’s version menu.")
        case .missingFile: return L10n.tr("本地资料暂不可用，请在「资料」中检查或重新关联文件。", "The local document is unavailable. Check it in Documents or attach it again.")
        }
    }
}
private struct RequirementTextEditor: View {
    let title: String
    let nameLabel: String
    let detailLabel: String
    let disabled: Bool
    let saveTitle: String
    let onSave: (String, String) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var detail: String
    @State private var error: String?
    private let originalName: String
    private let originalDetail: String
    @State private var confirmingDiscard = false
    private var isDirty: Bool { name != originalName || detail != originalDetail }
    @FocusState private var nameFocused: Bool

    init(title: String, nameLabel: String, detailLabel: String, initialTitle: String, initialDetail: String,
         disabled: Bool, saveTitle: String = L10n.tr("保存需求", "Save requirement"), onSave: @escaping (String, String) throws -> Void) {
        self.title = title; self.nameLabel = nameLabel; self.detailLabel = detailLabel
        self.disabled = disabled; self.saveTitle = saveTitle; self.onSave = onSave
        originalName = initialTitle; originalDetail = initialDetail
        _name = State(initialValue: initialTitle); _detail = State(initialValue: initialDetail)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 7) {
                Text(title).font(.title2.weight(.semibold))
                Text(L10n.tr("名称与说明可自定义，仅用于 Layrune，不会修改 PRD 或 Figma 原稿。", "Customize the name and details in Layrune. Original PRDs and Figma designs stay unchanged."))
                    .font(.system(size: 14)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 7) {
                Text(nameLabel).font(.system(size: 14, weight: .medium))
                TextField(nameLabel, text: $name, axis: .vertical).lineLimit(1...3)
                    .textFieldStyle(.roundedBorder).focused($nameFocused)
            }
            VStack(alignment: .leading, spacing: 7) {
                Text(detailLabel).font(.system(size: 14, weight: .medium))
                TextEditor(text: $detail).font(.body).frame(height: 160)
                    .padding(6).background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2)))
                    .accessibilityLabel(detailLabel)
            }
            if let error { Label(error, systemImage: "exclamationmark.circle").font(.system(size: 14)).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button(L10n.tr("取消", "Cancel")) { if isDirty { confirmingDiscard = true } else { dismiss() } }.keyboardShortcut(.cancelAction)
                Button(saveTitle) {
                    do { try onSave(name, detail); dismiss() } catch { self.error = error.localizedDescription }
                }.buttonStyle(FigmanPrimaryButtonStyle())
                    .keyboardShortcut("s", modifiers: .command).disabled(disabled || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(24).frame(width: 520).onAppear { nameFocused = true }
            .interactiveDismissDisabled(isDirty)
            .confirmationDialog(L10n.tr("丢弃未保存的修改？", "Discard unsaved changes?"), isPresented: $confirmingDiscard) {
                Button(L10n.tr("继续编辑", "Keep editing"), role: .cancel) {}
                Button(L10n.tr("丢弃修改", "Discard changes"), role: .destructive) { dismiss() }
            }
    }
}
private struct RequirementColumnFramesKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, last in last })
    }
}
private struct RequirementBoardViewportKey: EnvironmentKey { static var defaultValue: CGSize = .zero }
private extension EnvironmentValues {
    var requirementBoardViewport: CGSize {
        get { self[RequirementBoardViewportKey.self] }
        set { self[RequirementBoardViewportKey.self] = newValue }
    }
}
private struct RequirementMetadataStyle: ViewModifier {
    func body(content: Content) -> some View {
        content.font(.system(size: 14))
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(Color.secondary.opacity(0.065), in: RoundedRectangle(cornerRadius: 7))
    }
}

/// Keeps related controls together while wrapping whole controls, without shrinking their text.
private struct RequirementMetadataLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrangement(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrangement(width: bounds.width, subviews: subviews)
        for (view, frame) in zip(subviews, result.frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrangement(width: CGFloat?, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        let limit = max(1, width ?? .greatestFiniteMagnitude)
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, usedWidth: CGFloat = 0
        var frames: [CGRect] = []
        for view in subviews {
            let ideal = view.sizeThatFits(.unspecified)
            let size = view.sizeThatFits(ProposedViewSize(width: min(ideal.width, limit), height: nil))
            if x > 0 && x + size.width > limit { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            usedWidth = max(usedWidth, x + size.width)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (CGSize(width: usedWidth, height: y + rowHeight), frames)
    }
}

private struct RequirementDraggableCard<Content: View>: View {
    let record: RequirementRecord
    let disabled: Bool
    let onChanged: (DragGesture.Value, CGSize) -> Void
    let onEnded: (DragGesture.Value, CGSize) -> Void
    @ViewBuilder let content: (AnyView) -> Content
    @Environment(\.requirementBoardViewport) private var viewport
    var body: some View {
        content(AnyView(
            Image(systemName: "line.3.horizontal").font(.system(size: 13, weight: .medium))
                .frame(width: 24, height: 26).contentShape(Rectangle())
                .foregroundStyle(.secondary)
                .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
                .help(L10n.tr("拖到版本列以调整归属，也可使用版本菜单", "Drag to a version column, or use the version menu"))
                .accessibilityLabel(L10n.tr("拖动需求 \(record.title)", "Drag requirement \(record.title)"))
                .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named("FigmanRequirementVersionBoard"))
                    .onChanged { if !disabled { onChanged($0, viewport) } }
                    .onEnded { onEnded($0, viewport) })
                .opacity(disabled ? 0.4 : 1)
        ))
    }
}

struct RequirementCreationDraft: Identifiable {
    let id = UUID()
    let title: String
    let prdIDs: [String]
    let sectionIDs: [String]
}

enum RequirementAssociationError: LocalizedError {
    case projectUnavailable
    var errorDescription: String? {
        L10n.tr("项目已切换或正在处理，请关闭后在原项目重试。", "The project changed or is busy. Close this window and retry in the original project.")
    }
}

/// Collects all associations as a draft; Create is the sole persistent operation.
struct RequirementCreationSheet: View {
    let projectDirectory: URL
    let isBusy: Bool
    let onCreated: () -> Void
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var detail = ""
    @State private var sourceIDs: Set<String>
    @State private var sectionIDs: [String]
    @State private var versionID: String?
    @State private var sources: [PRDAttachment] = []
    @State private var releases: [ReleaseRecord] = []
    @State private var sourceQuery = ""
    @State private var selectedOnly = false
    @State private var choosingSections = false
    @State private var loading = false
    @State private var loadFailed = false
    @State private var saving = false
    @State private var errorMessage: String?
    @State private var openedDirectory: URL
    @State private var projectName = ""
    @FocusState private var nameFocused: Bool

    init(projectDirectory: URL, initialTitle: String = "", initialPRDIDs: [String] = [],
         initialSectionIDs: [String] = [], initialVersionID: String? = nil, isBusy: Bool,
         onCreated: @escaping () -> Void) {
        self.projectDirectory = projectDirectory; self.isBusy = isBusy; self.onCreated = onCreated
        _name = State(initialValue: initialTitle); _sourceIDs = State(initialValue: Set(initialPRDIDs))
        _sectionIDs = State(initialValue: initialSectionIDs); _versionID = State(initialValue: initialVersionID)
        _openedDirectory = State(initialValue: projectDirectory)
    }

    private var projectChanged: Bool { model.projectDirectory != openedDirectory || projectDirectory != openedDirectory }
    private var unavailable: Bool { isBusy || model.isBusy || loading || loadFailed || saving || projectChanged }
    private var visibleSources: [PRDAttachment] {
        let term = sourceQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return sources.filter { (!selectedOnly || sourceIDs.contains($0.id)) &&
            (term.isEmpty || $0.title.localizedCaseInsensitiveContains(term) || ($0.sourceURL?.localizedCaseInsensitiveContains(term) ?? false)) }
    }
    private var missingSourceIDs: [String] { sourceIDs.subtracting(Set(sources.map(\.id))).sorted() }
    private var scopeSummary: String {
        if sectionIDs.isEmpty { return L10n.tr("项目共用", "Project-wide") }
        let names = Dictionary(model.allModules.map { ($0.id, model.displayTitle(for: $0)) }, uniquingKeysWith: { first, _ in first })
        let preview = sectionIDs.prefix(2).map { names[$0] ?? L10n.tr("未加载分区", "Unloaded section") }.joined(separator: "、")
        return L10n.tr("\(sectionIDs.count) 个分区 · \(preview)", "\(sectionIDs.count) sections · \(preview)") + (sectionIDs.count > 2 ? "…" : "")
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.tr("新建需求", "New requirement")).font(.title2.weight(.semibold))
                Label(projectName.isEmpty ? model.currentProjectName : projectName, systemImage: "folder")
                    .foregroundStyle(.secondary)
                Text(L10n.tr("把 PRD 与设计包装为一条需求，统一管理状态和版本。", "Wrap PRDs and designs into one requirement with its own status and version."))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(22)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(L10n.tr("需求名称", "Requirement name")).font(.system(size: 14, weight: .semibold))
                        TextField(L10n.tr("例如：账号登录体验优化", "e.g. Improve account sign-in"), text: $name, axis: .vertical)
                            .lineLimit(1...3).textFieldStyle(.roundedBorder).focused($nameFocused)
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        Text(L10n.tr("需求说明（选填）", "Details (optional)")).font(.system(size: 14, weight: .semibold))
                        TextEditor(text: $detail).frame(height: 90).padding(6)
                            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2)))
                            .accessibilityLabel(L10n.tr("需求说明", "Requirement details"))
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(L10n.tr("设计关联", "Linked designs")).font(.system(size: 14, weight: .semibold))
                                Text(scopeSummary).fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 12)
                            Button(L10n.tr("选择分区或文件夹…", "Choose sections or folders…")) { choosingSections = true }
                                .disabled(unavailable)
                        }
                        Text(L10n.tr("可跨多个分区。此范围仅用于需求，不会改动 PRD 自身的关联。", "Link multiple sections. This scope belongs to the requirement and does not change PRD links."))
                            .font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Picker(L10n.tr("关联版本", "Version"), selection: $versionID) {
                            Text(L10n.tr("暂不归入版本", "No version yet")).tag(Optional<String>.none)
                            ForEach(releases) { release in Text(release.title).tag(Optional(release.id)) }
                        }.disabled(unavailable)
                    }.padding(14).background(Color.secondary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
                    sourceSelection
                }.padding(22).disabled(unavailable)
            }.frame(minHeight: 0, maxHeight: .infinity)
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Text(L10n.tr("创建预览 · \(sourceIDs.count) 份 PRD · \(scopeSummary)", "Create preview · \(sourceIDs.count) PRDs · \(scopeSummary)"))
                    .font(.system(size: 14, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                if projectChanged {
                    Label(L10n.tr("项目已切换，请取消后在目标项目重新创建。", "The project changed. Cancel and create in the intended project."), systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                } else if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.circle").foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    if loading { ProgressView(L10n.tr("读取项目资料…", "Loading project documents…")).controlSize(.small) }
                    else if sourceIDs.isEmpty { Text(L10n.tr("至少选择一份 PRD。", "Choose at least one PRD.")).foregroundStyle(.secondary) }
                    if loadFailed { Button(L10n.tr("重试", "Retry")) { Task { await load() } }.disabled(projectChanged || model.isBusy) }
                    Spacer()
                    Button(L10n.tr("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
                    Button(L10n.tr("创建需求", "Create requirement"), action: save)
                        .buttonStyle(FigmanPrimaryButtonStyle()).keyboardShortcut("s", modifiers: .command)
                        .disabled(unavailable || sourceIDs.isEmpty || sourceIDs.count > 200 || !missingSourceIDs.isEmpty || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }.padding(20).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 14))
        .figmanSheetFrame(width: 760, preferredHeight: 800)
        .interactiveDismissDisabled(saving)
        .task { projectName = model.currentProjectName; nameFocused = true; await load() }
        .sheet(isPresented: $choosingSections) {
            SectionAssociationPicker(title: L10n.tr("选择需求的设计关联", "Choose requirement designs"), initialIDs: sectionIDs) { ids in
                guard !unavailable else { throw RequirementAssociationError.projectUnavailable }
                sectionIDs = ids
            }
        }
    }

    private var sourceSelection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L10n.tr("来源 PRD", "Source PRDs")).font(.system(size: 14, weight: .semibold))
                Text(L10n.tr("已选 \(sourceIDs.count) 份", "\(sourceIDs.count) selected")).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Toggle(L10n.tr("只看已选", "Selected only"), isOn: $selectedOnly).toggleStyle(.checkbox)
            }
            TextField(L10n.tr("搜索当前项目的 PRD 名称或链接", "Search this project’s PRD names or links"), text: $sourceQuery).textFieldStyle(.roundedBorder)
            if sources.isEmpty && !loading {
                Text(L10n.tr("当前项目还没有 PRD，请先到“PRD 资料”关联链接或文件。", "This project has no PRDs. Add links or files in PRD documents first."))
                    .foregroundStyle(.secondary).padding(.vertical, 10)
            } else {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(visibleSources) { item in
                        Toggle(isOn: Binding(get: { sourceIDs.contains(item.id) }, set: { selected in
                            if selected { sourceIDs.insert(item.id) } else { sourceIDs.remove(item.id) }
                        })) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title).fixedSize(horizontal: false, vertical: true)
                                Text(item.isProjectWide ? L10n.tr("资料范围：项目共用", "Document scope: project-wide") : L10n.tr("资料范围：\(item.sectionIDs.count) 个分区", "Document scope: \(item.sectionIDs.count) sections"))
                                    .font(.system(size: 12)).foregroundStyle(.secondary)
                            }.padding(.vertical, 4)
                        }.toggleStyle(.checkbox)
                    }
                    ForEach(missingSourceIDs, id: \.self) { id in
                        HStack {
                            Label(L10n.tr("原资料已移除或不可用 · \(id)", "Original document removed or unavailable · \(id)"), systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Button(L10n.tr("取消选择", "Deselect")) { sourceIDs.remove(id) }
                        }
                    }
                }
            }
            if sourceIDs.count > 200 { Text(L10n.tr("单条需求最多关联 200 份 PRD，请减少选择。", "One requirement supports up to 200 PRDs. Reduce the selection.")).foregroundStyle(.red) }
        }
    }

    private func load() async {
        guard !projectChanged else { return }
        loading = true; loadFailed = false; errorMessage = nil
        defer { loading = false }
        let directory = openedDirectory
        do {
            let result = try await Task.detached(priority: .utility) {
                (try PRDStore(directory: directory).list(), try ReleaseStore(directory: directory).list())
            }.value
            guard !Task.isCancelled, !projectChanged else { return }
            sources = result.0; releases = result.1.filter { $0.archivedAt == nil }
            if let id = versionID, !releases.contains(where: { $0.id == id }) { versionID = nil }
        } catch { loadFailed = true; errorMessage = error.localizedDescription }
    }

    private func save() {
        guard !unavailable, !sourceIDs.isEmpty, sourceIDs.count <= 200, missingSourceIDs.isEmpty else { return }
        saving = true; defer { saving = false }
        do {
            let orderedSources = sources.map(\.id).filter { sourceIDs.contains($0) }
            let store = RequirementStore(directory: openedDirectory)
            if let existing = try store.list().first(where: { Set($0.sourcePRDIDs) == Set(orderedSources) && Set($0.sectionIDs) == Set(sectionIDs) }) {
                errorMessage = L10n.tr("已有需求「\(existing.title)」使用这组资料和分区。草稿已保留；请取消后编辑原需求，或调整本次关联。", "“\(existing.title)” already uses these documents and sections. Your draft is preserved. Cancel to edit that requirement, or adjust these links.")
                return
            }
            _ = try store.create(title: name, detail: detail, sourcePRDIDs: orderedSources, sectionIDs: sectionIDs, versionID: versionID)
            NotificationCenter.default.post(name: .init("FigmanPRDUpdated"), object: nil)
            onCreated(); dismiss()
        } catch { errorMessage = error.localizedDescription }
    }
}
