import SwiftUI
import FigmaWorkbenchCore

struct AIInstructionsEditor: View {
    let editingDefaults: Bool
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var mainText = ""
    @State private var additional = ""
    @State private var errorMessage: String?
    @State private var originalMain = ""
    @State private var originalAdditional = ""
    @State private var confirmingDiscard = false
    @FocusState private var instructionsFocused: Bool
    private var isDirty: Bool { mainText != originalMain || additional != originalAdditional }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(editingDefaults ? L10n.tr("默认 AI 说明", "Default AI instructions") : L10n.tr("编辑本次 AI 说明", "Edit package instructions")).font(.title2.bold())
                .padding(24)
                .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(editingDefaults ? L10n.tr("模板决定之后导出的开发说明。项目名、分区名和资料路径会自动填入。", "This template is used for future exports. Project, section and package paths fill in automatically.") : L10n.tr("只调整最近这份资料包，保存后复制会带上两部分；不改变默认模板。", "Changes this package only. Both parts are copied together; default templates remain unchanged."))
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(L10n.tr("开发说明", "Development instructions")).font(.headline)
                        TextEditor(text: $mainText).focused($instructionsFocused).font(.system(.body, design: .monospaced))
                            .accessibilityLabel(L10n.tr("开发说明正文", "Development instructions text")).padding(8)
                            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(.secondary.opacity(0.3)))
                            .frame(height: 260)
                        if editingDefaults {
                            Text(L10n.tr("可用变量：{project_name}  {section_name}  {figma_url}  {export_path}  {design_version}", "Variables: {project_name}  {section_name}  {figma_url}  {export_path}  {design_version}"))
                                .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text(L10n.tr("用户补充要求", "Extra requirements")).font(.headline)
                        Text(L10n.tr("例如：验收要覆盖的流程、要运行的测试、完成后合并到哪个分支。此处原样附在复制内容末尾，不会执行命令或自动发送。", "Include acceptance flows, tests or a target branch. This text is appended when copied; editing it does not run commands or send messages."))
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        TextEditor(text: $additional).font(.system(.body, design: .monospaced))
                            .accessibilityLabel(L10n.tr("用户补充要求正文", "Extra requirements text")).padding(8)
                            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(.secondary.opacity(0.3)))
                            .frame(height: 170)
                        if let errorMessage {
                            Text(errorMessage).font(.callout).foregroundStyle(.red)
                                .fixedSize(horizontal: false, vertical: true)
                                .id("save-error")
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: errorMessage) { _, message in
                    if message != nil { proxy.scrollTo("save-error", anchor: .bottom) }
                }
            }
            .frame(minHeight: 0, maxHeight: .infinity)
            Divider()
            HStack {
                if editingDefaults {
                    Button(L10n.tr("恢复默认开发说明", "Restore default instructions")) { mainText = AIInstructionTemplate.defaultTemplate }
                        .help(L10n.tr("只重置开发说明；补充要求保持不变，保存后生效。", "Resets the instructions only. Extra requirements are preserved. Save to apply."))
                }
                Spacer()
                Button(L10n.tr("取消", "Cancel")) { if isDirty { confirmingDiscard = true } else { dismiss() } }.keyboardShortcut(.cancelAction)
                Button(editingDefaults ? L10n.tr("保存默认设置", "Save defaults") : L10n.tr("保存本次说明", "Save instructions")) { save() }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(mainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.isBusy)
            }
            .padding(.horizontal, 24).padding(.vertical, 18)
            .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
        }
        .figmanSheetFrame(width: 900, preferredHeight: 780)
        .interactiveDismissDisabled(isDirty)
        .confirmationDialog(L10n.tr("丢弃未保存的修改？", "Discard unsaved changes?"), isPresented: $confirmingDiscard) {
            Button(L10n.tr("继续编辑", "Keep editing"), role: .cancel) {}
            Button(L10n.tr("丢弃修改", "Discard changes"), role: .destructive) { dismiss() }
        }
        .onAppear {
            mainText = editingDefaults ? model.preferences.aiPromptTemplate : model.lastAIExportMainPrompt
            additional = editingDefaults ? model.preferences.aiAdditionalInstructions : model.lastAIExportAdditional
            originalMain = mainText; originalAdditional = additional; instructionsFocused = true
        }
    }

    private func save() {
        if editingDefaults {
            model.clearError()
            model.preferences.aiPromptTemplate = mainText
            model.preferences.aiAdditionalInstructions = additional
            model.savePreferences()
            if let error = model.errorMessage { errorMessage = error; return }
        } else {
            do { try model.updateAIExportInstructions(main: mainText, additional: additional) }
            catch { errorMessage = error.localizedDescription; return }
        }
        dismiss()
    }
}
