import AppKit
import SwiftUI
import FigmaWorkbenchCore

struct AIOrganizationSettingsView: View {
    @ObservedObject var controller: AIOrganizationController
    @Environment(\.dismiss) private var dismiss
    @State private var draft = AIOrganizationSettingsDraft()
    @State private var removeKeyPresented = false

    private var matchesSavedAddress: Bool {
        draft.baseURL.trimmingCharacters(in: .whitespacesAndNewlines) == controller.settings.baseURL
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label(L10n.tr("AI 整理服务", "AI organization service"), systemImage: "sparkles")
                .font(.title2.weight(.semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(L10n.tr("连接支持 OpenAI 兼容接口的服务，用于生成本地管理建议。只有你点击测试或生成时才发送请求。", "Connect a service with an OpenAI-compatible API to suggest local organization changes. Requests are sent only when you test the connection or generate suggestions."))
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    field(L10n.tr("API 地址", "API base URL")) {
                        TextField("https://api.example.com/v1", text: $draft.baseURL)
                            .textContentType(.URL).textFieldStyle(.roundedBorder)
                    }
                    Text(L10n.tr("使用 HTTPS 接口地址，例如以 /v1 结尾的地址；不要填写聊天网页、密钥或请求参数。", "Use an HTTPS API base URL, such as one ending in /v1. Do not enter a chat website, key, or query parameters."))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    field(L10n.tr("模型名称", "Model name")) {
                        TextField(L10n.tr("服务提供方给出的模型 ID", "Model ID from your provider"), text: $draft.model)
                            .textFieldStyle(.roundedBorder)
                    }
                    field(L10n.tr("API 密钥", "API key")) {
                        SecureField(L10n.tr("输入新密钥；留空保留此服务的已有密钥", "Enter a new key; leave empty to keep this service's saved key"), text: $draft.newKey)
                            .textFieldStyle(.roundedBorder).textContentType(.password)
                    }
                    Label(matchesSavedAddress ? controller.credentialState.title : L10n.tr("服务地址已修改；新服务使用独立密钥", "Address changed; a different service uses its own key"), systemImage: "key")
                        .font(.callout).foregroundStyle(.secondary)
                    Text(L10n.tr("密钥仅保存在本机 Keychain，按服务来源隔离，不会回填显示。地址和模型单独保存在本机设置中。", "Keys stay in local Keychain, isolated by service origin, and are never displayed again. The URL and model are saved separately in local settings."))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Divider()
                    Label(L10n.tr("连接测试只发送最小合成文字，不包含项目内容。测试和整理可能产生服务提供方的 API 费用。", "A connection test sends only minimal synthetic text, without project data. Tests and organization requests may incur your provider's API charges."), systemImage: "info.circle")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                    if controller.isBusy { ProgressView(controller.stage.title).controlSize(.small) }
                    else if controller.stage == .cancelled { Label(controller.stage.title, systemImage: "stop.circle").foregroundStyle(.secondary) }
                    if let message = controller.message {
                        Label(message, systemImage: controller.connectionTestPassed ? "checkmark.circle" : "checkmark")
                            .foregroundStyle(controller.connectionTestPassed ? Color.green : Color.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if controller.credentialState != .missing {
                        Button(L10n.tr("移除已保存服务的密钥…", "Remove saved service key…"), role: .destructive) { removeKeyPresented = true }
                            .disabled(controller.isBusy || !matchesSavedAddress)
                    }
                }.padding(.trailing, 5)
            }
            if let error = controller.errorMessage { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            Divider()
            ViewThatFits(in: .horizontal) {
                HStack { closeButton; Spacer(); settingsActions }
                VStack(alignment: .trailing, spacing: 12) { settingsActions; closeButton }
            }
        }
        .padding(24).figmanSheetFrame(width: aiOrganizationSheetWidth(720), preferredHeight: 740)
        .interactiveDismissDisabled(controller.isBusy)
        .onAppear { draft = AIOrganizationSettingsDraft(settings: controller.settings) }
        .onChange(of: controller.settings) { previous, current in
            draft.refreshIfUnedited(from: previous, to: current)
        }
        .task { await controller.refreshCredentialState() }
        .onDisappear { draft.newKey = "" }
        .confirmationDialog(L10n.tr("移除此服务保存在钥匙串中的密钥？", "Remove this service's saved Keychain key?"), isPresented: $removeKeyPresented, titleVisibility: .visible) {
            Button(L10n.tr("移除密钥", "Remove key"), role: .destructive) { Task { await controller.deleteKey() } }
            Button(L10n.tr("取消", "Cancel"), role: .cancel) { }
        } message: {
            Text(controller.destination)
        }
    }

    private var closeButton: some View {
        Button(L10n.tr("关闭", "Close")) { dismiss() }.keyboardShortcut(.cancelAction).disabled(controller.isBusy)
    }
    @ViewBuilder private var settingsActions: some View {
        if controller.canCancel { Button(L10n.tr("取消请求", "Cancel request")) { controller.cancel() } }
        Button(L10n.tr("保存配置", "Save configuration")) { save(test: false) }.disabled(controller.isBusy)
        Button(L10n.tr("保存并测试连接", "Save & test connection")) { save(test: true) }
            .buttonStyle(FigmanPrimaryButtonStyle()).disabled(controller.isBusy || draft.baseURL.isEmpty || draft.model.isEmpty)
    }
    private func save(test: Bool) {
        let key = draft.newKey
        Task {
            if await controller.save(baseURL: draft.baseURL, model: draft.model, newKey: key) {
                draft = AIOrganizationSettingsDraft(settings: controller.settings)
                if test { controller.testConnection() }
            }
        }
    }
    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) { Text(title).font(.headline); content() }
            .disabled(controller.isBusy)
    }
}

