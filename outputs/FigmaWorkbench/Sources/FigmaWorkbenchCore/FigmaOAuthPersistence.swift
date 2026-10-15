import Foundation
import CryptoKit

/// All fields are public deployment metadata. Secrets may never be supplied via Info.plist.
public enum FigmaOAuthDeployment {
    public static let keys = ["FigmanOAuthClientID", "FigmanOAuthBrokerBaseURL", "FigmanOAuthRedirectURL", "FigmanOAuthAppKind"]

    public static func configuration(values: [String: Any]) throws -> FigmaOAuthConfiguration? {
        let supplied = keys.filter { values[$0] != nil }
        guard !supplied.isEmpty else { return nil }
        guard supplied.count == keys.count,
              let clientID = values[keys[0]] as? String,
              let brokerText = values[keys[1]] as? String, let broker = URL(string: brokerText),
              let redirectText = values[keys[2]] as? String, let redirect = URL(string: redirectText),
              let kindText = values[keys[3]] as? String, let kind = FigmaOAuthAppKind(rawValue: kindText) else {
            throw FigmaOAuthPersistenceError.invalidDeployment
        }
        return try FigmaOAuthConfiguration(clientID: clientID, brokerBaseURL: broker, figmaRedirectURL: redirect, appKind: kind)
    }

    /// Binds saved credentials to the exact trusted deployment; no URL, app kind, or client swap.
    public static func binding(for configuration: FigmaOAuthConfiguration) -> String {
        let fields = [configuration.clientID, configuration.brokerBaseURL.absoluteString,
                      configuration.figmaRedirectURL.absoluteString, configuration.appKind.rawValue]
        let data = try! JSONEncoder().encode(fields) // Encoding strings is infallible.
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

public struct FigmaOAuthCredentialRecord: Codable, Sendable {
    public let tokens: FigmaOAuthTokens
    public let deploymentBinding: String
    public init(tokens: FigmaOAuthTokens, configuration: FigmaOAuthConfiguration) {
        self.tokens = tokens
        self.deploymentBinding = FigmaOAuthDeployment.binding(for: configuration)
    }
    public func validated(for configuration: FigmaOAuthConfiguration) throws -> FigmaOAuthTokens {
        guard deploymentBinding == FigmaOAuthDeployment.binding(for: configuration) else {
            throw FigmaOAuthPersistenceError.deploymentChanged
        }
        return tokens
    }
}

public enum FigmaOAuthPersistenceError: Error, LocalizedError {
    case invalidDeployment, deploymentChanged, staleOperation
    public var errorDescription: String? {
        switch self {
        case .invalidDeployment: return L10n.tr("网页登录发布配置不完整或无效，请联系 Layrune 提供方。现有 PAT 与本地数据保留。", "Web sign-in deployment configuration is incomplete or invalid. Contact the Layrune provider. Existing PAT credentials and local data are preserved.")
        case .deploymentChanged: return L10n.tr("网页登录服务配置已变更，已有凭据不会发送给新服务。请重新网页登录。", "The web sign-in service configuration changed. Existing credentials will not be sent to the new service. Sign in again.")
        case .staleOperation: return L10n.tr("授权操作已取消或已被新的连接替代。", "Authorization was canceled or replaced by a new connection.")
        }
    }
}

/// Serializes replacement/removal with refresh persistence. Generation checks and the actual
/// Keychain write run without an actor suspension point, so an old refresh cannot overwrite a new login.
public actor FigmaOAuthCredentialVault {
    private let readData: @Sendable (Bool) throws -> Data?
    private let saveData: @Sendable (Data, Bool) throws -> Void
    private let deleteData: @Sendable () throws -> Void
    private var generation = UUID()
    public init(service: String = "com.lgj.figmaworkbench.figma.oauth") {
        let store = KeychainCredentialStore(service: service, account: "oauth-session")
        readData = { try store.readData(allowInteraction: $0) }
        saveData = { try store.saveData($0, allowInteraction: $1) }
        deleteData = { try store.delete() }
    }
    init(read: @escaping @Sendable (Bool) throws -> Data?,
         save: @escaping @Sendable (Data, Bool) throws -> Void,
         delete: @escaping @Sendable () throws -> Void) {
        readData = read; saveData = save; deleteData = delete
    }
    public func select(generation: UUID) { self.generation = generation }
    public func read(allowInteraction: Bool = false) throws -> FigmaOAuthCredentialRecord? {
        guard let data = try readData(allowInteraction) else { return nil }
        do { return try JSONDecoder().decode(FigmaOAuthCredentialRecord.self, from: data) }
        catch { throw CredentialStoreError.invalidStoredValue }
    }
    public func save(_ record: FigmaOAuthCredentialRecord, generation: UUID, allowInteraction: Bool = false) throws {
        try Task.checkCancellation()
        guard self.generation == generation else { throw FigmaOAuthPersistenceError.staleOperation }
        try saveData(JSONEncoder().encode(record), allowInteraction)
    }
    public func replace(_ record: FigmaOAuthCredentialRecord, generation: UUID) throws {
        try Task.checkCancellation()
        // Failed/cancelled replacement leaves the previous session's refresh generation usable.
        try saveData(JSONEncoder().encode(record), true)
        self.generation = generation
    }
    public func removeAndInvalidate(nextGeneration: UUID) throws {
        try deleteData()
        generation = nextGeneration
    }
}
