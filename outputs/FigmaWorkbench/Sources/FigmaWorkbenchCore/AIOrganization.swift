import Foundation

public enum AIOrganizationDimension: String, Codable, CaseIterable, Sendable, Identifiable {
    case title, summary, platformTags, handoffNotes
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .title: return L10n.tr("标题", "Title")
        case .summary: return L10n.tr("资料摘要", "Summary")
        case .platformTags: return L10n.tr("平台标签", "Platform tags")
        case .handoffNotes: return L10n.tr("交接补充", "Handoff notes")
        }
    }
}

/// A bounded snapshot, containing only the local text the user chose to send.
public struct AIOrganizationItem: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let sourceTitle: String
    public let localTitle: String
    public let summary: String
    public let platformTags: [String]
    public let notes: String
    public let sourceText: String
    public init(id: String, sourceTitle: String, localTitle: String, summary: String, platformTags: [String], notes: String, sourceText: String) {
        self.id=id; self.sourceTitle=sourceTitle; self.localTitle=localTitle; self.summary=summary
        self.platformTags=platformTags; self.notes=notes; self.sourceText=sourceText
    }
}

public struct AIOrganizationRequest: Codable, Equatable, Sendable {
    public let projectID: String
    public let items: [AIOrganizationItem]
    public let dimensions: [AIOrganizationDimension]
    public let userGuidance: String
    public init(projectID: String, items: [AIOrganizationItem], dimensions: [AIOrganizationDimension], userGuidance: String = "") {
        self.projectID=projectID; self.items=items; self.dimensions=dimensions; self.userGuidance=userGuidance
    }
    private enum CodingKeys: String, CodingKey { case projectID, items, dimensions, userGuidance }
    public init(from decoder: Decoder) throws {
        let values=try decoder.container(keyedBy: CodingKeys.self)
        self.init(projectID: try values.decode(String.self, forKey: .projectID), items: try values.decode([AIOrganizationItem].self, forKey: .items),
                  dimensions: try values.decode([AIOrganizationDimension].self, forKey: .dimensions), userGuidance: try values.decodeIfPresent(String.self, forKey: .userGuidance) ?? "")
    }
}

public struct AIOrganizationSuggestion: Codable, Equatable, Sendable, Identifiable {
    public let itemID: String
    public let dimension: AIOrganizationDimension
    public let before: String
    public let after: String
    public let reason: String
    public let evidence: String
    public var id: String { itemID + "\u{1f}" + dimension.rawValue }
    public init(itemID: String, dimension: AIOrganizationDimension, before: String, after: String, reason: String, evidence: String) {
        self.itemID=itemID; self.dimension=dimension; self.before=before; self.after=after; self.reason=reason; self.evidence=evidence
    }
}

public struct AIOrganizationUsage: Codable, Equatable, Sendable {
    public let inputTokens: Int?
    public let outputTokens: Int?
    public let totalTokens: Int?
    public init(inputTokens: Int? = nil, outputTokens: Int? = nil, totalTokens: Int? = nil) {
        self.inputTokens=inputTokens; self.outputTokens=outputTokens; self.totalTokens=totalTokens
    }
}

/// Suggestions are data only. This type does not apply edits or grant permission.
public struct AIOrganizationProposal: Codable, Equatable, Sendable {
    public let requestID: String
    public let projectID: String
    public let suggestions: [AIOrganizationSuggestion]
    public let usage: AIOrganizationUsage?
    public init(requestID: String, projectID: String, suggestions: [AIOrganizationSuggestion], usage: AIOrganizationUsage? = nil) {
        self.requestID=requestID; self.projectID=projectID; self.suggestions=suggestions; self.usage=usage
    }
}