struct AIOrganizationSheet: View {
    @ObservedObject var controller: AIOrganizationController
    let projectID: String
    let items: [AIOrganizationItem]
    let initiallySelectedIDs: Set<String>
    let initialGuidance: String
    let allowDefaultSelection: Bool
    let onApply: ([AIOrganizationSuggestion]) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var selectedIDs: Set<String> = []
    @State private var dimensions = Set(AIOrganizationDimension.allCases)
    @State private var selectedSuggestions: Set<String> = []
    @State private var editedValues: [String: String] = [:]
    @State private var sentRequest: AIOrganizationRequest?
    @State private var expectedRequestID: String?
    @State private var settingsPresented = false
    @State private var applying = false
    @State private var appliedCount: Int?
    @State private var localError: String?
    @State private var initialized = false
    @State private var guidance = ""
    @State private var reviewItemID = ""
    @State private var discardConfirmation = false
    @State private var discardClosesWindow = false

    init(controller: AIOrganizationController, projectID: String, items: [AIOrganizationItem],
         initiallySelectedIDs: Set<String> = [], initialGuidance: String = "", allowDefaultSelection: Bool = true,
         onApply: @escaping ([AIOrganizationSuggestion]) async -> Bool) {
        self.controller = controller; self.projectID = projectID; self.items = items
        self.initiallySelectedIDs = initiallySelectedIDs; self.initialGuidance = initialGuidance
        self.allowDefaultSelection = allowDefaultSelection; self.onApply = onApply
    }

