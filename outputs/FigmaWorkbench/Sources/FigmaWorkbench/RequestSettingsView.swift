import SwiftUI
import FigmaWorkbenchCore

/// Project-local choices are recommendations, never evidence of an actual Figma entitlement.
struct RequestSettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var advanced = false

    private var recommended: FigmaRequestSettings {
        .recommended(seat: model.requestSettings.seat, plan: model.requestSettings.plan)
    }

    var body: some View {
        Section(L10n.tr("Figma 请求方案 · \(model.currentProjectName)", "Figma requests · \(model.currentProjectName)")) {
            Picker(L10n.tr("你在来源团队中的 Figma 席位", "Your seat in the source team"), selection: Binding(
                get: { model.requestSettings.seat },
                set: { model.requestSettings = .recommended(seat: $0, plan: model.requestSettings.plan) }
            )) {
                ForEach(FigmaSeatChoice.allCases) { Text($0.title).tag($0) }
            }.id("requests.seat.\(L10n.language.rawValue)")
            Picker(L10n.tr("设计文件所属方案", "File owner's plan"), selection: Binding(
                get: { model.requestSettings.plan },
                set: { model.requestSettings = .recommended(seat: model.requestSettings.seat, plan: $0) }
            )) {
                ForEach(FigmaResourcePlan.allCases) { Text($0.title).tag($0) }
            }.id("requests.plan.\(L10n.language.rawValue)")
            Text(L10n.tr("请选择实际席位，而非职业身份。方案看文件所属团队，其他团队的付费席位不能通用。此配置仅用于当前 Layrune 项目；多团队来源请按限制最严格的来源配置。不确定时选「不确定席位 / 不确定所属方案」。更改席位或方案会应用推荐值。", "Choose your actual Figma seat and the file owner's plan. Paid seats in other teams do not apply. For mixed sources, use the strictest limit. Choose Unknown when unsure. Changing either selection applies recommended settings for this project."))
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(recommended.recommendationName, systemImage: "sparkles").font(.callout.weight(.semibold))
                    Spacer()
                    Text(model.requestSettings.isRecommended ? L10n.tr("使用推荐值", "Recommended") : L10n.tr("已自定义", "Custom")).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Text(recommended.summary).font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
                Text(recommended.limitExplanation).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button(L10n.tr("一键恢复推荐值", "Restore recommended")) { model.restoreRecommendedRequests() }
                    .disabled(model.requestSettings.isRecommended)
            }.padding(.vertical, 5)
            Picker(L10n.tr("下载并发", "Download concurrency"), selection: $model.requestSettings.concurrency) {
                ForEach(1...8, id: \.self) { Text(L10n.tr("\($0) 路", "\($0) tasks")).tag($0) }
            }.id("requests.concurrency.\(L10n.language.rawValue)")
            Picker(L10n.tr("应用运行期间", "While the app runs"), selection: $model.requestSettings.backgroundMode) {
                ForEach(FigmaBackgroundMode.allCases) { Text($0.clearTitle).tag($0) }
            }.id("requests.backgroundMode.\(L10n.language.rawValue)")
            Text(model.requestSettings.backgroundMode.userExplanation).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Stepper(L10n.tr("检查 / 同步间隔：\(model.requestSettings.syncIntervalMinutes) 分钟", "Check / sync every \(model.requestSettings.syncIntervalMinutes) minutes"),
                    value: $model.requestSettings.syncIntervalMinutes, in: 5...1440, step: 5)
                .disabled(model.requestSettings.backgroundMode == .manual)
            Toggle(L10n.tr("浏览时自动加载尚未缓存的预览", "Automatically load uncached previews"), isOn: $model.requestSettings.automaticPreviews)
            Text(L10n.tr("关闭后优先显示本机缓存，打开预览后可手动加载。检查更新只读取版本信息；自动同步会进一步读取变化的设计内容。手动导入、同步和导出仍由你发起。", "When off, cached previews remain available and others load manually. Update checks read versions only; automatic sync also loads changed designs."))
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            DisclosureGroup(L10n.tr("高级请求参数 · 可独立自定义", "Advanced request settings"), isExpanded: $advanced) {
                intervalRow(L10n.tr("设计内容 / 图片渲染（Tier 1）", "Design content / rendering (Tier 1)"), value: $model.requestSettings.tier1Interval)
                intervalRow(L10n.tr("项目目录（Tier 2）", "Project directory (Tier 2)"), value: $model.requestSettings.tier2Interval)
                intervalRow(L10n.tr("版本检查 / 身份（Tier 3）", "Versions / identity (Tier 3)"), value: $model.requestSettings.tier3Interval)
                Stepper(L10n.tr("每批图片节点：\(model.requestSettings.previewBatchSize)", "Image nodes per batch: \(model.requestSettings.previewBatchSize)"),
                        value: $model.requestSettings.previewBatchSize, in: 1...100)
                Text(L10n.tr("间隔是同类 API 两次请求启动之间的最短秒数，越长越节省请求频率。并发用于传输，不会增加官方额度；一批合并更多图片可减少渲染请求。自定义不会绕过权限或 429 冷却。", "Intervals are minimum seconds between API requests of the same tier. Concurrency speeds up transfers without increasing quota. Batching reduces rendering requests. Permissions and 429 cooldowns always apply."))
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Link(L10n.tr("查看 Figma 官方限流规则", "Official Figma rate limits"), destination: URL(string: "https://developers.figma.com/docs/rest-api/rate-limits/")!)
            if let diagnostic = model.requestDiagnostics {
                let count = diagnostic.counts.values.reduce(0) { $0 + $1.started }
                Text(L10n.tr("本机累计 API 请求 \(count) 次（不是本月用量或剩余额度）；PAT 的额度还可能与其他工具共享。", "\(count) API calls recorded locally, not monthly usage or remaining quota. PAT limits may be shared with other tools."))
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let limit = diagnostic.lastRateLimit {
                    Text(L10n.tr("最近一次服务端限流：方案 \(limit.planTier?.rawValue ?? "未知") · 席位组 \(limit.rateLimitType?.rawValue ?? "未知") · \(L10n.date(limit.timestamp))。仅代表当次请求，未自动认定当前项目权限。", "Last server limit: plan \(limit.planTier?.rawValue ?? "Unknown") · seat group \(limit.rateLimitType?.rawValue ?? "Unknown") · \(L10n.date(limit.timestamp)). This response does not establish current project permissions."))
                        .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let cooldown = diagnostic.cooldown, cooldown.retryAt > Date() {
                    Label(L10n.tr("请求暂停至 \(L10n.date(cooldown.retryAt, time: .standard))，更换方案也会保留此等待。", "Requests paused until \(L10n.date(cooldown.retryAt, time: .standard)). Changing the profile does not bypass this cooldown."), systemImage: "clock.badge.exclamationmark")
                        .font(.system(size: 12)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .disabled(model.isBusy)
        .onChange(of: model.requestSettings) { _, _ in model.saveRequestSettings() }
        .task { await model.refreshRequestDiagnostics() }
    }

    private func intervalRow(_ title: String, value: Binding<Double>) -> some View {
        HStack {
            Text(title).font(.system(size: 14))
            Spacer(minLength: 8)
            TextField(L10n.tr("秒", "sec"), value: value, format: .number.precision(.fractionLength(0...2)))
                .multilineTextAlignment(.trailing).frame(width: 70).accessibilityLabel(title + L10n.tr("请求间隔秒", "request interval in seconds"))
            Text(L10n.tr("秒", "sec")).foregroundStyle(.secondary)
            Stepper(L10n.tr("请求间隔", "Request interval"), value: value, in: 0.1...3600, step: 0.5).labelsHidden()
        }
    }
}
