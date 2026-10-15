import Foundation

/// Conversation text is data. There are deliberately no system, tool or function roles.
public struct AIChatMessage: Codable, Equatable, Sendable {
    public enum Role: String, Codable, Sendable { case user, assistant }
    public let role: Role
    public let content: String
    public init(role: Role, content: String) { self.role = role; self.content = content }
}

public struct AIChatRequest: Codable, Equatable, Sendable {
    public let context: [AIOrganizationItem]
    public let messages: [AIChatMessage]
    public init(context: [AIOrganizationItem] = [], messages: [AIChatMessage]) {
        self.context = context; self.messages = messages
    }
}

public struct AIChatResponse: Codable, Equatable, Sendable {
    public let text: String
    public let usage: AIOrganizationUsage?
    public init(text: String, usage: AIOrganizationUsage? = nil) {
        self.text = text; self.usage = usage
    }
}

public enum AIChatError: Error, LocalizedError, Equatable, Sendable {
    case invalidConversation, inputTooLarge, invalidResponse
    public var errorDescription: String? {
        switch self {
        case .invalidConversation:
            return L10n.tr("对话内容无效，请检查文字或清空后重试。", "The conversation is invalid. Check the text or clear it and try again.")
        case .inputTooLarge:
            return L10n.tr("对话已达到大小或轮数上限。请缩短文字，或清空后开始新对话。", "The conversation reached its size or turn limit. Shorten the text or clear it to start a new conversation.")
        case .invalidResponse:
            return L10n.tr("AI 没有返回有效的文字答复，请稍后手动重试。", "The AI did not return a valid text reply. Retry manually later.")
        }
    }
}

public enum AIChatValidator {
    public static let maximumMessages = 40
    public static let maximumMessageCharacters = 24_000
    public static let maximumInputBytes = 96 * 1024
    public static let maximumResponseCharacters = 24_000

    public static func validate(_ request: AIChatRequest) throws {
        guard !request.messages.isEmpty, request.messages.first?.role == .user,
              request.messages.last?.role == .user else { throw AIChatError.invalidConversation }
        guard request.messages.count <= maximumMessages else { throw AIChatError.inputTooLarge }
        for (index, message) in request.messages.enumerated() {
            guard message.role == (index.isMultiple(of: 2) ? .user : .assistant),
                  validText(message.content) else { throw AIChatError.invalidConversation }
            guard message.content.unicodeScalars.count <= maximumMessageCharacters else { throw AIChatError.inputTooLarge }
        }
        if !request.context.isEmpty {
            // Reuse the same bounded field and identifier checks as organization.
            try AIOrganizationValidator.validateRequest(AIOrganizationRequest(
                projectID: "chat-context", items: request.context, dimensions: [.summary]))
        }
        guard try JSONEncoder().encode(request).count <= maximumInputBytes else { throw AIChatError.inputTooLarge }
    }

    public static func validate(_ response: AIChatResponse) throws {
        guard validText(response.text), response.text.unicodeScalars.count <= maximumResponseCharacters else {
            throw AIChatError.invalidResponse
        }
        if let usage = response.usage {
            guard [usage.inputTokens, usage.outputTokens, usage.totalTokens].compactMap({ $0 })
                .allSatisfy({ (0...1_000_000_000).contains($0) }) else { throw AIChatError.invalidResponse }
        }
    }

    private static func validText(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !text.unicodeScalars.contains { scalar in
            CharacterSet.controlCharacters.contains(scalar) && scalar != "\n" && scalar != "\r" && scalar != "\t"
        }
    }
}

/// A deliberately short, visible snapshot for a user-selected section, not full project material.
public enum AIChatContext {
    public static func snapshot(_ item: AIOrganizationItem) -> AIOrganizationItem {
        AIOrganizationItem(
            id: item.id,
            sourceTitle: String(item.sourceTitle.unicodeScalars.prefix(500)),
            localTitle: String(item.localTitle.unicodeScalars.prefix(500)),
            summary: String(item.summary.unicodeScalars.prefix(3_000)),
            platformTags: Array(item.platformTags.prefix(8)).map { String($0.unicodeScalars.prefix(80)) },
            notes: String(item.notes.unicodeScalars.prefix(3_000)),
            sourceText: String(item.sourceText.unicodeScalars.prefix(6_000)))
    }
}
