import AppKit
import SwiftUI
import UniformTypeIdentifiers
import FigmaWorkbenchCore

struct PRDManagementView: View {
    let projectDirectory: URL
    let sectionID: String?
    let sectionName: String?
    let automaticPDF: Bool
    let isBusy: Bool
    let onGeneratePDF: (PRDAttachment) -> Void
    let embedded: Bool
    let onOpenRequirements: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: AppModel
    @State private var inspectedRequirementSection: ModuleRecord?
    @State private var items: [PRDAttachment] = []
    @State private var title = ""
    @State private var link = ""
    @State private var projectWide = false
    @State private var addingLink = false
    @State private var feedback: String?
    @State private var errorMessage: String?
    @State private var pendingRemoval: PRDAttachment?
    @State private var working = false
    @State private var selectedTab = 0
    @State private var pendingRequirement: PRDAttachment?
    @State private var pendingBatch: [PRDAttachment] = []
    @State private var appendRequirementID = ""
    @State private var connectionQueue: [PRDAttachment] = []
    @State private var pendingPDFRetry: PRDAttachment?
    @State private var requirementRecords: [RequirementRecord] = []
    @State private var query = ""
    @State private var sourceFilter: PRDSourceFilter = .all
    @State private var pdfFilter: PRDPDFFilter = .all
    @State private var bindingFilter: PRDBindingFilter = .all
    @State private var requirementFilter: PRDRequirementFilter = .all
    @State private var sectionFilter = ""
    @State private var sorting: PRDSort = .newest
    @State private var newSectionID = ""
    @State private var checkingConnection = false
    @State private var connectionBrand: DocumentServiceBrand?
    @State private var afterConnection: PRDAttachment?
    @State private var autoPDFBlockedID: String?
    @State private var managingAssociations: PRDAttachment?
    @State private var requirementDraft: RequirementCreationDraft?

    init(projectDirectory: URL, sectionID: String? = nil, sectionName: String? = nil,
         automaticPDF: Bool, isBusy: Bool = false, embedded: Bool = false,
         onOpenRequirements: (() -> Void)? = nil, onGeneratePDF: @escaping (PRDAttachment) -> Void) {
        self.projectDirectory = projectDirectory; self.sectionID = sectionID; self.sectionName = sectionName
        self.automaticPDF = automaticPDF; self.isBusy = isBusy; self.onGeneratePDF = onGeneratePDF
        self.embedded = embedded; self.onOpenRequirements = onOpenRequirements
    }

    private var store: PRDStore { PRDStore(directory: projectDirectory) }
    private var destinationSection: String? { sectionID == nil ? (newSectionID.isEmpty ? nil : newSectionID) : (projectWide ? nil : sectionID) }
    private var unavailable: Bool { working || isBusy || model.isBusy || checkingConnection || model.projectDirectory != projectDirectory }
    private var visibleItems: [PRDAttachment] {
        PRDBrowser.filter(items.filter { sectionID == nil || $0.applies(to: sectionID) },
                          requirements: requirementRecords, query: query, source: sourceFilter, pdf: pdfFilter,
                          binding: bindingFilter, requirement: requirementFilter,
                          sectionID: sectionFilter.isEmpty ? nil : sectionFilter, sort: sorting)
    }
    private var parsedBatch: PRDLinkBatch? { try? PRDLinkBatch.parse(link) }
    private var compatibleRequirements: [RequirementRecord] {
        requirementRecords
    }

