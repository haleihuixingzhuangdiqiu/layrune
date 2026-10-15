import Foundation
import Security

/// Stores the personal access token in the user's local Keychain only.
/// No credential values are included in errors, descriptions, or filesystem state.
public struct KeychainCredentialStore: Sendable {
    private static let operations = KeychainOperationCoordinator()
    private let service: String
    private let account: String

    public init(service: String = "com.lgj.figmaworkbench.figma", account: String = "personal-access-token") {
        self.service = service
        self.account = account
    }

    public func save(_ token: String) throws {
        let cleanToken = try Self.validatedToken(token)
        try saveData(Data(cleanToken.utf8), allowInteraction: true)
    }

    // Internal binary storage supports the OAuth envelope without changing the legacy PAT item.
    func saveData(_ data: Data, allowInteraction: Bool) throws {
        guard !data.isEmpty, data.count <= 65_536 else { throw CredentialStoreError.invalidStoredValue }
        try Self.operations.perform(allowInteraction: allowInteraction) {
            let attributes: [String: Any] = [
                kSecValueData as String: data,
                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            ]
            let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            if updateStatus == errSecItemNotFound {
                var insert = query
                attributes.forEach { insert[$0.key] = $0.value }
                insert[kSecAttrLabel as String] = "Figma Workbench access"
                let status = SecItemAdd(insert as CFDictionary, nil)
                guard status == errSecSuccess else { throw CredentialStoreError.fromKeychainStatus(status) }
            } else if updateStatus != errSecSuccess {
                throw CredentialStoreError.fromKeychainStatus(updateStatus)
            }
        }
    }

    /// Startup reads must not wait on a system authorization window. Interactive access is
    /// reserved for the user's explicit unlock action and must run away from the main thread.
    public func read(allowInteraction: Bool = false) throws -> String? {
        guard let data = try readData(allowInteraction: allowInteraction) else { return nil }
        guard let token = String(data: data, encoding: .utf8) else { throw CredentialStoreError.invalidStoredValue }
        return try Self.validatedToken(token)
    }

    func readData(allowInteraction: Bool = false) throws -> Data? {
        try Self.operations.perform(allowInteraction: allowInteraction) {
            let request = readRequest(allowInteraction: allowInteraction)
            var result: CFTypeRef?
            let status = SecItemCopyMatching(request as CFDictionary, &result)
            if status == errSecItemNotFound { return nil }
            guard status == errSecSuccess else { throw CredentialStoreError.fromKeychainStatus(status) }
            guard let data = result as? Data, !data.isEmpty, data.count <= 65_536 else {
                throw CredentialStoreError.invalidStoredValue
            }
            return data
        }
    }

    public func delete() throws {
        try Self.operations.perform(allowInteraction: true) {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw CredentialStoreError.fromKeychainStatus(status)
            }
        }
    }

    /// Pure query construction is testable without accessing real credentials or the Keychain.
    func readRequest(allowInteraction: Bool = false) -> [String: Any] {
        var request = query
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        request[kSecReturnData as String] = true
        request[kSecUseAuthenticationUI as String] = allowInteraction ? kSecUseAuthenticationUIAllow : kSecUseAuthenticationUIFail
        return request
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false
        ]
    }

    /// Trim paste whitespace, but reject internal whitespace/control characters that
    /// could otherwise be used to introduce another HTTP header.
    static func validatedToken(_ value: String) throws -> String {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 4096,
              value.unicodeScalars.allSatisfy({ $0.value >= 33 && $0.value <= 126 }) else {
            throw CredentialStoreError.invalidToken
        }
        return value
    }
}

/// The legacy macOS keychain does not consistently honor per-query authentication UI flags.
/// Its interaction policy is process-wide, so all credential operations share one lock.
/// This suppresses optional prompts; it never unlocks the keychain or bypasses authorization.
final class KeychainOperationCoordinator: @unchecked Sendable {
    private let lock = NSLock()

    func perform<T>(allowInteraction: Bool,
                    getInteractionAllowed: () -> (OSStatus, Bool) = {
                        var allowed: DarwinBoolean = false
                        let status = SecKeychainGetUserInteractionAllowed(&allowed)
                        return (status, allowed.boolValue)
                    },
                    setInteractionAllowed: (Bool) -> OSStatus = { SecKeychainSetUserInteractionAllowed($0) },
                    operation: () throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        // Explicit interaction respects any stricter existing system policy.
        guard !allowInteraction else { return try operation() }
        let (readStatus, wasAllowed) = getInteractionAllowed()
        guard readStatus == errSecSuccess else { throw CredentialStoreError.fromKeychainStatus(readStatus) }
        guard wasAllowed else { return try operation() }
        let disableStatus = setInteractionAllowed(false)
        guard disableStatus == errSecSuccess else { throw CredentialStoreError.fromKeychainStatus(disableStatus) }
        // Capture both success and failure so restoration happens before returning or throwing.
        let result = Result { try operation() }
        let restoreStatus = setInteractionAllowed(wasAllowed)
        guard restoreStatus == errSecSuccess else { throw CredentialStoreError.fromKeychainStatus(restoreStatus) }
        return try result.get()
    }
}

public enum CredentialStoreError: Error, LocalizedError, Equatable, Sendable {
    case invalidToken
    case invalidStoredValue
    case interactionRequired
    case cancelled
    case keychain(OSStatus)

    static func fromKeychainStatus(_ status: OSStatus) -> Self {
        switch status {
        case errSecInteractionNotAllowed, errSecAuthFailed: return .interactionRequired
        case errSecUserCanceled: return .cancelled
        default: return .keychain(status)
        }
    }

    public var errorDescription: String? {
        switch self {
        case .invalidToken: return L10n.tr("访问令牌为空或格式无效，请在应用内重新输入。", "The access token is empty or invalid. Enter it again in the app.")
        case .invalidStoredValue: return L10n.tr("钥匙串中的凭据无法读取，请重新连接 Figma。", "The Keychain credential could not be read. Reconnect Figma.")
        case .interactionRequired: return L10n.tr("系统需要确认现有授权，可在连接窗口解锁。已有凭据仍保留在钥匙串中。", "macOS needs confirmation for the existing authorization. Unlock it in the connection window. Credentials remain in Keychain.")
        case .cancelled: return L10n.tr("已取消系统授权，已有凭据保持不变。可在连接窗口重新解锁。", "System authorization was canceled. Existing credentials are unchanged. You can unlock again in the connection window.")
        case .keychain(let status): return L10n.tr("钥匙串操作未完成（状态 \(status)），凭据未写入普通文件。", "The Keychain operation did not complete (status \(status)). Credentials were not written to ordinary files.")
        }
    }
}