public enum AIOrganizationError: Error, LocalizedError, Equatable, Sendable {
    case invalidConfiguration, invalidAPIKey, invalidInput, inputTooLarge, invalidResponse, truncatedResponse
    case unexpectedSuggestion, duplicateSuggestion, staleInput, invalidEvidence, redirectRejected, responseTooLarge
    case unauthorized, forbidden, rateLimited(retryAfter: TimeInterval?), timeout, network, httpStatus(Int)
    public var errorDescription: String? {
        switch self {
        case .invalidConfiguration: return L10n.tr("AI 配置无效，请检查 HTTPS 地址、模型和输出上限。", "Invalid AI configuration. Check the HTTPS URL, model and output limit.")
        case .invalidAPIKey: return L10n.tr("请填写有效的 API Key。", "Enter a valid API key.")
        case .invalidInput: return L10n.tr("整理范围或内容无效，请重新选择。", "The organization scope or content is invalid. Select it again.")
        case .inputTooLarge: return L10n.tr("本次资料过多，请减少所选分区或文字后再试。", "Too much material was selected. Choose fewer sections or less text.")
        case .invalidResponse: return L10n.tr("AI 返回格式不正确，未修改任何资料。", "The AI response format is invalid. No material was changed.")
        case .truncatedResponse: return L10n.tr("AI 未完整返回建议，请减少范围或调整输出上限；未修改任何资料。", "The AI did not return complete suggestions. Reduce the scope or adjust the output limit; no material was changed.")
        case .unexpectedSuggestion: return L10n.tr("AI 建议超出所选项目、分区或整理维度，已拒绝。", "The AI suggestions exceeded the selected project, sections or dimensions and were rejected.")
        case .duplicateSuggestion: return L10n.tr("AI 返回了重复建议，未修改任何资料。", "The AI returned duplicate suggestions. No material was changed.")
        case .staleInput: return L10n.tr("资料已发生变化，请重新生成或复核后再应用。", "The material has changed. Generate or review the suggestions again before applying.")
        case .invalidEvidence: return L10n.tr("建议缺少可核对的资料依据，未修改任何资料。", "A suggestion lacks verifiable source evidence. No material was changed.")
        case .redirectRejected: return L10n.tr("AI 服务尝试重定向，已停止以保护 API Key。", "The AI service tried to redirect. The request stopped to protect your API key.")
        case .responseTooLarge: return L10n.tr("AI 返回内容超过安全大小限制，已停止接收。", "The AI response exceeded the size limit and was stopped.")
        case .unauthorized: return L10n.tr("AI 服务未接受 API Key，请检查授权。", "The AI service did not accept the API key. Check access.")
        case .forbidden: return L10n.tr("当前 API Key 无权访问此模型或服务。", "This API key cannot access the model or service.")
        case .rateLimited: return L10n.tr("AI 服务已限流，请稍后手动重试。本次不会自动重复请求。", "The AI service is rate limited. Retry manually later; this request will not repeat automatically.")
        case .timeout: return L10n.tr("等待 AI 回复超时。未修改资料，也不会自动重试。服务商可能已处理并计费，请先查看用量，再手动重试或缩小范围。", "Timed out waiting for the AI reply. Material is unchanged and no retry will occur automatically. The provider may have processed and charged for this request. Check usage before retrying manually or choosing a smaller scope.")
        case .network: return L10n.tr("无法完成 AI 请求。未修改资料，也不会自动重试；服务商可能已处理本次请求。", "The AI request could not complete. Material is unchanged and no retry will occur automatically; the provider may have processed the request.")
        case .httpStatus(let status): return L10n.tr("AI 服务返回 HTTP \(status)，未修改资料。", "The AI service returned HTTP \(status). Material is unchanged.")
        }
    }
}

public enum AIOrganizationValidator {
    public static let maximumItems = 20
    public static let maximumInputBytes = 96 * 1024
    public static let maximumResponseBytes = 512 * 1024
    /// DevPlatform's filterable raw values; `general` is a status scope, not a tag.
    public static let allowedPlatformTags = ["android", "ios", "web", "macos"]

    public static func value(for dimension: AIOrganizationDimension, in item: AIOrganizationItem) -> String {
        switch dimension {
        case .title: return item.localTitle
        case .summary: return item.summary
        case .handoffNotes: return item.notes
        case .platformTags:
            let encoder=JSONEncoder(); encoder.outputFormatting=[.withoutEscapingSlashes]
            return String(data: try! encoder.encode(item.platformTags), encoding: .utf8)!
        }
    }

    public static func platformTags(from text: String) throws -> [String] {
        guard text.utf8.count <= 4096, let data=text.data(using: .utf8), let tags=try? JSONDecoder().decode([String].self, from: data) else { throw AIOrganizationError.invalidResponse }
        guard tags.count <= allowedPlatformTags.count, Set(tags).count == tags.count,
              tags.allSatisfy({ allowedPlatformTags.contains($0) }) else { throw AIOrganizationError.invalidResponse }
        return tags
    }

