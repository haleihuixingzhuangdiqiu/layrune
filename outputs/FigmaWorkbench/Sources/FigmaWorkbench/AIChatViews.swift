import AppKit
import SwiftUI
import FigmaWorkbenchCore

struct AIChatWindowView: View {
    @ObservedObject var controller: AIChatController
    @ObservedObject var service: AIOrganizationController
    var currentSection: AIOrganizationItem? = nil
    let onOrganize: (String) -> Void

    @State private var settingsPresented = false
    @State private var contextPreview = false
    @State private var copiedIndex: Int?
    @FocusState private var composerFocused: Bool

    private var selectedContext: AIOrganizationItem? { controller.context.first }
    private var selectedTitle: String {
        guard let item = selectedContext ?? currentSection else { return L10n.tr("主窗口尚未选择分区", "Select a section in the main window first") }
        return item.localTitle.isEmpty ? item.sourceTitle : item.localTitle
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView { header.padding(20) }.frame(maxHeight: 260)
            Divider()
            conversation.frame(minHeight: 100)
            Divider()
            composer.padding(20)
        }
        .frame(minWidth: 540, idealWidth: 800, minHeight: 640, idealHeight: 800)
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $settingsPresented) { AIOrganizationSettingsView(controller: service) }
        .task { await service.refreshCredentialState() }
        .onAppear { composerFocused = true }
        .onDisappear { controller.clear() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack { title; Spacer(minLength: 20); headerActions }
                VStack(alignment: .leading, spacing: 10) { title; headerActions }
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.tr("发送到：", "Send to: ") + service.destination)
                    .font(.callout.weight(.medium)).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Text(L10n.tr("模型：", "Model: ") + (service.settings.model.isEmpty ? L10n.tr("尚未配置", "Not configured") : service.settings.model))
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(L10n.tr("发送当前对话和勾选的文字摘要。API 由服务方计费，具体费用以账单为准。", "Sends this conversation and the selected text summary. Your provider may charge API fees; see its billing for actual costs."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Toggle(isOn: Binding(get: { selectedContext != nil }, set: { include in
                controller.setContext(include ? currentSection : nil)
            })) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.tr("附带当前分区的文字摘要", "Include the current section's text summary")).font(.body.weight(.medium))
                    Text(selectedTitle).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .toggleStyle(.checkbox)
            .disabled(controller.contextLocked || (currentSection == nil && selectedContext == nil))
            if selectedContext != nil {
                DisclosureGroup(L10n.tr("预览本次会话使用的摘要", "Preview this conversation's summary"), isExpanded: $contextPreview) {
                    ScrollView {
                        Text(verbatim: contextText).font(.callout).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                    }.frame(maxHeight: 110)
                }.font(.callout)
            }
            Text(controller.contextLocked
                ? L10n.tr("资料范围固定于本次会话；清空对话后可重新选择。", "This conversation keeps its selected scope. Clear the conversation to choose again.")
                : L10n.tr("默认不带项目资料；只附带你勾选的文字，不自动读取图片、PDF 或代码目录。", "No project data by default. Only the text you select is attached; images, PDFs and code folders are not read automatically."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var title: some View {
        Label(L10n.tr("AI 聊天", "AI chat"), systemImage: "bubble.left.and.bubble.right")
            .font(.title2.weight(.semibold))
    }

    private var headerActions: some View {
        HStack(spacing: 12) {
            Button(L10n.tr("清空对话", "Clear conversation")) { controller.clear(); contextPreview = false; copiedIndex = nil; composerFocused = true }
                .disabled(controller.messages.isEmpty && controller.draft.isEmpty && controller.context.isEmpty && !controller.isSending)
                .keyboardShortcut("k", modifiers: [.command, .shift])
            Button(L10n.tr("服务设置", "Service settings")) { settingsPresented = true }
                .disabled(service.isBusy || controller.isSending)
        }
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    if controller.messages.isEmpty && !controller.isSending { emptyConversation }
                    ForEach(Array(controller.messages.enumerated()), id: \.offset) { index, message in
                        messageRow(message, index: index)
                    }
                    if let pending = controller.pendingContent {
                        messageRow(AIChatMessage(role: .user, content: pending), index: -1)
                        ProgressView(L10n.tr("正在等待 AI 答复…", "Waiting for the AI reply…"))
                            .font(.callout).padding(.leading, 6)
                    }
                    Color.clear.frame(height: 1).id("conversation-bottom")
                }
                .frame(maxWidth: 860, alignment: .leading).frame(maxWidth: .infinity)
                .padding(20)
            }
            .onChange(of: controller.messages.count) { _, _ in proxy.scrollTo("conversation-bottom", anchor: .bottom) }
            .onChange(of: controller.isSending) { _, sending in if sending { proxy.scrollTo("conversation-bottom", anchor: .bottom) } }
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private var emptyConversation: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("讨论设计、需求，或整理你的想法。", "Discuss designs, requirements, or your ideas."))
                .font(.title3.weight(.semibold))
            Text(L10n.tr("可以自由提问。想讨论具体分区时，先勾选上方摘要。答复是建议，不会运行命令、浏览网站或自动修改资料。", "Ask freely. To discuss a section, first select its summary above. Replies are suggestions; chat cannot run commands, browse websites, or edit your material automatically."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(L10n.tr("对话只保留在当前窗口内存中，关闭或清空后移除。已发送内容如何保存由所选服务方决定。", "History stays only in this window's memory and is removed when closed or cleared. Your provider determines how it retains text already sent."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
    }

    private func messageRow(_ message: AIChatMessage, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(message.role == .user ? L10n.tr("你", "You") : "AI", systemImage: message.role == .user ? "person.crop.circle" : "sparkles")
                .font(.callout.weight(.semibold)).foregroundStyle(.secondary)
            Text(verbatim: message.content).font(.system(size: 15)).lineSpacing(4)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if message.role == .assistant {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) { responseActions(message.content, index: index) }
                    VStack(alignment: .leading, spacing: 10) { responseActions(message.content, index: index) }
                }
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(message.role == .user ? Color.accentColor.opacity(0.08) : Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder private func responseActions(_ text: String, index: Int) -> some View {
        Button(copiedIndex == index ? L10n.tr("已复制", "Copied") : L10n.tr("复制答复", "Copy reply")) {
            NSPasteboard.general.clearContents()
            if NSPasteboard.general.setString(text, forType: .string) { copiedIndex = index }
        }
        Button(L10n.tr("带入整理要求…", "Use as organization guidance…")) { onOrganize(text) }
            .disabled(controller.isSending || service.isBusy)
            .help(L10n.tr("进入整理预览，选择维度并复核后才能应用。", "Open organization review. Choose dimensions and review changes before applying."))
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let error = controller.errorMessage {
                Text(error).foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if let notice = controller.notice {
                Text(notice).foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            Text(L10n.tr("你的问题", "Your message")).font(.headline)
            TextEditor(text: $controller.draft)
                .font(.system(size: 15)).focused($composerFocused)
                .frame(minHeight: 72, maxHeight: 110).padding(6)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
                .disabled(controller.isSending)
                .accessibilityLabel(L10n.tr("聊天输入框", "Chat message"))
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center) { composerHint; Spacer(); sendActions }
                VStack(alignment: .leading, spacing: 10) { composerHint; HStack { Spacer(); sendActions } }
            }
        }
    }

    private var composerHint: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(controller.draft.unicodeScalars.count > AIChatValidator.maximumMessageCharacters
                 ? L10n.tr("文字过长，请缩短后发送。", "This message is too long. Shorten it before sending.")
                 : L10n.tr("⌘ Return 发送 · 不要发送密码或密钥", "⌘ Return to send · Do not include passwords or keys"))
                .font(.callout).foregroundStyle(.secondary)
            if let total = controller.usage?.totalTokens {
                Text(L10n.tr("最近一次服务方报告：\(total) tokens", "Last provider-reported usage: \(total) tokens"))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }.fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var sendActions: some View {
        if controller.isSending {
            Button(L10n.tr("取消请求", "Cancel request")) { controller.cancel() }.keyboardShortcut(.cancelAction)
        } else if !service.isConfigured {
            Button(L10n.tr("配置 AI 服务", "Configure AI service")) { settingsPresented = true }
                .buttonStyle(FigmanPrimaryButtonStyle()).disabled(service.isBusy)
        } else {
            Button(L10n.tr("发送", "Send")) { controller.send() }
                .buttonStyle(FigmanPrimaryButtonStyle()).keyboardShortcut(.return, modifiers: .command)
                .disabled(!controller.canSend || service.isBusy)
        }
    }

    private var contextText: String {
        guard let item = selectedContext else { return "" }
        return [L10n.tr("标识：", "ID: ") + item.id,
                L10n.tr("来源标题：", "Source title: ") + item.sourceTitle,
                L10n.tr("本地标题：", "Local title: ") + item.localTitle,
                L10n.tr("摘要：", "Summary: ") + item.summary,
                L10n.tr("平台：", "Platforms: ") + item.platformTags.joined(separator: ", "),
                L10n.tr("备注：", "Notes: ") + item.notes,
                L10n.tr("来源文字（节选）：", "Source text (excerpt): ") + item.sourceText].joined(separator: "\n\n")
    }
}
