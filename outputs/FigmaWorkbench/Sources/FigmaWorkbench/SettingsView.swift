import AppKit
import SwiftUI
import FigmaWorkbenchCore

struct FigmanSettingsView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var platform: PlatformController
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    @State private var cacheAge: PreviewCacheAge = .olderThan30Days
    @State private var confirmCache = false
    @State private var editAIInstructions = false
    @State private var configureAI = false
    @State private var documentBrand: DocumentServiceBrand?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L10n.tr("设置", "Settings")).font(.title2.bold())
                Spacer()
                Button(L10n.tr("完成", "Done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(22)
                .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
            Divider()
            Form {
                Section(L10n.tr("外观与操作", "Appearance & behavior")) {
                    Picker("Language / 语言", selection: $model.language) {
                        ForEach(FigmanLanguage.allCases) { Text($0.title).tag($0) }
                    }.id("settings.language.\(L10n.language.rawValue)")
                    Picker(L10n.tr("外观", "Appearance"), selection: $model.preferences.appearance) {
                        ForEach(FigmanAppearance.allCases) { Text($0.title).tag($0) }
                    }.id("settings.appearance.\(L10n.language.rawValue)")
                    Toggle(L10n.tr("AI 资料导出后自动复制文件夹", "Copy folder after AI export"), isOn: $model.preferences.autoCopyExportFolder)
                    Text(L10n.tr("复制的是文件夹，可粘贴到 Finder 或支持文件附件的应用。关闭后仍可手动复制文件夹、复制 AI 说明。", "Paste the folder into Finder or an app that accepts files. You can always copy the folder or instructions manually."))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    Toggle(L10n.tr("设计更新时突出提醒", "Highlight design updates"), isOn: $model.preferences.strongDesignAlerts)
                    Text(L10n.tr("待复核横幅与数量保留到确认；订阅通知遵循合并、冷却与免打扰设置。", "Updates remain visible in the review banner until acknowledged. Subscription notifications follow your merge, cooldown and Do Not Disturb settings."))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                RequestSettingsView()
                Section(L10n.tr("帮助", "Help")) {
                    Button(L10n.tr("打开使用教程…", "Open user guide…")) {
                        dismiss()
                        openWindow(id: "tutorial")
                    }
                    Text(L10n.tr("独立窗口，方便边看边操作；也可从菜单栏「帮助」打开。", "A separate window for learning while you work. Also available from the Help menu."))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Section(L10n.tr("账户与反馈", "Account & feedback")) {
                    LabeledContent(L10n.tr("Layrune 账户", "Layrune account"), value: platform.statusTitle)
                    Button(L10n.tr("管理试用、权益与反馈…", "Manage trial, access & feedback…")) {
                        dismiss()
                        openWindow(id: "account")
                    }
                    Text(L10n.tr("仅在使用需要权益的功能时校验。已有资料与进度可继续浏览。", "Access is checked when you use a protected feature. Existing materials and progress remain available."))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Section(L10n.tr("AI 服务 · 自己的 API Key", "AI service · Your API key")) {
                    Text(L10n.tr("配置服务地址、模型与密钥，用于 AI 整理和聊天。每次发送前可确认资料范围；密钥只保存到本机钥匙串。", "Configure a service, model and key for organization and chat. Review the scope before sending; keys stay in local Keychain."))
                        .font(.callout).foregroundStyle(.secondary)
                    Button(L10n.tr("配置 AI 服务…", "Configure AI service…")) { configureAI = true }
                }
                Section(L10n.tr("AI 说明", "AI instructions")) {
                    Text(L10n.tr("默认开发说明与用户补充要求分开保存，复制时会一起带上。可写验收流程、测试命令、目标分支等。", "Save default instructions and extra requirements separately; both are copied together. Include acceptance steps, tests and target branches."))
                        .font(.callout).foregroundStyle(.secondary)
                    Button(L10n.tr("编辑默认 AI 说明与补充要求…", "Edit default instructions & extra requirements…")) { editAIInstructions = true }
                    Text(L10n.tr("修改后用于之后的导出。已有资料包可从分区详情的「编辑 AI 说明」单独调整。", "Applies to future exports. Edit existing packages from their section detail."))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Section(L10n.tr("目录", "Directories")) {
                    directoryRow(L10n.tr("AI 资料", "AI packages"), url: model.aiExportDirectory, kind: false)
                    directoryRow(L10n.tr("单张截图", "Individual screenshots"), url: model.screenshotDirectory, kind: true)
                    directoryRow(L10n.tr("当前项目数据", "Current project data"), url: model.projectDirectory, kind: nil)
                    directoryRow(L10n.tr("项目备份", "Project backups"), url: model.dataRootDirectory.appendingPathComponent("backups"), kind: nil)
                    Text(L10n.tr("修改导出目录只影响以后的导出，不移动已有文件。数据和预览按项目隔离保存在本机。", "Directory changes apply to future exports. Existing files stay in place; project data and previews remain separate."))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Section(L10n.tr("PRD · 飞书与 Lark", "PRD · Feishu & Lark")) {
                    Toggle(L10n.tr("添加文档链接时自动生成 PDF", "Generate PDFs automatically for document links"), isOn: $model.preferences.automaticPRDPDF)
                        .disabled(model.feishuBusy)
                    Text(L10n.tr("默认关闭。添加飞书 / Lark 链接会提示连接；开启后，新链接及 AI 导出会补齐缺失的 PDF。", "Off by default. Feishu / Lark links prompt a connection. When enabled, new links and AI exports generate missing PDFs."))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    ForEach(DocumentServiceBrand.allCases) { brand in
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(brand.title).font(.system(size: 14, weight: .semibold))
                                Text(model.documentStatuses[brand]?.detail ?? L10n.tr("尚未检查连接", "Connection not checked"))
                                    .font(.system(size: 12)).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 12)
                            Button(L10n.tr("检查", "Check")) { Task { await model.checkFeishuConnection(brand: brand) } }.disabled(model.feishuBusy)
                            Button(L10n.tr("连接 \(brand.title)", "Connect \(brand.title)")) { documentBrand = brand }.disabled(model.feishuBusy)
                        }
                    }
                    Text(L10n.tr("需要官方 lark-cli。两种平台分别连接；授权窗口提供浏览器链接和二维码。", "Requires the official lark-cli. Connect each platform separately using the browser link or QR code."))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Section(L10n.tr("清理预览缓存 · \(model.currentProjectName)", "Clear preview cache · \(model.currentProjectName)")) {
                    Picker(L10n.tr("清理范围", "Cache age"), selection: $cacheAge) {
                        ForEach(PreviewCacheAge.allCases) { Text($0.title).tag($0) }
                    }.id("settings.cacheAge.\(L10n.language.rawValue)")
                    if let summary = model.previewCacheSummary(age: cacheAge) {
                        Text(L10n.tr("匹配 \(summary.count) 个文件 · \(ByteCountFormatter.string(fromByteCount: summary.bytes, countStyle: .file))", "\(summary.count) matching files · \(ByteCountFormatter.string(fromByteCount: summary.bytes, countStyle: .file))"))
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                        Button(L10n.tr("清理这些缓存…", "Clear matching cache…")) { confirmCache = true }.disabled(model.isBusy || summary.count == 0)
                    }
                    Text(L10n.tr("按图片缓存的文件修改时间筛选；仅处理当前项目预览。先移到项目备份，保留设计、开发进度、PRD、截图和 AI 导出。备份仍占用磁盘空间。", "Filters the current project's previews by file modification time. Files move to a backup; designs, progress, PRDs and exports are preserved. Backups still use disk space."))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }.formStyle(.grouped)
                .frame(minHeight: 0, maxHeight: .infinity)
        }
        .figmanSheetFrame(width: 820, preferredHeight: 760)
        .font(.system(size: 14))
        .preferredColorScheme(model.preferences.appearance.colorScheme)
        .sheet(item: $documentBrand) { DocumentConnectionView(brand: $0, startImmediately: true) }
        .sheet(isPresented: $configureAI) { AIOrganizationSettingsView(controller: model.aiOrganization) }
        .sheet(isPresented: $editAIInstructions) { AIInstructionsEditor(editingDefaults: true) }
        .onChange(of: model.preferences.appearance) { _, _ in model.savePreferences() }
        .onChange(of: model.preferences.autoCopyExportFolder) { _, _ in model.savePreferences() }
        .onChange(of: model.preferences.strongDesignAlerts) { _, _ in model.savePreferences() }
        .onChange(of: model.preferences.automaticPRDPDF) { _, enabled in
            model.savePreferences()
        }
        .confirmationDialog(L10n.tr("清理当前项目的\(cacheAge.title)？", "Clear \(cacheAge.title) in this project?"), isPresented: $confirmCache) {
            Button(L10n.tr("备份并清理", "Back up & clear")) { Task { _ = await model.clearPreviewCache(id: model.selectedProjectID, age: cacheAge) } }
            Button(L10n.tr("取消", "Cancel"), role: .cancel) {}
        } message: { Text(L10n.tr("只清理匹配的预览缓存，其他资料与进度保留。", "Only matching preview files are cleared. Other materials and progress are preserved.")) }
    }

    private func directoryRow(_ title: String, url: URL, kind: Bool?) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                Text(url.path).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
            }
            Spacer()
            Button(L10n.tr("打开", "Open")) { model.openDirectory(url) }
            if let screenshots = kind {
                Button(L10n.tr("更改…", "Change…")) { model.chooseExportDirectory(screenshots: screenshots) }.disabled(model.isBusy)
                Button(L10n.tr("默认", "Default")) {
                    if screenshots { model.preferences.screenshotDirectory = nil } else { model.preferences.aiExportDirectory = nil }
                    model.savePreferences()
                }.disabled(model.isBusy)
            }
        }
    }
}