    private var selectedItems: [AIOrganizationItem] { items.filter { selectedIDs.contains($0.id) } }
    private var suggestions: [AIOrganizationSuggestion] { editingResults ? (controller.proposal?.suggestions ?? []) : [] }
    private var visibleSuggestions: [AIOrganizationSuggestion] { suggestions.filter { reviewItemID.isEmpty || $0.itemID == reviewItemID } }
    private var editingResults: Bool { sentRequest != nil && AIOrganizationReviewDraft.matches(controller.proposal, projectID: projectID, requestID: expectedRequestID) }
    private var selectedDimensions: [AIOrganizationDimension] { AIOrganizationDimension.allCases.filter { dimensions.contains($0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Label(L10n.tr("AI 整理建议", "AI organization suggestions"), systemImage: "sparkles").font(.title2.weight(.semibold))
                    Text(L10n.tr("整理本地标题、简介、平台标签与交接要求。原始设计保持不变。", "Organize local titles, summaries, platform tags, and handoff notes. Source designs stay unchanged."))
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Button(L10n.tr("服务设置", "Service settings")) { settingsPresented = true }
                    .disabled(controller.isBusy || applying || editingResults)
            }
            if editingResults { reviewToolbar }
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        if editingResults { reviewContent }
                        else { inputContent }
                        if controller.isBusy { ProgressView(controller.stage.title) }
                        else if controller.stage == .cancelled { Label(controller.stage.title, systemImage: "stop.circle").foregroundStyle(.secondary) }
                        if let count = appliedCount {
                            Label(L10n.tr("已应用 \(count) 项本地整理修改。", "Applied \(count) local organization changes."), systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        }
                    }.padding(.trailing, 5).id("ai.review.top")
                }
                .onChange(of: reviewItemID) { _, _ in
                    // Filtering changes the viewport only. Edits and selection stay
                    // keyed by suggestion ID, including cards no longer instantiated.
                    withTransaction(Transaction(animation: nil)) { scroll.scrollTo("ai.review.top", anchor: .top) }
                }
                .onChange(of: editingResults) { _, _ in
                    withTransaction(Transaction(animation: nil)) { scroll.scrollTo("ai.review.top", anchor: .top) }
                }
            }
            if let error = localError ?? controller.errorMessage {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            Divider()
            footer
        }
        .padding(24).figmanSheetFrame(width: aiOrganizationSheetWidth(960), preferredHeight: 790)
        .interactiveDismissDisabled(controller.isBusy || applying || (editingResults && appliedCount == nil))
        .onAppear {
            guard !initialized else { return }
            initialized = true
            guidance = initialGuidance
            controller.resetResults()
            let available = Set(items.map(\.id))
            let chosen = initiallySelectedIDs.intersection(available)
            selectedIDs = initiallySelectedIDs.isEmpty && allowDefaultSelection ? Set(items.prefix(1).map(\.id)) : Set(items.filter { chosen.contains($0.id) }.prefix(20).map(\.id))
        }
        .task { await controller.refreshCredentialState() }
        .onChange(of: controller.proposal?.requestID) { _, _ in
            guard editingResults else { return }
            selectedSuggestions = []; editedValues = Dictionary(uniqueKeysWithValues: suggestions.map { ($0.id, $0.after) })
            appliedCount = nil; localError = nil
        }
        .onDisappear { controller.cancel() }
        .sheet(isPresented: $settingsPresented) { AIOrganizationSettingsView(controller: controller) }
        .confirmationDialog(L10n.tr("放弃本次未应用的建议？", "Discard unapplied suggestions?"), isPresented: $discardConfirmation, titleVisibility: .visible) {
            Button(L10n.tr("放弃建议", "Discard suggestions"), role: .destructive) { discardResults() }
            Button(L10n.tr("继续审核", "Continue reviewing"), role: .cancel) { }
        } message: {
            Text(L10n.tr("建议和编辑草稿只保留在当前窗口，离开后不能恢复。尚未应用的内容不会写入项目。", "Suggestions and edits are kept only in this window and cannot be recovered after leaving. Unapplied changes are not written to the project."))
        }
    }

    private var inputContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent(L10n.tr("发送到", "Destination"), value: controller.destination).textSelection(.enabled)
                    LabeledContent(L10n.tr("模型", "Model"), value: controller.settings.model.isEmpty ? L10n.tr("尚未配置", "Not configured") : controller.settings.model)
                    Text(L10n.tr("发送补充整理要求，以及所选条目的来源文字、当前标题、简介、平台标签和本地备注。不发送图片、PDF 原文或项目目录。", "Your organization instructions and selected items' source text, current titles, summaries, platform tags, and local notes are sent. Images, PDF contents, and project folders are excluded."))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Text(L10n.tr("请求可能产生服务提供方的 API 费用。", "Requests may incur your provider's API charges."))
                        .font(.callout).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
            }
            HStack {
                Text(L10n.tr("选择整理内容", "Choose items")).font(.headline)
                Spacer()
                Text(L10n.tr("已选 \(selectedItems.count) / 最多 20 项", "\(selectedItems.count) selected / up to 20")).foregroundStyle(.secondary)
                Button(L10n.tr("清除选择", "Clear")) { selectedIDs = [] }.disabled(controller.isBusy)
            }
            if items.isEmpty {
                Text(L10n.tr("当前范围没有可整理的内容。请先选择分区或需求。", "There are no items in this scope. Select a section or requirement first.")).foregroundStyle(.secondary)
            } else if !allowDefaultSelection && selectedIDs.isEmpty {
                Label(L10n.tr("请重新选择要整理的分区。聊天未绑定分区，尚未选择任何资料。", "Choose the sections to organize. The chat had no linked section, so no material is selected."), systemImage: "hand.point.up.left")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(items, id: \.id) { item in
                        Toggle(isOn: selectionBinding(item.id)) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(displayTitle(item)).font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                                if !item.localTitle.isEmpty && item.localTitle != item.sourceTitle {
                                    Text(L10n.tr("来源：", "Source: ") + item.sourceTitle).font(.callout).foregroundStyle(.secondary)
                                }
                            }
                        }.toggleStyle(.checkbox)
                            .disabled(controller.isBusy || (!selectedIDs.contains(item.id) && selectedIDs.count >= 20))
                    }
                }.padding(2)
            }.frame(maxHeight: 180)
            Text(L10n.tr("整理维度", "What to organize")).font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), alignment: .leading)], alignment: .leading, spacing: 12) {
                ForEach(AIOrganizationDimension.allCases, id: \.rawValue) { dimension in
                    Toggle(dimension.title, isOn: Binding(get: { dimensions.contains(dimension) }, set: { on in
                        if on { dimensions.insert(dimension) } else { dimensions.remove(dimension) }
                    })).toggleStyle(.checkbox).disabled(controller.isBusy)
                }
            }
            VStack(alignment: .leading, spacing: 7) {
                Text(L10n.tr("补充整理要求", "Additional organization instructions")).font(.headline)
                Text(L10n.tr("例如：标题更简短，摘要突出开发范围，保留现有验收要求。这里只影响勾选的整理维度。", "For example: shorten titles, focus summaries on implementation scope, and preserve acceptance requirements. Instructions affect only selected dimensions."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                TextEditor(text: $guidance).font(.body).frame(minHeight: 90, maxHeight: 140)
                    .padding(6).overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))
                    .accessibilityLabel(L10n.tr("补充整理要求", "Additional organization instructions"))
                    .disabled(controller.isBusy)
                Text(L10n.tr("\(guidance.unicodeScalars.count) / 4,000 字符", "\(guidance.unicodeScalars.count) / 4,000 characters"))
                    .font(.caption).foregroundStyle(guidance.unicodeScalars.count > 4000 ? Color.red : Color.secondary)
            }
            DisclosureGroup(L10n.tr("预览将发送的文字", "Preview text to be sent")) {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(selectedItems, id: \.id) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(displayTitle(item)).font(.headline)
                            sourceField(L10n.tr("来源标题", "Source title"), value: item.sourceTitle)
                            sourceField(L10n.tr("本地标题", "Local title"), value: item.localTitle)
                            sourceField(L10n.tr("简介", "Summary"), value: item.summary)
                            sourceField(L10n.tr("平台标签", "Platform tags"), value: item.platformTags.joined(separator: ", "))
                            sourceField(L10n.tr("本地备注", "Local notes"), value: item.notes)
                            sourceField(L10n.tr("来源文字", "Source text"), value: item.sourceText)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.padding(.top, 10)
            }
            Text(L10n.tr("生成只提供建议。下一步可逐项勾选、修改后确认写入；未选中的内容保持原样。", "Generation only proposes changes. Review, edit, and select suggestions before applying them; unselected values stay unchanged."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var reviewToolbar: some View {
        VStack(alignment: .leading, spacing: 7) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    reviewScopePicker
                    Spacer(minLength: 12)
                    reviewSelectionActions
                }
                VStack(alignment: .leading, spacing: 8) {
                    reviewScopePicker
                    HStack { Spacer(minLength: 0); reviewSelectionActions }
                }
            }
            Text(L10n.tr("切换保留草稿与选择；底部统计全部分区。请核对 AI 建议后再应用。", "Switching keeps edits and selections; the footer counts all sections. Verify AI suggestions before applying."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
        }
    }

    @ViewBuilder private var reviewScopePicker: some View {
        if let request = sentRequest, request.items.count > 1 {
            Picker(L10n.tr("审核分区", "Review section"), selection: $reviewItemID) {
                Text(L10n.tr("全部分区", "All sections")).tag("")
                ForEach(request.items, id: \.id) { item in
                    Text(displayTitle(item)).tag(item.id)
                }
            }.pickerStyle(.menu).id("ai.reviewItem.\(L10n.language.rawValue)")
                .frame(minWidth: 180, maxWidth: 420, alignment: .leading)
        } else {
            Text(L10n.tr("对照后选择修改", "Compare and select changes")).font(.headline)
        }
    }

    private var reviewSelectionActions: some View {
        HStack(spacing: 10) {
            Button(reviewItemID.isEmpty ? L10n.tr("选择全部", "Select all") : L10n.tr("选择本分区", "Select this section")) { selectedSuggestions.formUnion(visibleSuggestions.map(\.id)) }
            Button(reviewItemID.isEmpty ? L10n.tr("取消全选", "Clear selection") : L10n.tr("取消本分区选择", "Clear this section")) { selectedSuggestions.subtract(visibleSuggestions.map(\.id)) }
        }.fixedSize().disabled(applying || appliedCount != nil)
    }

    @ViewBuilder private var reviewContent: some View {
        if suggestions.isEmpty { Text(L10n.tr("本次没有可应用的建议。", "There are no suggestions to apply.")) }
        ForEach(sentRequest?.items ?? [], id: \.id) { item in
            if reviewItemID.isEmpty || reviewItemID == item.id {
                let itemSuggestions = suggestions.filter { $0.itemID == item.id }
                if !itemSuggestions.isEmpty {
                    HStack {
                        Text(displayTitle(item)).font(.headline)
                        Spacer()
                        Text(L10n.tr("已选 \(itemSuggestions.filter { selectedSuggestions.contains($0.id) }.count) / \(itemSuggestions.count)", "\(itemSuggestions.filter { selectedSuggestions.contains($0.id) }.count) / \(itemSuggestions.count) selected"))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(itemSuggestions) { suggestion in suggestionCard(suggestion) }
                }
            }
        }
    }

    private func suggestionCard(_ suggestion: AIOrganizationSuggestion) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                Toggle(isOn: Binding(get: { selectedSuggestions.contains(suggestion.id) }, set: { selected in
                    if selected { selectedSuggestions.insert(suggestion.id) } else { selectedSuggestions.remove(suggestion.id) }
                })) {
                    Text(suggestionTitle(suggestion) + " · " + suggestion.dimension.title).font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                }.toggleStyle(.checkbox)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), alignment: .leading)], alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(suggestion.dimension == .title && suggestion.before.isEmpty
                             ? L10n.tr("当前显示 · 沿用 Figma 标题", "Before · Figma title") : L10n.tr("当前", "Before"))
                            .font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                        Text(suggestion.dimension == .title && suggestion.before.isEmpty
                             ? suggestionTitle(suggestion) : displayValue(suggestion.before, dimension: suggestion.dimension))
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        if suggestion.dimension == .title && suggestion.before.isEmpty {
                            Text(L10n.tr("尚未设置本地标题；应用后使用建议标题，Figma 原名保留。", "No local title yet. Applying uses the suggested title and preserves the Figma name."))
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text(L10n.tr("建议 · 可编辑", "After · editable")).font(.callout.weight(.semibold))
                            if let edited = editedValues[suggestion.id], edited != suggestion.after {
                                Text(L10n.tr("已调整", "Edited")).font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                Button(L10n.tr("恢复建议", "Restore suggestion")) { editedValues[suggestion.id] = suggestion.after }
                                    .font(.caption)
                            }
                        }
                        if suggestion.dimension == .platformTags { platformEditor(suggestion) }
                        else {
                            TextField(suggestion.dimension.title,
                                      text: Binding(get: { editedValues[suggestion.id] ?? suggestion.after }, set: { editedValues[suggestion.id] = $0 }), axis: .vertical)
                                .lineLimit(2...8).textFieldStyle(.roundedBorder)
                        }
                        Text(limitHint(suggestion.dimension)).font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                if let error = validationMessage(suggestion) { Text(error).font(.callout).foregroundStyle(.red) }
                DisclosureGroup(L10n.tr("理由与依据 · 待核对", "Reason & evidence · verify before applying")) {
                    VStack(alignment: .leading, spacing: 10) {
                        sourceField(L10n.tr("理由", "Reason"), value: suggestion.reason)
                        sourceField(L10n.tr("依据", "Evidence"), value: suggestion.evidence)
                    }.padding(.top, 8)
                }.font(.callout)
            }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }.disabled(applying || appliedCount != nil)
    }

    private var footer: some View {
        ViewThatFits(in: .horizontal) {
            HStack { closeButton; Spacer(); footerActions }
            VStack(alignment: .trailing, spacing: 12) { footerActions; closeButton }
        }
    }
    private var closeButton: some View {
        Button(L10n.tr("关闭", "Close")) { requestDiscard(close: true) }.keyboardShortcut(.cancelAction).disabled(controller.isBusy || applying)
    }
    @ViewBuilder private var footerActions: some View {
        if controller.canCancel {
            Button(L10n.tr("取消生成", "Cancel generation")) { controller.cancel() }.fixedSize()
        } else if editingResults {
            if appliedCount == nil {
                Button(L10n.tr("重新选择", "Change selection")) {
                    requestDiscard(close: false)
                }.disabled(applying).fixedSize()
                Button(applying ? L10n.tr("正在应用…", "Applying…") : L10n.tr("应用所选 \(selectedSuggestions.count) 项", "Apply \(selectedSuggestions.count) selected"), action: apply)
                    .buttonStyle(FigmanPrimaryButtonStyle()).disabled(applying || selectedSuggestions.isEmpty).fixedSize()
            }
        } else {
            Button(L10n.tr("生成整理建议", "Generate suggestions"), action: generate)
                .buttonStyle(FigmanPrimaryButtonStyle()).fixedSize()
                .disabled(controller.isBusy || !controller.isConfigured || selectedItems.isEmpty || dimensions.isEmpty || guidance.unicodeScalars.count > 4000)
        }
    }

    private func requestDiscard(close: Bool) {
        discardClosesWindow = close
        if editingResults && appliedCount == nil && !suggestions.isEmpty { discardConfirmation = true }
        else { discardResults() }
    }
    private func discardResults() {
        if discardClosesWindow { dismiss() }
        else {
            controller.resetResults(); sentRequest = nil; expectedRequestID = nil; localError = nil
            editedValues = [:]; selectedSuggestions = []; reviewItemID = ""
        }
    }

    private func selectionBinding(_ id: String) -> Binding<Bool> {
        Binding(get: { selectedIDs.contains(id) }, set: { selected in
            if selected { selectedIDs.insert(id) } else { selectedIDs.remove(id) }
        })
    }
    private func displayTitle(_ item: AIOrganizationItem) -> String { item.localTitle.isEmpty ? item.sourceTitle : item.localTitle }
    private func suggestionTitle(_ suggestion: AIOrganizationSuggestion) -> String {
        guard let item = sentRequest?.items.first(where: { $0.id == suggestion.itemID }) else { return suggestion.itemID }
        return displayTitle(item)
    }
    private func editableValue(_ value: String, dimension: AIOrganizationDimension) -> String {
        if dimension == .platformTags, let values = try? JSONDecoder().decode([String].self, from: Data(value.utf8)) {
            return values.map { DevPlatform(rawValue: $0)?.title ?? $0 }.joined(separator: ", ")
        }
        return value
    }
    private func platformEditor(_ suggestion: AIOrganizationSuggestion) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), alignment: .leading)], alignment: .leading, spacing: 10) {
            ForEach(DevPlatform.tagCases) { platform in
                Toggle(platform.title, isOn: Binding(get: {
                    let values = (try? JSONDecoder().decode([String].self, from: Data((editedValues[suggestion.id] ?? suggestion.after).utf8))) ?? []
                    return values.contains(platform.rawValue)
                }, set: { selected in
                    let original = (try? JSONDecoder().decode([String].self, from: Data((editedValues[suggestion.id] ?? suggestion.after).utf8))) ?? []
                    var values = Set(original)
                    if selected { values.insert(platform.rawValue) } else { values.remove(platform.rawValue) }
                    let ordered = DevPlatform.tagCases.map(\.rawValue).filter { values.contains($0) }
                    if let data = try? JSONEncoder().encode(ordered) { editedValues[suggestion.id] = String(decoding: data, as: UTF8.self) }
                })).toggleStyle(.checkbox)
            }
        }.padding(.vertical, 5)
    }
    private func displayValue(_ value: String, dimension: AIOrganizationDimension) -> String {
        let text = editableValue(value, dimension: dimension)
        return text.isEmpty ? L10n.tr("未填写", "Not set") : text
    }
    private func sourceField(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.callout.weight(.semibold)).foregroundStyle(.secondary)
            Text(value.isEmpty ? L10n.tr("未填写", "Not set") : value).font(.callout).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func generate() {
        localError = nil; appliedCount = nil
        let request = AIOrganizationRequest(projectID: projectID, items: selectedItems, dimensions: selectedDimensions, userGuidance: guidance)
        let requestID = UUID().uuidString
        sentRequest = request; expectedRequestID = requestID
        controller.generate(request, requestID: requestID)
    }
    private func limitHint(_ dimension: AIOrganizationDimension) -> String {
        switch dimension {
        case .title: return L10n.tr("单行，最多 160 字符", "One line, up to 160 characters")
        case .summary: return L10n.tr("最多 4,000 字符", "Up to 4,000 characters")
        case .handoffNotes: return L10n.tr("最多 6,000 字符", "Up to 6,000 characters")
        case .platformTags: return L10n.tr("与现有平台筛选标签一致，可多选", "Matches existing platform filters; select any that apply")
        }
    }
    private func reviewDraft() throws -> AIOrganizationReviewDraft {
        guard let request = sentRequest, let proposal = controller.proposal, let expectedRequestID else {
            throw AIOrganizationError.unexpectedSuggestion
        }
        var draft = try AIOrganizationReviewDraft(request: request, proposal: proposal, expectedRequestID: expectedRequestID)
        draft.selectedIDs = selectedSuggestions; draft.editedAfter = editedValues
        return draft
    }
    private func editedSuggestion(_ suggestion: AIOrganizationSuggestion) throws -> AIOrganizationSuggestion {
        guard editingResults, let request = sentRequest else { throw AIOrganizationError.unexpectedSuggestion }
        return try AIOrganizationReviewDraft.editedSuggestion(suggestion, after: editedValues[suggestion.id] ?? suggestion.after, request: request)
    }
    private func validationMessage(_ suggestion: AIOrganizationSuggestion) -> String? {
        do { _ = try editedSuggestion(suggestion); return nil }
        catch { return L10n.tr("此项编辑无效，请检查字数、换行和标签格式。", "This edit is invalid. Check its length, line breaks, and tag format.") }
    }
    private func apply() {
        guard !applying, appliedCount == nil, editingResults else { return }
        localError = nil
        do {
            let draft = try reviewDraft()
            guard !draft.selectedIDs.isEmpty else { return }
            // Validate before starting a task, then validate again at the explicit apply boundary.
            _ = try draft.selectedChanges()
            applying = true
            Task { @MainActor in
                defer { applying = false }
                do {
                    switch try await draft.apply(using: onApply) {
                    case .applied(let count): appliedCount = count
                    case .rejected:
                        localError = L10n.tr("修改尚未写入，可能是原资料已变化或保存失败。你的选择和编辑已保留；请重试，或重新选择后生成。", "Changes were not applied. Source records may have changed, or saving failed. Your selections and edits are kept; retry or choose the scope again to regenerate.")
                    case .nothingSelected: break
                    }
                } catch { localError = invalidEditMessage }
            }
        } catch { localError = invalidEditMessage }
    }
    private var invalidEditMessage: String {
        L10n.tr("有建议内容不符合要求，请检查编辑后的长度和平台标签再试。", "Some edited suggestions are invalid. Check their length and platform tags, then retry.")
    }
}

@MainActor
private func aiOrganizationSheetWidth(_ preferred: CGFloat) -> CGFloat {
    let screenWidth = (NSApp?.keyWindow?.screen ?? NSScreen.main)?.visibleFrame.width ?? preferred + 80
    return min(preferred, max(1, screenWidth - 80))
}
