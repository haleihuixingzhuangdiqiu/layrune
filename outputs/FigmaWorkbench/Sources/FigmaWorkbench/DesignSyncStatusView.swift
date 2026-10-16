import SwiftUI
import FigmaWorkbenchCore

/// A persistent place to answer “do I need to sync?” even after an alert is dismissed.
struct DesignSyncStatusButton: View {
    @EnvironmentObject var model: AppModel
    @State private var presented = false
    var body: some View {
        Button { presented.toggle() } label: {
            Label(model.designSyncPresentation.title, systemImage: model.designSyncPresentation.symbol)
                .lineLimit(2).multilineTextAlignment(.leading)
        }
        .buttonStyle(.borderless).foregroundStyle(model.designSyncPresentation.needsAttention ? Color.orange : Color.primary)
        .accessibilityLabel(L10n.tr("同步状态：", "Sync status: ") + model.designSyncPresentation.title)
        .help(L10n.tr("查看同步方式、最近检查与完整同步时间", "See sync mode and last check and complete sync times"))
        .popover(isPresented: $presented, arrowEdge: .top) { DesignSyncStatusDetails() }
    }
}

struct DesignSyncStatusDetails: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var model: AppModel
    private var status: DesignSyncPresentation { model.designSyncPresentation }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(status.title, systemImage: status.symbol).font(.headline)
            Text(status.detail).font(.callout).fixedSize(horizontal: false, vertical: true)
            Divider()
            Text(model.currentProjectName).font(.callout.weight(.semibold))
            Label(model.requestSettings.backgroundMode.clearTitle, systemImage: "clock").font(.callout.weight(.medium))
            Text(model.requestSettings.backgroundMode.userExplanation).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 7) {
                timeRow(L10n.tr("最近版本检查", "Last version check"), date: model.syncStatusRecord.lastCheckedAt)
                timeRow(L10n.tr("最近完整同步", "Last complete sync"), date: model.syncStatusRecord.lastSyncedAt)
                if model.requestSettings.backgroundMode != .manual {
                    if model.hasCredential {
                        timeRow(L10n.tr("下次自动尝试", "Next automatic attempt"), date: model.nextAutomaticSyncAt)
                    } else {
                        GridRow { Text(L10n.tr("自动任务", "Automatic task")); Text(L10n.tr("等待 Figma 授权", "Waiting for Figma access")) }
                    }
                }
            }.font(.system(size: 12)).foregroundStyle(.secondary)
            Text(L10n.tr("仅当前项目的已加载范围；应用运行且授权有效时执行，忙碌或网络异常时可能延后。完整同步指设计内容，预览图片按需加载。", "Applies only to the current project's loaded scope while the app runs with valid access. Busy periods or network issues may delay it. Complete sync covers design content; preview images load on demand."))
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                if status.action != .none {
                    Button(status.actionTitle) { dismiss(); model.performSyncPresentationAction() }.buttonStyle(FigmanPrimaryButtonStyle()).disabled(model.isBusy)
                }
                Button(L10n.tr("同步设置…", "Sync settings…")) { dismiss(); model.settingsPresented = true }
            }
        }.padding(20).frame(width: 410)
    }
    private func timeRow(_ label: String, date: Date?) -> some View {
        GridRow {
            Text(label)
            Text(date.map { L10n.date($0, time: .standard) } ?? L10n.tr("暂无记录", "No record"))
        }
    }
}
