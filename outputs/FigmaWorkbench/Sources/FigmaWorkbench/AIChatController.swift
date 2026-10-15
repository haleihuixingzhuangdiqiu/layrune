import Combine
import Foundation
import FigmaWorkbenchCore

/// One window's in-memory conversation. The injected bridge owns credentials and transport.
@MainActor
final class AIChatController: ObservableObject {
    typealias Sender = @MainActor (AIChatRequest) async throws -> AIChatResponse

    @Published var draft = ""
    @Published private(set) var messages: [AIChatMessage] = []
    @Published private(set) var context: [AIOrganizationItem] = []
    @Published private(set) var pendingContent: String?
    @Published private(set) var errorMessage: String?
    @Published private(set) var notice: String?
    @Published private(set) var usage: AIOrganizationUsage?

    private let sender: Sender
    private var task: Task<Void, Never>?
    private var requestID: UUID?

    var isSending: Bool { pendingContent != nil }
    var contextLocked: Bool { !messages.isEmpty || isSending }
    var canSend: Bool {
        !isSending && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && draft.unicodeScalars.count <= AIChatValidator.maximumMessageCharacters
    }

    init(send: @escaping Sender) { sender = send }
    deinit { task?.cancel() }

    /// User consent selects a snapshot; changing the main window selection cannot replace it.
    func setContext(_ item: AIOrganizationItem?) {
        guard !contextLocked else { return }
        context = item.map { [AIChatContext.snapshot($0)] } ?? []
        errorMessage = nil
    }

    func send() {
        guard canSend else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = AIChatRequest(context: context, messages: messages + [AIChatMessage(role: .user, content: text)])
        do { try AIChatValidator.validate(request) }
        catch { errorMessage = Self.safeMessage(error); return }
        let id = UUID()
        requestID = id; pendingContent = text; draft = ""; errorMessage = nil; notice = nil
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let response = try await sender(request)
                try Task.checkCancellation()
                try AIChatValidator.validate(response)
                guard requestID == id else { return }
                messages.append(AIChatMessage(role: .user, content: text))
                messages.append(AIChatMessage(role: .assistant, content: response.text))
                usage = response.usage
                finish(id)
            } catch {
                guard requestID == id else { return }
                draft = text
                if error is CancellationError { notice = Self.cancellationNotice }
                else { errorMessage = Self.safeMessage(error) }
                finish(id)
            }
        }
    }

    func cancel() {
        guard isSending else { return }
        if let pendingContent { draft = pendingContent }
        requestID = nil
        task?.cancel(); task = nil; pendingContent = nil
        errorMessage = nil; notice = Self.cancellationNotice
    }

    /// Clearing also invalidates an in-flight response, even if a provider ignores cancellation.
    func clear() {
        requestID = nil
        task?.cancel(); task = nil; pendingContent = nil
        draft = ""; messages = []; context = []; usage = nil
        errorMessage = nil; notice = nil
    }

    private func finish(_ id: UUID) {
        guard requestID == id else { return }
        requestID = nil; task = nil; pendingContent = nil
    }

    private static var cancellationNotice: String {
        L10n.tr("已停止等待，文字已放回输入框。服务方可能已处理本次请求并计费。", "Stopped waiting; your text is back in the composer. The provider may already have processed and charged for this request.")
    }

    private static func safeMessage(_ error: Error) -> String {
        if let error = error as? AIChatError { return error.localizedDescription }
        if let error = error as? AIOrganizationError { return error.localizedDescription }
        if let error = error as? AIOrganizationDisplayError { return error.message }
        return L10n.tr("聊天请求未完成。请检查服务配置或网络后手动重试；服务方可能已处理本次请求。", "The chat request did not complete. Check your service or network and retry manually; the provider may already have processed the request.")
    }
}
