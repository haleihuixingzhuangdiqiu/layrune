import Combine
import CryptoKit
import Foundation
import FigmaWorkbenchCore

/// Public connection preferences only. Credentials never enter this value or UserDefaults.
struct AIOrganizationPreferences: Codable, Equatable {
    var baseURL = "https://api.openai.com/v1"
    var model = ""
}

enum AIOrganizationStage {
    case idle, saving, credential, testing, organizing, chatting, cancelling, ready, cancelled
    var title: String {
        switch self {
        case .idle: return L10n.tr("准备整理", "Ready to organize")
        case .saving: return L10n.tr("正在保存配置…", "Saving configuration…")
        case .credential: return L10n.tr("正在读取钥匙串授权…", "Reading Keychain authorization…")
        case .testing: return L10n.tr("正在发送合成连接测试…", "Sending a synthetic connection test…")
        case .organizing: return L10n.tr("正在等待整理建议…", "Waiting for organization suggestions…")
        case .chatting: return L10n.tr("正在等待 AI 回复…", "Waiting for the AI reply…")
        case .cancelling: return L10n.tr("正在取消…", "Cancelling…")
        case .ready: return L10n.tr("建议已生成，尚未写入", "Suggestions ready; nothing has been applied")
        case .cancelled: return L10n.tr("已取消，本地记录未改动", "Cancelled; local records are unchanged")
        }
    }
    var isBusy: Bool {
        switch self { case .saving, .credential, .testing, .organizing, .chatting, .cancelling: return true; default: return false }
    }
}

enum AIOrganizationCredentialState {
    case missing, saved, needsConfirmation
    var title: String {
        switch self {
        case .missing: return L10n.tr("此服务尚未保存密钥", "No key saved for this service")
        case .saved: return L10n.tr("密钥已存入本机钥匙串", "Key saved in local Keychain")
        case .needsConfirmation: return L10n.tr("使用时需要确认钥匙串授权", "Keychain confirmation is needed when used")
        }
    }
}

/// A small transport boundary lets native regression tests run without a network or credentials.
protocol AIOrganizationServing: Sendable {
    func testConnection(apiKey: String) async throws
    func organize(_ request: AIOrganizationRequest, apiKey: String, requestID: String) async throws -> AIOrganizationProposal
    func chat(_ request: AIChatRequest, apiKey: String) async throws -> AIChatResponse
}

extension AIOrganizationClient: AIOrganizationServing {}

struct AIOrganizationCredentialReference: Equatable, Sendable {
    let service = "com.lgj.figman.ai.organization"
    let account: String