    public static func validateRequest(_ request: AIOrganizationRequest) throws {
        guard validID(request.projectID), (1...maximumItems).contains(request.items.count),
              !request.dimensions.isEmpty, Set(request.dimensions).count == request.dimensions.count,
              Set(request.items.map(\.id)).count == request.items.count,
              validText(request.userGuidance, maximum: 4000) else { throw AIOrganizationError.invalidInput }
        for item in request.items {
            guard validID(item.id), validText(item.sourceTitle, maximum: 2000, empty: false),
                  validText(item.localTitle, maximum: 2000), validText(item.summary, maximum: 12000),
                  validText(item.notes, maximum: 16000), validText(item.sourceText, maximum: 24000),
                  item.platformTags.count <= 100, item.platformTags.allSatisfy({ validText($0, maximum: 200) }) else { throw AIOrganizationError.invalidInput }
        }
        guard try JSONEncoder().encode(request).count <= maximumInputBytes else { throw AIOrganizationError.inputTooLarge }
    }

    @discardableResult public static func validate(_ proposal: AIOrganizationProposal, against request: AIOrganizationRequest, expectedRequestID: String? = nil) throws -> AIOrganizationProposal {
        try validateRequest(request)
        guard validID(proposal.requestID), proposal.projectID.utf8.elementsEqual(request.projectID.utf8),
              expectedRequestID.map({ proposal.requestID.utf8.elementsEqual($0.utf8) }) ?? true,
              proposal.suggestions.count <= request.items.count * request.dimensions.count else { throw AIOrganizationError.unexpectedSuggestion }
        let items=Dictionary(uniqueKeysWithValues: request.items.map { ($0.id,$0) })
        var seen=Set<String>()
        for suggestion in proposal.suggestions {
            guard seen.insert(suggestion.id).inserted else { throw AIOrganizationError.duplicateSuggestion }
            guard let item=items[suggestion.itemID] else { throw AIOrganizationError.unexpectedSuggestion }
            try validate(suggestion, against: item, dimensions: request.dimensions)
        }
        if let usage=proposal.usage {
            guard [usage.inputTokens,usage.outputTokens,usage.totalTokens].compactMap({$0}).allSatisfy({ (0...1_000_000_000).contains($0) }) else { throw AIOrganizationError.invalidResponse }
        }
        return proposal
    }

    /// Call again against a fresh local snapshot immediately before committing selected edits.
    public static func validate(_ suggestion: AIOrganizationSuggestion, against item: AIOrganizationItem, dimensions: [AIOrganizationDimension]) throws {
        guard suggestion.itemID.utf8.elementsEqual(item.id.utf8), dimensions.contains(suggestion.dimension) else { throw AIOrganizationError.unexpectedSuggestion }
        guard suggestion.before.utf8.elementsEqual(value(for: suggestion.dimension, in: item).utf8) else { throw AIOrganizationError.staleInput }
        guard validText(suggestion.reason, maximum: 1000, empty: false), validText(suggestion.evidence, maximum: 2000, empty: false) else { throw AIOrganizationError.invalidResponse }
        let sources=[item.sourceTitle,item.sourceText,item.localTitle,item.summary,item.notes] + item.platformTags
        guard sources.contains(where: { $0.range(of: suggestion.evidence, options: .literal) != nil }) else { throw AIOrganizationError.invalidEvidence }
        switch suggestion.dimension {
        case .title: guard validText(suggestion.after, maximum: 160, empty: false, singleLine: true) else { throw AIOrganizationError.invalidResponse }
        case .summary: guard validText(suggestion.after, maximum: 4000) else { throw AIOrganizationError.invalidResponse }
        case .handoffNotes: guard validText(suggestion.after, maximum: 6000) else { throw AIOrganizationError.invalidResponse }
        case .platformTags: _ = try platformTags(from: suggestion.after)
        }
    }

    static func validID(_ value: String) -> Bool { validText(value, maximum: 256, empty: false, singleLine: true) && !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) }
    private static func validText(_ value: String, maximum: Int, empty: Bool = true, singleLine: Bool = false) -> Bool {
        value.unicodeScalars.count <= maximum && (empty || !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            && !value.unicodeScalars.contains { scalar in
                (singleLine && CharacterSet.newlines.contains(scalar)) || (CharacterSet.controlCharacters.contains(scalar) && scalar != "\n" && scalar != "\r" && scalar != "\t")
            }
    }
}
