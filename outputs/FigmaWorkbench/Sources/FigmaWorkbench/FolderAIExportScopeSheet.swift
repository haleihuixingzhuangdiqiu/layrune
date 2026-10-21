import SwiftUI
import FigmaWorkbenchCore

/// Immutable, memory-only review. Execution uses these snapshots and this plan;
/// changes while reviewing or authorizing require a fresh review.
struct FolderAIExportReview: Identifiable, Sendable {
    let id = UUID()
    let projectID: String
    let generation: UUID
    let revision: UUID
    let folder: SectionFolder
    let snapshots: [String: FileSnapshot]
}

enum FolderAIExportReviewError: LocalizedError {
    case stale
    var errorDescription: String? {
        L10n.tr("资料或文件夹已变化，请重新预览导出范围。", "The data or folder changed. Review the export scope again.")
    }
}

struct FolderAIExportScopeSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let review: FolderAIExportReview
    @State private var scope: AIExportScope?
    @State private var error: String?
    @FocusState private var cancelFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.tr("预览 AI 导出范围", "Review AI export scope")).font(.title2.bold())
            Text(review.folder.title).font(.headline).textSelection(.enabled)
            Text(L10n.tr("包含保存的文件夹成员及其所有后代 Section，不受搜索、状态或浏览筛选影响。关联 PRD 与需求按此范围合并。不会调用 AI 模型。",
                         "Includes saved folder members and all descendant sections, regardless of search, status or browsing filters. Linked PRDs and requirements are combined for this scope. No AI model is called."))
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            if let scope {
                Text(L10n.tr("包含 \(scope.sections.count) 个 Section · \(scope.roots.count) 个入口子树 · \(scope.missingSectionIDs.count) 个未加载成员",
                             "Includes \(scope.sections.count) sections · \(scope.roots.count) root subtrees · \(scope.missingSectionIDs.count) unloaded members"))
                    .font(.callout.weight(.semibold))
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(scope.sections, id: \.id) { section in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(section.module.path).font(.callout)
                                Text(section.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                            }
                        }
                        ForEach(scope.missingSectionIDs, id: \.self) { id in
                            Label(L10n.tr("未加载成员（不含设计）：\(id)", "Unloaded member (design omitted): \(id)"), systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                        }
                        ForEach(scope.incompleteFileKeys, id: \.self) { key in
                            Text(L10n.tr("来源范围读取不完整：\(key)", "Source scope is incomplete: \(key)")).foregroundStyle(.orange)
                        }
                        ForEach(scope.missingNodeIDsByFile.keys.sorted(), id: \.self) { key in
                            Text(L10n.tr("缺失后代节点：", "Missing descendant nodes: ") + key + " · " + (scope.missingNodeIDsByFile[key] ?? []).joined(separator: ", "))
                                .foregroundStyle(.orange)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
                }.frame(minHeight: 100, maxHeight: .infinity)
                Text(L10n.tr("未加载成员不会自动下载；其已保存的 PRD / 需求关联仍纳入。缺失成员或节点意味着导出不完整。",
                             "Unloaded members are not downloaded; their saved PRD / requirement links are still included. Missing members or nodes mean this export is incomplete."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if error == nil {
                ProgressView(L10n.tr("正在后台整理范围…", "Planning scope in the background…"))
            }
            if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button(L10n.tr("取消", "Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction).focusable().focused($cancelFocused)
                Spacer()
                Button(L10n.tr("开始导出", "Start export")) {
                    guard let scope else { return }
                    if !model.confirmFolderAIExport(review, scope: scope) {
                        error = L10n.tr("资料或文件夹已变化，请关闭后重新预览。", "The data or folder changed. Close and review the scope again.")
                    }
                }.buttonStyle(FigmanPrimaryButtonStyle())
                    .disabled(scope?.roots.isEmpty != false || model.isBusy || model.authorizingFeature || !model.folderAIExportReviewIsCurrent(review))
            }
            if !model.folderAIExportReviewIsCurrent(review) {
                Text(L10n.tr("范围已过期，请关闭后重新预览。", "This scope is stale. Close and review again.")).foregroundStyle(.orange)
            }
        }.padding(26).figmanSheetFrame(width: 660, preferredHeight: 620)
            .defaultFocus($cancelFocused, true, priority: .userInitiated)
            .task {
                do { scope = try await model.planFolderAIExport(review) }
                catch is CancellationError {} // Closing a review never starts an export.
                catch { self.error = error.localizedDescription }
            }
    }
}