    init(url: URL) {
        let host = url.host?.lowercased() ?? ""
        let port = url.port.flatMap { $0 == 443 ? nil : ":\($0)" } ?? ""
        let origin = "https://" + host + port
        account = SHA256.hash(data: Data(origin.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

struct AIOrganizationDependencies {
    var readKey: @Sendable (AIOrganizationCredentialReference, Bool) async throws -> String?
    var saveKey: @Sendable (AIOrganizationCredentialReference, String) async throws -> Void
    var deleteKey: @Sendable (AIOrganizationCredentialReference) async throws -> Void
    var makeClient: @Sendable (AIOrganizationConfiguration) -> any AIOrganizationServing

    static let live = AIOrganizationDependencies(
        readKey: { reference, allowInteraction in
            try await Task.detached {
                try KeychainCredentialStore(service: reference.service, account: reference.account).read(allowInteraction: allowInteraction)
            }.value
        },
        saveKey: { reference, key in
            try await Task.detached {
                try KeychainCredentialStore(service: reference.service, account: reference.account).save(key)
            }.value
        },
        deleteKey: { reference in
            try await Task.detached {
                try KeychainCredentialStore(service: reference.service, account: reference.account).delete()
            }.value
        },
        makeClient: { AIOrganizationClient(configuration: $0) }
    )
}

/// Owns an explicitly initiated request only. Opening settings never calls an AI service.
@MainActor
final class AIOrganizationController: ObservableObject {
    @Published private(set) var settings: AIOrganizationPreferences
    @Published private(set) var credentialState: AIOrganizationCredentialState = .missing
    @Published private(set) var stage: AIOrganizationStage = .idle
    @Published private(set) var proposal: AIOrganizationProposal?
    @Published private(set) var errorMessage: String?
    @Published private(set) var message: String?
    @Published private(set) var connectionTestPassed = false

    private static let preferencesKey = "figman.ai.organization.configuration"
    private let defaults: UserDefaults
    private let dependencies: AIOrganizationDependencies
    private var client: (any AIOrganizationServing)?
    private var requestTask: Task<Void, Never>?
    var isBusy: Bool { stage.isBusy }
    var canCancel: Bool { requestTask != nil && stage != .cancelling }
    var isConfigured: Bool { (try? configuration()) != nil && credentialState != .missing }
    var destination: String { (try? configuration().baseURL.absoluteString) ?? L10n.tr("尚未配置服务", "Service not configured") }

    init(defaults: UserDefaults = .standard, dependencies: AIOrganizationDependencies = .live) {
        self.defaults = defaults
        self.dependencies = dependencies
        if let data = defaults.data(forKey: Self.preferencesKey), data.count <= 8192,
           let decoded = try? JSONDecoder().decode(AIOrganizationPreferences.self, from: data) {
            settings = decoded
        } else { settings = AIOrganizationPreferences() }
    }

    func refreshCredentialState() async {
        guard !isBusy else { return }
        // Another window may have saved public settings since this controller was created.
        if let data = defaults.data(forKey: Self.preferencesKey), data.count <= 8192,
           let decoded = try? JSONDecoder().decode(AIOrganizationPreferences.self, from: data), decoded != settings {
            settings = decoded; connectionTestPassed = false; credentialState = .missing
        }
        guard let config = try? configuration() else { credentialState = .missing; return }
        let reference = AIOrganizationCredentialReference(url: config.baseURL)
        do {
            let exists = try await dependencies.readKey(reference, false) != nil
            guard !isBusy, (try? configuration()).map({ AIOrganizationCredentialReference(url: $0.baseURL) }) == reference else { return }
            credentialState = exists ? .saved : .missing
        } catch {
            guard !isBusy, (try? configuration()).map({ AIOrganizationCredentialReference(url: $0.baseURL) }) == reference else { return }
            if error as? CredentialStoreError == .interactionRequired { credentialState = .needsConfirmation }
        }
    }

    /// An empty field preserves the key for this origin; it never copies one to another host.
    @discardableResult
    func save(baseURL: String, model: String, newKey: String) async -> Bool {
        guard !isBusy else { return false }
        stage = .saving; errorMessage = nil; message = nil
        defer { stage = .idle }
        do {
            let cleanURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
            guard cleanURL.utf8.count <= 2048, cleanModel.utf8.count <= 256, let url = URL(string: cleanURL) else {
                throw AIOrganizationUIError.configuration
            }
            let config = try AIOrganizationConfiguration(baseURL: url, model: cleanModel)
            let reference = AIOrganizationCredentialReference(url: config.baseURL)
            let cleanKey = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let state: AIOrganizationCredentialState
            if !cleanKey.isEmpty {
                try await dependencies.saveKey(reference, cleanKey)
                state = .saved
            } else {
                do {
                    let exists = try await dependencies.readKey(reference, false) != nil
                    state = exists ? .saved : .missing
                } catch let error as CredentialStoreError where error == .interactionRequired {
                    state = .needsConfirmation
                }
            }
            let next = AIOrganizationPreferences(baseURL: config.baseURL.absoluteString, model: config.model)
            defaults.set(try JSONEncoder().encode(next), forKey: Self.preferencesKey)
            settings = next; credentialState = state; client = dependencies.makeClient(config)
            connectionTestPassed = false
            message = L10n.tr("配置已保存。尚未发送请求。", "Configuration saved. No request has been sent.")
            return true
        } catch { errorMessage = Self.safeMessage(error); return false }
    }

    func deleteKey() async {
        guard !isBusy, let config = try? configuration() else { return }
        stage = .saving; errorMessage = nil; message = nil
        defer { stage = .idle }
        let reference = AIOrganizationCredentialReference(url: config.baseURL)
        do {
            try await dependencies.deleteKey(reference)
            credentialState = .missing; connectionTestPassed = false
            message = L10n.tr("此服务的密钥已从钥匙串移除。", "The key for this service was removed from Keychain.")
        } catch { errorMessage = Self.safeMessage(error) }
    }

    func testConnection() {
        guard !isBusy else { return }
        start(isTest: true, request: nil)
    }

    func generate(_ request: AIOrganizationRequest, requestID: String = UUID().uuidString) {
        guard !isBusy else { return }
        proposal = nil
        do { try AIOrganizationValidator.validateRequest(request) }
        catch { errorMessage = Self.safeMessage(error); return }
        start(isTest: false, request: request, requestID: requestID)
    }

    /// The chat controller owns its Task and cancellation. Credentials stay inside this
    /// explicit call, while the shared busy state prevents concurrent organization requests.
    func chat(_ request: AIChatRequest) async throws -> AIChatResponse {
        guard !isBusy else { throw AIOrganizationDisplayError(message: Self.safeMessage(AIOrganizationUIError.busy)) }
        stage = .credential
        defer { stage = .idle }
        do {
            try AIChatValidator.validate(request)
            let config = try configuration()
            let reference = AIOrganizationCredentialReference(url: config.baseURL)
            guard let key = try await dependencies.readKey(reference, true) else {
                credentialState = .missing; throw AIOrganizationUIError.missingKey
            }
            try Task.checkCancellation()
            credentialState = .saved; stage = .chatting
            let client = dependencies.makeClient(config)
            self.client = client
            let response = try await client.chat(request, apiKey: key)
            try Task.checkCancellation()
            return response
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            throw AIOrganizationDisplayError(message: Self.safeMessage(error))
        }
    }

    func cancel() {
        guard requestTask != nil else { return }
        stage = .cancelling
        requestTask?.cancel()
    }

    func resetResults() {
        guard !isBusy else { return }
        proposal = nil; errorMessage = nil; message = nil; stage = .idle
    }

    private func start(isTest: Bool, request: AIOrganizationRequest?, requestID: String = UUID().uuidString) {
        errorMessage = nil; message = nil; stage = .credential
        if isTest { connectionTestPassed = false }
        requestTask = Task { @MainActor in
            defer { requestTask = nil }
            do {
                let config = try configuration()
                let reference = AIOrganizationCredentialReference(url: config.baseURL)
                guard let key = try await dependencies.readKey(reference, true) else {
                    credentialState = .missing; throw AIOrganizationUIError.missingKey
                }
                try Task.checkCancellation()
                credentialState = .saved
                let client = dependencies.makeClient(config)
                self.client = client
                if isTest {
                    stage = .testing
                    try await client.testConnection(apiKey: key)
                    try Task.checkCancellation()
                    connectionTestPassed = true; stage = .idle
                    message = L10n.tr("连接测试成功。只发送了合成测试文字。", "Connection test succeeded. Only synthetic test text was sent.")
                } else if let request {
                    stage = .organizing
                    let result = try await client.organize(request, apiKey: key, requestID: requestID)
                    try Task.checkCancellation()
                    proposal = try AIOrganizationValidator.validate(result, against: request, expectedRequestID: requestID)
                    stage = .ready
                }
            } catch {
                if Task.isCancelled || error is CancellationError { stage = .cancelled }
                else { stage = .idle; errorMessage = Self.safeMessage(error) }
            }
        }
    }

    private func configuration() throws -> AIOrganizationConfiguration {
        guard let url = URL(string: settings.baseURL) else { throw AIOrganizationUIError.configuration }
        return try AIOrganizationConfiguration(baseURL: url, model: settings.model)
    }

    private static func safeMessage(_ error: Error) -> String {
        if let error = error as? AIOrganizationUIError { return error.localizedDescription }
        if let error = error as? CredentialStoreError {
            switch error {
            case .invalidToken: return L10n.tr("API 密钥格式无效，请重新输入。", "The API key format is invalid. Enter it again.")
            case .cancelled: return L10n.tr("已取消钥匙串授权。原有密钥保留。", "Keychain authorization was cancelled. The existing key is preserved.")
            case .interactionRequired: return L10n.tr("请在系统提示中确认钥匙串授权后重试。", "Confirm Keychain access in the system prompt, then retry.")
            default: return L10n.tr("无法访问本机钥匙串，请稍后重试。", "Local Keychain is unavailable. Try again later.")
            }
        }
        // Core AI errors are sanitized at the transport/validation boundary.
        if let error = error as? AIOrganizationError { return error.localizedDescription }
        if let error = error as? AIChatError { return error.localizedDescription }
        return L10n.tr("请求未完成。请检查服务配置或网络后重试。", "The request did not complete. Check the service configuration or network and retry.")
    }
}

private enum AIOrganizationUIError: LocalizedError {
    case configuration, missingKey, busy
    var errorDescription: String? {
        switch self {
        case .configuration: return L10n.tr("请输入有效的 HTTPS API 地址和模型名称。", "Enter a valid HTTPS API URL and model name.")
        case .missingKey: return L10n.tr("此服务尚未保存 API 密钥，请先配置。", "No API key is saved for this service. Configure it first.")
        case .busy: return L10n.tr("另一项 AI 请求正在进行，请等待完成或先取消。", "Another AI request is running. Wait for it to finish or cancel it first.")
        }
    }
}

struct AIOrganizationDisplayError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// The same draft is used by the review UI and the headless regression harness.
/// Creating or editing it cannot write records; only an explicit apply invokes its callback.
struct AIOrganizationReviewDraft {
    let request: AIOrganizationRequest
    let proposal: AIOrganizationProposal
    var selectedIDs: Set<String> = []
    var editedAfter: [String: String] = [:]

    init(request: AIOrganizationRequest, proposal: AIOrganizationProposal, expectedRequestID: String) throws {
        self.request = request
        self.proposal = try AIOrganizationValidator.validate(proposal, against: request, expectedRequestID: expectedRequestID)
    }

    static func matches(_ proposal: AIOrganizationProposal?, projectID: String, requestID: String?) -> Bool {
        guard let proposal, let requestID else { return false }
        return proposal.projectID == projectID && proposal.requestID == requestID
    }

    func editedSuggestion(id: String) throws -> AIOrganizationSuggestion {
        guard let suggestion = proposal.suggestions.first(where: { $0.id == id }) else {
            throw AIOrganizationError.unexpectedSuggestion
        }
        return try Self.editedSuggestion(suggestion, after: editedAfter[id] ?? suggestion.after, request: request)
    }

    static func editedSuggestion(_ suggestion: AIOrganizationSuggestion, after: String, request: AIOrganizationRequest) throws -> AIOrganizationSuggestion {
        guard let item = request.items.first(where: { $0.id == suggestion.itemID }) else {
            throw AIOrganizationError.unexpectedSuggestion
        }
        let edited = AIOrganizationSuggestion(itemID: suggestion.itemID, dimension: suggestion.dimension,
            before: suggestion.before, after: after,
            reason: suggestion.reason, evidence: suggestion.evidence)
        try AIOrganizationValidator.validate(edited, against: item, dimensions: request.dimensions)
        return edited
    }

    func selectedChanges() throws -> [AIOrganizationSuggestion] {
        guard selectedIDs.isSubset(of: Set(proposal.suggestions.map(\.id))) else {
            throw AIOrganizationError.unexpectedSuggestion
        }
        return try proposal.suggestions.filter { selectedIDs.contains($0.id) }.map { try editedSuggestion(id: $0.id) }
    }

    @MainActor
    func apply(using onApply: ([AIOrganizationSuggestion]) async -> Bool) async throws -> AIOrganizationReviewOutcome {
        let changes = try selectedChanges()
        guard !changes.isEmpty else { return .nothingSelected }
        return await onApply(changes) ? .applied(changes.count) : .rejected
    }
}

enum AIOrganizationReviewOutcome: Equatable {
    case nothingSelected, rejected, applied(Int)
}
