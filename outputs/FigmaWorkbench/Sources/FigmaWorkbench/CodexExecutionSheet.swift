import AppKit
import SwiftUI
import FigmaWorkbenchCore

struct CodexExecutionSheet: View {
    let projectDirectory: URL
    let exportDirectory: URL
    let onAuthorize: () async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var association = CodexProjectAssociation()
    @State private var prompt = ""
    @State private var result = CodexRunSummary()
    @State private var running = false
    @State private var errorMessage: String?
    @State private var task: Task<Void, Never>?
    @State private var runner = CodexExecutionRunner()
    private var store: CodexAssociationStore { .init(directory: projectDirectory) }
    private var canComplete: Bool { !association.lastPrompt.isEmpty && prompt.isEmpty && !running }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label(L10n.tr("交给 Codex 执行", "Run with Codex"), systemImage: "terminal").font(.title2.weight(.semibold))
            Text(L10n.tr("在所选本地项目中新建 Codex 聊天并执行，包含这次导出的设计、全部 PRD、PDF 和你的补充要求。", "Create a new Codex conversation in the selected local project and execute it with the exported design, all PRDs, PDFs and your instructions."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.tr("Codex 项目", "Codex project")).font(.headline)
                    Text(association.workspacePath.isEmpty ? L10n.tr("尚未关联", "Not linked") : association.workspacePath)
                        .font(.system(.body, design: .monospaced)).lineLimit(3).textSelection(.enabled)
                }
                Spacer()
                Button(L10n.tr("选择 / 修改…", "Choose / Change…"), action: chooseProject).disabled(running)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.tr("本次补充要求", "Additional instructions")).font(.headline)
                TextField(L10n.tr("验收、开发流程、目标分支等", "Acceptance checks, workflow, target branch…"), text: $prompt, axis: .vertical)
                    .lineLimit(4...8).textFieldStyle(.roundedBorder).disabled(running)
                    .onKeyPress(.tab) {
                        guard canComplete else { return .ignored }
                        prompt = association.lastPrompt; return .handled
                    }
                if !association.lastPrompt.isEmpty {
                    HStack(alignment: .top) {
                        Text(L10n.tr("上次：", "Last time: ") + association.lastPrompt).lineLimit(3).foregroundStyle(.secondary)
                        Spacer()
                        Button(L10n.tr("填入 · Tab", "Use · Tab")) { prompt = association.lastPrompt }
                            .disabled(running)
                    }.font(.callout)
                }
            }
            Text(L10n.tr("Tab 仅填入上次要求，不会执行。使用 Codex 现有登录与模型配置，权限限于所选工作区；聊天保存在本机 Codex。桌面客户端是否展示 CLI 聊天由 Codex 版本决定。", "Tab only fills the previous prompt; it never runs it. Uses your existing Codex sign-in and model with workspace permissions. The conversation is saved locally by Codex; desktop visibility depends on your Codex version."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if running {
                ProgressView(result.started ? L10n.tr("Codex 正在执行…", "Codex is running…") : L10n.tr("正在创建 Codex 聊天…", "Creating Codex conversation…"))
            }
            if let thread = result.threadID {
                Text(L10n.tr("聊天：", "Conversation: ") + thread).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
            }
            if !result.finalMessage.isEmpty {
                ScrollView { Text(result.finalMessage).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 160)
            }
            if result.succeeded { Label(L10n.tr("Codex 已完成本次执行", "Codex completed this run"), systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
            if let errorMessage { Text(errorMessage).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            Divider()
            HStack {
                Button(L10n.tr("查看资料包", "Show bundle")) { NSWorkspace.shared.activateFileViewerSelecting([exportDirectory]) }
                Spacer()
                if running {
                    Button(L10n.tr("停止执行", "Stop run")) { task?.cancel(); runner.cancel() }
                } else {
                    Button(L10n.tr("关闭", "Close")) { dismiss() }.keyboardShortcut(.cancelAction)
                    // Deliberately no default/Return shortcut: completion keys cannot trigger execution.
                    Button(L10n.tr("新建聊天并执行", "Create conversation and run"), action: launch)
                        .buttonStyle(FigmanPrimaryButtonStyle()).disabled(association.workspacePath.isEmpty)
                }
            }
        }
        .padding(24).figmanSheetFrame(width: 720, preferredHeight: 720)
        .interactiveDismissDisabled(running)
        .onAppear { do { association = try store.load() } catch { errorMessage = error.localizedDescription } }
    }

    private func chooseProject() {
        let panel = NSOpenPanel(); panel.title = L10n.tr("关联 Codex 本地项目", "Link a local Codex project")
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        association.workspacePath = url.path
        do { try store.save(association); errorMessage = nil } catch { errorMessage = error.localizedDescription }
    }
    private func launch() {
        guard !running else { return }
        running = true; errorMessage = nil; result = .init()
        task = Task { @MainActor in
            defer { running = false; task = nil }
            guard await onAuthorize() else { return }
            do {
                let plan = try CodexExecutionPlan(workspace: URL(fileURLWithPath: association.workspacePath, isDirectory: true), exportDirectory: exportDirectory, additionalPrompt: prompt)
                association.lastPrompt = prompt; try store.save(association)
                let completed = try await runner.run(plan) { update in
                    Task { @MainActor in
                        result = update
                        if let id = update.threadID, association.lastThreadID != id {
                            association.lastThreadID = id; try? store.save(association)
                        }
                    }
                }
                result = completed
                if let id = completed.threadID { association.lastThreadID = id; try store.save(association) }
                if !completed.succeeded {
                    errorMessage = Task.isCancelled
                        ? L10n.tr("执行已停止；已创建的聊天和项目改动保留。", "Execution stopped. The conversation and any project changes are preserved.")
                        : (completed.failureReason ?? .unknown).title
                }
            } catch { errorMessage = error.localizedDescription }
        }
    }
}
