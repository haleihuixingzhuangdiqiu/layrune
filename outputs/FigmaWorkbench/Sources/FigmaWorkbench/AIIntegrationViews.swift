import SwiftUI
import FigmaWorkbenchCore

struct AIOrganizationSession: Identifiable {
    let id = UUID()
    let projectID: String
    let items: [AIOrganizationItem]
    let guidance: String
    var requireExplicitSelection = false
    var initiallySelectedIDs: Set<String> = []
}

struct AIOrganizationReviewHost: View {
    @EnvironmentObject var model: AppModel
    let session: AIOrganizationSession
    @StateObject private var controller = AIOrganizationController()
    var body: some View {
        AIOrganizationSheet(controller: controller, projectID: session.projectID, items: session.items,
                            initiallySelectedIDs: session.initiallySelectedIDs,
                            initialGuidance: session.guidance, allowDefaultSelection: !session.requireExplicitSelection) { changes in
            await model.applyOrganization(changes, projectID: session.projectID, baseline: session.items)
        }
    }
}

struct AIChatHost: View {
    @EnvironmentObject var model: AppModel
    var body: some View { AIChatProjectHost(model: model, controller: model.aiChat) }
}

private struct AIChatProjectHost: View {
    @ObservedObject var model: AppModel
    @ObservedObject var controller: AIChatController
    @State private var session: AIOrganizationSession?
    @State private var conversationProjectID: String?
    @State private var scopeError: String?
    var body: some View {
        AIChatWindowView(controller: controller, service: model.aiOrganization, currentSection: model.aiChatSection) { guidance in
            do {
                let sections = model.allModules.filter { $0.type == "SECTION" }
                let scope = try AIChatOrganizationScope.resolve(conversationProjectID: conversationProjectID,
                    currentProjectID: model.selectedProjectID, contextItemIDs: controller.context.map(\.id),
                    availableItemIDs: sections.map(\.id))
                switch scope {
                case .items(let ids):
                    let lookup = Dictionary(uniqueKeysWithValues: sections.map { ($0.id, $0) })
                    let modules = ids.compactMap { lookup[$0] }
                    session = AIOrganizationSession(projectID: model.selectedProjectID, items: model.organizationItems(for: modules), guidance: guidance)
                case .requiresSelection:
                    session = AIOrganizationSession(projectID: model.selectedProjectID, items: model.organizationItems(for: Array(model.modules.prefix(20))), guidance: guidance, requireExplicitSelection: true)
                }
            } catch let error as AIChatOrganizationScope.ScopeError {
                switch error {
                case .differentProject:
                    scopeError = L10n.tr("此答复属于之前的项目。请先切回该项目，或清空对话后重新选择资料。", "This reply belongs to the previous project. Switch back, or clear the conversation and select material again.")
                case .unavailableItems:
                    scopeError = L10n.tr("聊天引用的分区已不在当前加载范围，请恢复范围后重试。", "The conversation's section is no longer loaded. Restore that scope and retry.")
                default:
                    scopeError = L10n.tr("无法确认此对话的项目与分区，请清空对话后重新选择资料。", "The conversation's project or section cannot be verified. Clear the conversation and select material again.")
                }
            } catch { scopeError = L10n.tr("无法打开整理预览，请重新选择范围。", "Cannot open the review. Select the scope again.") }
        }
        .sheet(item: $session) { AIOrganizationReviewHost(session: $0) }
        .onAppear { if controller.messages.isEmpty && controller.context.isEmpty { conversationProjectID = model.selectedProjectID } }
        .onChange(of: controller.context) { _, _ in
            if controller.messages.isEmpty && !controller.isSending { conversationProjectID = model.selectedProjectID }
        }
        .onChange(of: controller.messages.count) { _, count in
            if count == 0 && controller.context.isEmpty { conversationProjectID = model.selectedProjectID }
        }
        .onChange(of: controller.isSending) { _, sending in
            if sending && controller.messages.isEmpty && controller.context.isEmpty { conversationProjectID = model.selectedProjectID }
        }
        .onChange(of: model.selectedProjectID) { _, id in
            session = nil
            if controller.messages.isEmpty && controller.context.isEmpty && !controller.isSending { conversationProjectID = id }
        }
        .alert(L10n.tr("整理范围需要确认", "Check organization scope"), isPresented: Binding(get: { scopeError != nil }, set: { if !$0 { scopeError = nil } })) {
            Button(L10n.tr("知道了", "OK")) { scopeError = nil }
        } message: { Text(scopeError ?? "") }
    }
}

struct ImportResourceWarning: View {
    var selection: String? = nil
    var broad = false
    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: "exclamationmark.triangle.fill").font(.title3).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 6) {
                Text(broad ? L10n.tr("范围较大，建议分批加载", "Large scope — consider loading in batches") : L10n.tr("建议先选 1–3 个需要的分区", "Start with 1–3 sections you need"))
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(.primary)
                if let selection { Text(selection).font(.callout.weight(.medium)).foregroundStyle(.primary) }
                Text(L10n.tr("一次加载大量页面和预览会增加内存、SSD 占用与 API 请求，可能影响流畅度。可按版本或任务拆成工作分组，之后随时增选。", "Loading many pages and previews increases memory, SSD usage and API requests, and may slow the app. Split work into version or task groups; add more later."))
                    .font(.callout).foregroundStyle(.secondary)
                if broad { Text(L10n.tr("你仍可按当前选择继续。实际资源用量取决于设计复杂度，读取前无法准确估算。", "You can still continue with this selection. Resource use depends on design complexity and cannot be estimated accurately before loading."))
                    .font(.caption).foregroundStyle(.secondary) }
            }.fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.orange.opacity(0.45)))
        .accessibilityElement(children: .combine)
    }
}