    var body: some View {
        Group {
            if embedded { content }
            else { content.figmanSheetFrame(width: 980, preferredHeight: 780) }
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            if !embedded {
            header
                .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
            Divider()
            Picker(L10n.tr("资料管理视图", "Document management view"), selection: $selectedTab) {
                Text(L10n.tr("资料", "Documents")).tag(0)
                Text(L10n.tr("需求与版本", "Requirements & versions")).tag(1)
            }.pickerStyle(.segmented).padding(.horizontal, 24).padding(.vertical, 12)
                .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
            }
            Group {
                if selectedTab == 1 && !embedded {
                    RequirementManagementView(projectDirectory: projectDirectory, sectionID: sectionID, isBusy: isBusy) { id in
                        inspectedRequirementSection = model.groupForID(id)?.module
                    }
                } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        addControls
                        if addingLink { linkForm }
                        filterControls
                        if checkingConnection { ProgressView(L10n.tr("正在检查文档授权…", "Checking document authorization…")) }
                        if visibleItems.isEmpty {
                            ContentUnavailableView(items.isEmpty ? L10n.tr("还没有关联需求文档", "No linked requirement documents") : L10n.tr("没有符合筛选条件的 PRD", "No matching PRDs"), systemImage: "doc.text",
                                                   description: Text(items.isEmpty ? L10n.tr("添加一条文档链接，或导入本地 PRD 文件。导出分区给 AI 时，会同时整理项目通用资料和该分区资料。", "Add document links or import local PRD files. AI exports include project-wide and section references.") : L10n.tr("调整来源、PDF、关联范围或需求状态，或清除筛选。", "Adjust source, PDF, scope or requirement filters, or clear them.")))
                                .frame(maxWidth: .infinity).padding(.vertical, 22)
                        } else {
                            HStack {
                                Text(L10n.tr("已关联资料", "Linked documents")).font(.system(size: 14, weight: .semibold))
                                Text(L10n.tr("\(visibleItems.count) 份", "\(visibleItems.count) documents")).font(FigmanStyle.detailFont).foregroundStyle(.secondary)
                                Spacer()
                            }
                            LazyVStack(spacing: 12) { ForEach(visibleItems) { item in attachmentRow(item) } }
                        }
                    }.padding(24)
                }
                }
            }
            .frame(minHeight: 0, maxHeight: .infinity)
            Divider()
            footer
                .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
        }
        .font(FigmanStyle.bodyFont)
        .interactiveDismissDisabled(working || checkingConnection)
        .sheet(item: $connectionBrand, onDismiss: finishDocumentConnection) { brand in
            DocumentConnectionView(brand: brand)
        }
        .sheet(item: $inspectedRequirementSection) { module in
            AnyView(SectionDetailSheet(module: module, projectID: model.selectedProjectID))
        }
        .sheet(item: $managingAssociations) { item in
            let directory = projectDirectory
            SectionAssociationPicker(title: L10n.tr("管理关联 · \(item.title)", "Manage links · \(item.title)"), initialIDs: item.sectionIDs) { ids in
                guard !unavailable, model.projectDirectory == directory else { throw RequirementAssociationError.projectUnavailable }
                _ = try PRDStore(directory: directory).setSectionLinks(id: item.id, sectionIDs: ids)
                refresh()
                feedback = L10n.tr("资料关联已保存；已有需求的关联保持不变。", "Document links saved. Existing requirement links are unchanged.")
                NotificationCenter.default.post(name: .init("FigmanPRDUpdated"), object: nil)
            }
        }
        .sheet(item: $requirementDraft) { draft in
            RequirementCreationSheet(projectDirectory: projectDirectory, initialTitle: draft.title,
                initialPRDIDs: draft.prdIDs, initialSectionIDs: draft.sectionIDs, isBusy: isBusy) {
                    refresh(); openRequirements()
                }
        }
        .onAppear { refresh() }
        .onChange(of: destinationSection) { _, _ in appendRequirementID = "" }
        .onChange(of: projectDirectory) { _, _ in
            resetFilters(); newSectionID = ""; managingAssociations = nil; requirementDraft = nil; pendingRequirement = nil; pendingBatch = []; connectionQueue = []; pendingPDFRetry = nil; appendRequirementID = ""; afterConnection = nil; connectionBrand = nil; refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("FigmanPRDUpdated"))) { _ in refresh() }
        .alert(L10n.tr("把 PRD 和设计包装为一条需求？", "Create one requirement from these PRDs and the design?"), isPresented: Binding(get: { pendingRequirement != nil }, set: { if !$0 { pendingRequirement = nil } }), presenting: pendingRequirement) { item in
            Button(L10n.tr("创建需求", "Create requirement")) { finishRequirementPrompt(item, create: true) }
            Button(L10n.tr("暂不", "Not now"), role: .cancel) { finishRequirementPrompt(item, create: false) }
        } message: { item in
            Text(L10n.tr("已关联 \(max(1, pendingBatch.count)) 份资料。将它们和设计包装成一条需求，独立管理状态及版本。以后仍可追加 PRD。", "\(max(1, pendingBatch.count)) documents are linked. Wrap them and the design into one requirement with its own status and version. You can add more PRDs later."))
        }
        .alert(L10n.tr("移除这份资料关联？", "Remove this document link?"), isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }), presenting: pendingRemoval) { item in
            Button(L10n.tr("移除关联", "Remove link"), role: .destructive) {
                perform {
                    try store.remove(id: item.id)
                    feedback = L10n.tr("已移除关联；本地资料文件仍保留在项目中。", "Link removed; local document files remain in the project.")
                    pendingRemoval = nil
                }
            }.disabled(unavailable)
            Button(L10n.tr("取消", "Cancel"), role: .cancel) { pendingRemoval = nil }
        } message: { item in
            Text(L10n.tr("「\(item.title)」将从当前项目的资料列表与后续 AI 导出中移除。已导入文件和历史记录仍保留，可通过项目备份或手动恢复；不会删除原文档。", "“\(item.title)” will be removed from this project’s document list and future AI exports. Imported files and history remain recoverable. The original document is unchanged."))
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: "doc.text.fill").font(.title2).frame(width: 44, height: 44)
                .foregroundStyle(FigmanStyle.selectionText).background(FigmanStyle.selection, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(embedded ? L10n.tr("PRD 文档", "PRD documents") : L10n.tr("PRD、需求与版本", "PRDs, requirements & versions")).font(.title2.weight(.semibold))
                Text(sectionName.map { L10n.tr("分区：\($0)", "Section: \($0)") } ?? L10n.tr("当前项目的需求文档与参考资料", "Requirement documents and references for this project"))
                    .font(FigmanStyle.bodyFont).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            Button { refresh() } label: { Label(L10n.tr("刷新", "Refresh"), systemImage: "arrow.clockwise") }
                .disabled(working)
        }.padding(24)
    }

    private var addControls: some View {
        VStack(alignment: .leading, spacing: 13) {
            if sectionID != nil {
                Picker(L10n.tr("新资料归属", "Document scope"), selection: $projectWide) {
                    Text(L10n.tr("当前分区", "Current section")).tag(false)
                    Text(L10n.tr("项目通用", "Project-wide")).tag(true)
                }.pickerStyle(.segmented).frame(maxWidth: 350)
                Text(projectWide ? L10n.tr("项目通用资料会随每个分区一起导出。", "Project-wide documents are included with every section export.") : L10n.tr("当前分区资料只随这个分区导出。", "Section documents are exported with this section only."))
                    .font(FigmanStyle.detailFont).foregroundStyle(.secondary)
            } else {
                Picker(L10n.tr("新资料绑定", "Link new documents to"), selection: $newSectionID) {
                    Text(L10n.tr("项目通用 · \(model.currentProjectName)", "Project-wide · \(model.currentProjectName)")).tag("")
                    ForEach(model.allModules) { module in Text("\(module.pageName) / \(module.name)").tag(module.id) }
                }.frame(maxWidth: 520).id("prd.newSection.\(L10n.language.rawValue)")
                Text(L10n.tr("项目通用资料随每个分区导出；选择分区后，只随该分区导出。", "Project-wide documents accompany every section; section documents accompany that section only."))
                    .font(FigmanStyle.detailFont).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Button { addingLink.toggle() } label: { Label(L10n.tr("添加链接", "Add links"), systemImage: "link.badge.plus") }
                    .buttonStyle(FigmanPrimaryButtonStyle())
                Button { importDocument() } label: { Label(L10n.tr("导入本地文件", "Import local file"), systemImage: "doc.badge.plus") }
                Spacer()
            }
            Text(automaticPDF
                 ? L10n.tr("自动 PDF 已开启，飞书 / Lark 授权后自动获取。", "Automatic PDF is on. Feishu / Lark documents are fetched after authorization.")
                 : L10n.tr("自动 PDF 已关闭，可在资料卡片中手动导出或关联 PDF。", "Automatic PDF is off. Export or attach PDFs from document cards."))
                .font(FigmanStyle.detailFont).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.disabled(unavailable)
    }

    private var linkForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("添加文档链接", "Add document links")).font(.system(size: 14, weight: .semibold))
            LabeledContent(L10n.tr("名称", "Name")) { TextField(L10n.tr("例如：功能需求说明", "e.g. Feature requirements"), text: $title).textFieldStyle(.roundedBorder) }
            LabeledContent(L10n.tr("链接", "Links")) {
                TextField(L10n.tr("多个链接用逗号、空格或换行分隔", "Separate links with commas, spaces or new lines"), text: $link, axis: .vertical)
                    .lineLimit(3...6).textFieldStyle(.roundedBorder)
            }
            Picker(L10n.tr("关联需求", "Requirement"), selection: $appendRequirementID) {
                Text(L10n.tr("保存后选择是否新建一条需求", "Decide whether to create one requirement after saving")).tag("")
                ForEach(compatibleRequirements) { Text($0.title).tag($0.id) }
            }.id("prd.appendRequirement.\(L10n.language.rawValue)")
            if !appendRequirementID.isEmpty {
                Text(L10n.tr("追加到所选需求；需求原有关联分区和版本保持不变。", "Append to the chosen requirement; its section links and version stay unchanged."))
                    .font(FigmanStyle.detailFont).foregroundStyle(.secondary)
            }
            if let batch = parsedBatch {
                Text(L10n.tr("\(batch.urls.count) 份文档 · 已合并 \(batch.duplicateCount) 个重复链接", "\(batch.urls.count) documents · \(batch.duplicateCount) duplicate links merged"))
                    .font(FigmanStyle.detailFont).foregroundStyle(.secondary)
            }
            if !link.isEmpty && parsedBatch == nil {
                Text((try? PRDLinkBatch.parse(link)) == nil ? L10n.tr("请检查链接格式；使用逗号、空格或换行分隔。", "Check the URLs; separate them with commas, spaces or new lines.") : "").font(FigmanStyle.detailFont).foregroundStyle(.red)
            }
            HStack {
                Text(L10n.tr("首次关联飞书 / Lark 文档时会检查授权。", "Authorization is checked when first linking Feishu / Lark documents.")).font(FigmanStyle.detailFont).foregroundStyle(.secondary)
                Spacer()
                Button(L10n.tr("取消", "Cancel")) { addingLink = false }
                Button(L10n.tr("保存链接", "Save links")) { addLink() }
                    .disabled(parsedBatch == nil)
            }
        }
        .padding(18).background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
        .disabled(unavailable)
    }

    private func attachmentRow(_ item: PRDAttachment) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: item.sourceURL == nil ? "doc.text" : "link")
                    .font(.title3).foregroundStyle(.secondary).frame(width: 26).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.title).font(.system(size: 14, weight: .semibold)).textSelection(.enabled)
                    HStack(alignment: .top, spacing: 10) {
                        Text(associationSummary(item)).fixedSize(horizontal: false, vertical: true)
                        Text(item.pdfState?.title ?? (item.pdfFilename == nil ? L10n.tr("暂无 PDF", "No PDF") : L10n.tr("已关联 PDF", "PDF attached"))).fixedSize()
                    }.font(FigmanStyle.detailFont).foregroundStyle(.secondary)
                    if let message = item.pdfStatusMessage {
                        Text(message).font(FigmanStyle.detailFont).foregroundStyle(.secondary).lineLimit(3)
                    }
                    if let link = item.sourceURL {
                        Text(link).font(FigmanStyle.detailFont).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                    }
                }
                Spacer(minLength: 8)
                Button(role: .destructive) { pendingRemoval = item } label: { Label(L10n.tr("移除", "Remove"), systemImage: "trash") }
                    .labelStyle(.iconOnly).help(L10n.tr("移除资料关联", "Remove document link")).accessibilityLabel(L10n.tr("移除「\(item.title)」关联", "Remove “\(item.title)” link"))
            }
            ViewThatFits(in: .horizontal) {
                attachmentActions(item, stacked: false).fixedSize(horizontal: true, vertical: false)
                attachmentActions(item, stacked: true)
            }
        }
        .padding(18).background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.14)))
        .disabled(unavailable)
    }

    private func attachmentActions(_ item: PRDAttachment, stacked: Bool) -> some View {
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                             : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            HStack(spacing: 10) {
                if let record = requirementRecords.first(where: { $0.sourcePRDIDs.contains(item.id) && (sectionID == nil || $0.applies(to: sectionID)) }) {
                    Button(L10n.tr("需求 · \(record.status.title)", "Requirement · \(record.status.title)")) { openRequirements() }
                } else {
                    Button(L10n.tr("生成需求", "Create requirement")) { pendingRequirement = item }
                }
                if item.sourceURL != nil { Button(L10n.tr("打开原链接", "Open source link")) { openLink(item) } }
                if item.localFilename != nil { Button(L10n.tr("打开本地文件", "Open local file")) { openFile(item, pdf: false) } }
            }
            HStack(spacing: 10) {
                Button { managingAssociations = item } label: {
                    Label(L10n.tr("管理关联", "Manage links"), systemImage: "rectangle.3.group")
                }.accessibilityLabel(L10n.tr("管理 \(item.title) 的关联分区", "Manage linked sections for \(item.title)"))
                if item.pdfFilename != nil { Button(L10n.tr("查看 PDF", "View PDF")) { openFile(item, pdf: true) } }
                if isFeishuLink(item.sourceURL) {
                    Button(item.pdfState == .failed || item.pdfState == .awaitingAuthorization || item.pdfState == .generating ? L10n.tr("重试 PDF", "Retry PDF") : L10n.tr("导出 PDF", "Export PDF")) { requestPDF(item) }
                        .help(L10n.tr("通过对应平台的文档授权获取 PDF。", "Fetch a PDF using the document provider’s authorization."))
                }
                Menu(L10n.tr("更多", "More")) {
                    Button(L10n.tr("关联本地 PDF…", "Attach local PDF…")) { importPDF(for: item) }
                    if let link = item.sourceURL {
                        Button(L10n.tr("复制原链接", "Copy source link")) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(link, forType: .string) }
                    }
                }.menuStyle(.borderlessButton).fixedSize()
            }
        }.controlSize(.regular).font(FigmanStyle.bodyFont)
    }

    private var footer: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                } else if let feedback {
                    Label(feedback, systemImage: "checkmark.circle").foregroundStyle(.secondary)
                } else {
                    Text(L10n.tr("AI 导出会一并带上原链接和已关联文件。", "AI exports include source links and attached files.")).foregroundStyle(.secondary)
                }
            }.font(FigmanStyle.bodyFont).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if !embedded { Button(L10n.tr("完成", "Done")) { dismiss() }.keyboardShortcut(.cancelAction).disabled(working || checkingConnection) }
        }.padding(20)
    }

    private var filterControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField(L10n.tr("搜索 PRD 名称或链接", "Search PRD names or links"), text: $query).textFieldStyle(.roundedBorder)
                Button(L10n.tr("清除筛选", "Clear filters")) { resetFilters() }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 16)], alignment: .leading, spacing: 10) {
                Picker(L10n.tr("来源", "Source"), selection: $sourceFilter) { ForEach(PRDSourceFilter.allCases) { Text($0.title).tag($0) } }.id("prd.sourceFilter.\(L10n.language.rawValue)")
                Picker("PDF", selection: $pdfFilter) { ForEach(PRDPDFFilter.allCases) { Text($0.title).tag($0) } }.id("prd.pdfFilter.\(L10n.language.rawValue)")
                Picker(L10n.tr("范围", "Scope"), selection: $bindingFilter) { ForEach(PRDBindingFilter.allCases) { Text($0.title).tag($0) } }.id("prd.bindingFilter.\(L10n.language.rawValue)")
                Picker(L10n.tr("需求", "Requirements"), selection: $requirementFilter) { ForEach(PRDRequirementFilter.allCases) { Text($0.title).tag($0) } }.id("prd.requirementFilter.\(L10n.language.rawValue)")
                Picker(L10n.tr("绑定分区", "Linked section"), selection: $sectionFilter) {
                    Text(L10n.tr("全部分区", "All sections")).tag("")
                    ForEach(model.allModules.filter { sectionID == nil || $0.id == sectionID }) { module in
                        Text(module.name).tag(module.id)
                    }
                    ForEach(Array(Set(items.flatMap(\.sectionIDs)).subtracting(Set(model.allModules.map(\.id)))).sorted(), id: \.self) { id in
                        Text(L10n.tr("未加载分区 · ", "Unloaded section · ") + id).tag(id)
                    }
                }.id("prd.sectionFilter.\(L10n.language.rawValue)")
                Picker(L10n.tr("排序", "Sort"), selection: $sorting) { ForEach(PRDSort.allCases) { Text($0.title).tag($0) } }.id("prd.sort.\(L10n.language.rawValue)")
            }.controlSize(.regular)
            Text(L10n.tr("所属项目：\(model.currentProjectName)", "Project: \(model.currentProjectName)"))
                .font(FigmanStyle.detailFont).foregroundStyle(.secondary)
        }.padding(16).background(Color.secondary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
    }

    private func resetFilters() {
        query = ""; sourceFilter = .all; pdfFilter = .all; bindingFilter = .all
        requirementFilter = .all; sectionFilter = ""; sorting = .newest
    }

    private func openRequirements() {
        if embedded { onOpenRequirements?() } else { selectedTab = 1 }
    }

    private func refresh() {
        do {
            items = try store.list()
            requirementRecords = try RequirementStore(directory: projectDirectory).list()
            errorMessage = nil
        }
        catch { errorMessage = error.localizedDescription }
    }

    private func perform(_ body: () throws -> Void) {
        guard !unavailable else { return }
        working = true; errorMessage = nil; feedback = nil
        defer { working = false }
        do {
            try body(); items = try store.list()
            requirementRecords = try RequirementStore(directory: projectDirectory).list()
            NotificationCenter.default.post(name: .init("FigmanPRDUpdated"), object: nil)
        }
        catch { errorMessage = error.localizedDescription }
    }

    private func addLink() {
        guard parsedBatch != nil else { return }
        perform {
            let batch = try store.addLinks(link, title: title, sectionID: destinationSection)
            if !appendRequirementID.isEmpty {
                _ = try RequirementStore(directory: projectDirectory).appendPRDs(id: appendRequirementID, sourcePRDIDs: batch.map(\.id), allowCrossSectionReferences: true)
            }
            pendingBatch = batch
            title = ""; link = ""; addingLink = false
            feedback = L10n.tr("已保存 \(batch.count) 份资料；重复链接沿用已有记录。", "Saved \(batch.count) documents; duplicate links reuse existing records.")
            connectionQueue = batch.filter { $0.sourceURL.flatMap(URL.init(string:)).flatMap { DocumentServiceBrand.detect(url: $0) } != nil }
            checkNextDocumentConnection()
        }
    }

    private func checkNextDocumentConnection() {
        guard !connectionQueue.isEmpty else {
            if appendRequirementID.isEmpty { pendingRequirement = pendingBatch.first }
            else {
                if automaticPDF { model.generatePRDPDFBatch(pendingBatch, project: projectDirectory) }
                pendingBatch = []; appendRequirementID = ""
            }
            return
        }
        let item = connectionQueue.removeFirst()
        guard let url = item.sourceURL.flatMap(URL.init(string:)), let brand = DocumentServiceBrand.detect(url: url) else { checkNextDocumentConnection(); return }
        checkingConnection = true
        Task {
            let needed = await model.documentConnectionNeeded(for: url)
            checkingConnection = false
            guard model.projectDirectory == projectDirectory else { return }
            if needed {
                _ = try? store.setPDFState(id: item.id, state: .awaitingAuthorization)
                afterConnection = item; connectionBrand = brand
            } else { checkNextDocumentConnection() }
        }
    }

    private func finishDocumentConnection() {
        guard let item = afterConnection else { return }
        afterConnection = nil
        if let retry = pendingPDFRetry {
            pendingPDFRetry = nil
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard model.projectDirectory == projectDirectory else { return }
                model.generatePRDPDFBatch([retry], project: projectDirectory)
            }
            return
        }
        if let value = item.sourceURL, let url = URL(string: value), let brand = DocumentServiceBrand.detect(url: url) {
            // One authorization prompt per service in a batch; each document retains its own PDF state.
            let connected = model.isDocumentConnected(brand: brand)
            for reference in pendingBatch where reference.sourceURL.flatMap(URL.init(string:)).flatMap({ DocumentServiceBrand.detect(url: $0) }) == brand {
                _ = try? store.setPDFState(id: reference.id, state: connected ? .pending : .awaitingAuthorization)
            }
            connectionQueue.removeAll { $0.sourceURL.flatMap(URL.init(string:)).flatMap({ DocumentServiceBrand.detect(url: $0) }) == brand }
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard model.projectDirectory == projectDirectory else { return }
            refresh(); checkNextDocumentConnection()
        }
    }

    private func importDocument() {
        guard !unavailable else { return }
        let panel = NSOpenPanel()
        panel.title = L10n.tr("导入 PRD 文件", "Import PRD file"); panel.prompt = L10n.tr("导入副本", "Import a copy")
        panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.allowedContentTypes = ["pdf", "doc", "docx", "md", "markdown", "txt", "rtf"].compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let accessed = url.startAccessingSecurityScopedResource(); defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        perform {
            let item = try store.importFile(url, title: url.deletingPathExtension().lastPathComponent, sectionID: destinationSection)
            pendingRequirement = item
            feedback = L10n.tr("文件副本已保存到项目；原文件保持不变。", "A copy was saved in the project. The original file is unchanged.")
        }
    }

    private func finishRequirementPrompt(_ item: PRDAttachment, create: Bool) {
        pendingRequirement = nil
        let batch = pendingBatch.isEmpty ? [item] : pendingBatch
        if create {
            var seen = Set<String>()
            let ids = batch.flatMap(\.sectionIDs).filter { seen.insert($0).inserted }
            requirementDraft = RequirementCreationDraft(title: item.title, prdIDs: batch.map(\.id), sectionIDs: sectionID.map { [$0] } ?? ids)
        }
        pendingBatch = []
        if automaticPDF { model.generatePRDPDFBatch(batch, project: projectDirectory) }
    }

    private func importPDF(for item: PRDAttachment) {
        guard !unavailable else { return }
        let panel = NSOpenPanel()
        panel.title = L10n.tr("关联 PDF 副本", "Attach PDF copy"); panel.prompt = L10n.tr("关联 PDF", "Attach PDF")
        panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.pdf]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let accessed = url.startAccessingSecurityScopedResource(); defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        perform { _ = try store.attachPDF(id: item.id, url); feedback = L10n.tr("PDF 副本已关联。", "PDF copy attached.") }
    }

    private func requestPDF(_ item: PRDAttachment) {
        guard !isBusy, !checkingConnection else { return }
        errorMessage = nil
        guard let url = item.sourceURL.flatMap(URL.init(string:)), let brand = DocumentServiceBrand.detect(url: url) else { return }
        checkingConnection = true
        Task { @MainActor in
            let needed = await model.documentConnectionNeeded(for: url)
            checkingConnection = false
            guard model.projectDirectory == projectDirectory else { return }
            if needed {
                _ = try? store.setPDFState(id: item.id, state: .awaitingAuthorization)
                pendingPDFRetry = item; afterConnection = item; connectionBrand = brand; refresh()
            } else { onGeneratePDF(item) }
        }
    }

    private func openLink(_ item: PRDAttachment) {
        guard let value = item.sourceURL, let url = URL(string: value), ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { return }
        if !NSWorkspace.shared.open(url) { errorMessage = L10n.tr("无法打开原链接，请复制链接后打开。", "Could not open the source. Copy the link and open it in a browser.") }
    }

    private func openFile(_ item: PRDAttachment, pdf: Bool) {
        do {
            let file = try (pdf ? store.pdfFileURL(for: item) : store.localFileURL(for: item))
            guard let url = file else {
                errorMessage = L10n.tr("文件副本暂不可用，请重新导入或关联 PDF。", "The file copy is unavailable. Import it again or attach a PDF."); return
            }
            if !NSWorkspace.shared.open(url) { errorMessage = L10n.tr("系统无法打开这份文件，请检查对应文档应用。", "The file could not be opened. Check the associated document application.") }
        } catch { errorMessage = error.localizedDescription }
    }

    private func associationSummary(_ item: PRDAttachment) -> String {
        if item.isProjectWide { return L10n.tr("项目共用", "Project-wide") }
        let names = item.sectionIDs.prefix(2).map { model.groupForID($0).map { model.displayTitle(for: $0.module) } ?? L10n.tr("分区暂未加载", "Section not loaded") }
        if item.sectionIDs.count == 1 { return names.joined(separator: "、") }
        return L10n.tr("\(item.sectionIDs.count) 个分区 · ", "\(item.sectionIDs.count) sections · ") + names.joined(separator: "、") + (item.sectionIDs.count > 2 ? "…" : "")
    }

    private func isFeishuLink(_ value: String?) -> Bool {
        guard let value, let url = URL(string: value) else { return false }
        return DocumentServiceBrand.detect(url: url) != nil
    }
}
