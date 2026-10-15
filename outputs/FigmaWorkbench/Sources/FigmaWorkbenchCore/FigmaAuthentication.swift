import Foundation

/// Credentials are intentionally omitted from string, debug, and reflected descriptions.
public enum FigmaAuthentication: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    case personalAccessToken(String)
    case oauth(accessToken: String, appKind: FigmaOAuthAppKind)

    public var description: String {
        switch self {
        case .personalAccessToken: return "FigmaAuthentication.personalAccessToken(<redacted>)"
        case .oauth(_, let kind): return "FigmaAuthentication.oauth(<redacted>, \(kind.rawValue))"
        }
    }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["authentication": description], displayStyle: .enum) }

    func validated() throws -> Self {
        switch self {
        case .personalAccessToken(let token): return .personalAccessToken(try KeychainCredentialStore.validatedToken(token))
        case .oauth(let token, let kind): return .oauth(accessToken: try KeychainCredentialStore.validatedToken(token), appKind: kind)
        }
    }

    func checkDirectoryAccess() throws {
        if case .oauth(_, .publicApp) = self { throw FigmaAPIError(kind: .publicOAuthDirectoryUnsupported) }
    }

    func apply(to request: inout URLRequest) {
        request.setValue(nil, forHTTPHeaderField: "X-Figma-Token")
        request.setValue(nil, forHTTPHeaderField: "Authorization")
        switch self {
        case .personalAccessToken(let token): request.setValue(token, forHTTPHeaderField: "X-Figma-Token")
        case .oauth(let token, _): request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
    }
}

public enum FigmaAuthenticationError: Error, LocalizedError, Equatable, Sendable {
    case notConnected, refreshFailed, invalidRefreshedAuthorization

    public var errorDescription: String? {
        switch self {
        case .notConnected: return L10n.tr("尚未连接 Figma，请先完成授权。", "Figma is not connected. Complete authorization first.")
        case .refreshFailed: return L10n.tr("Figma 网页授权更新失败，请重试或重新连接；没有使用过期授权。", "Figma web authorization refresh failed. Retry or reconnect. Expired authorization was not used.")
        case .invalidRefreshedAuthorization: return L10n.tr("Figma 返回的更新授权已过期或不可用，请重新连接。", "Figma returned expired or unusable refreshed authorization. Reconnect.")
        }
    }
}

/// Holds credentials only in memory. The refresh closure must persist new tokens securely
/// before returning, and honor cancellation before persistence. No expiry fallback is used.
public actor FigmaAuthenticationSession {
    public typealias Refresh = @Sendable (FigmaOAuthTokens) async throws -> FigmaOAuthTokens
    private enum State {
        case personalAccessToken(String)
        case oauth(FigmaOAuthTokens, FigmaOAuthAppKind, Refresh)
    }
    private struct RefreshFlight {
        let id: UUID
        let generation: UUID
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<FigmaAuthentication, Error>]
    }
    private var state: State?
    private var generation = UUID()
    private var flight: RefreshFlight?
    private let now: @Sendable () -> Date

    public init() { now = { Date() } }
    init(now: @escaping @Sendable () -> Date) { self.now = now }

    public func configurePAT(token: String) throws {
        let validated = try KeychainCredentialStore.validatedToken(token)
        invalidateRefresh()
        state = .personalAccessToken(validated)
    }

    public func configureOAuth(tokens: FigmaOAuthTokens, appKind: FigmaOAuthAppKind, refresh: @escaping Refresh) throws {
        _ = try KeychainCredentialStore.validatedToken(tokens.accessToken)
        _ = try KeychainCredentialStore.validatedToken(tokens.refreshToken)
        guard tokens.expiresAt.timeIntervalSince1970.isFinite else { throw FigmaAuthenticationError.invalidRefreshedAuthorization }
        invalidateRefresh()
        state = .oauth(tokens, appKind, refresh)
    }

    public func clear() { invalidateRefresh(); state = nil }

    /// Inspect the configured mode without refreshing: public OAuth must reject folder/team
    /// discovery before even a refresh request can leave this process.
    func validateSourceAccess(isDirectory: Bool) throws {
        guard let state else { throw FigmaAuthenticationError.notConnected }
        if isDirectory, case .oauth(_, .publicApp, _) = state { throw FigmaAPIError(kind: .publicOAuthDirectoryUnsupported) }
    }

    public func currentAuthorization() async throws -> FigmaAuthentication {
        try Task.checkCancellation()
        guard let state else { throw FigmaAuthenticationError.notConnected }
        switch state {
        case .personalAccessToken(let token): return .personalAccessToken(token)
        case .oauth(let tokens, let kind, let refresh):
            if tokens.expiresAt.timeIntervalSince(now()) > 60 {
                return .oauth(accessToken: tokens.accessToken, appKind: kind)
            }
            let waiterID = UUID()
            let authorization = try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await withCheckedThrowingContinuation { continuation in
                    if flight != nil {
                        flight?.waiters[waiterID] = continuation
                    } else {
                        let id = UUID(), requestedGeneration = generation
                        let task = Task { [weak self] in
                            do {
                                try Task.checkCancellation()
                                let renewed = try await refresh(tokens)
                                try Task.checkCancellation()
                                await self?.finishRefresh(id: id, generation: requestedGeneration, result: .success(renewed))
                            } catch {
                                let safeError: Error = error is CancellationError || Task.isCancelled
                                    ? CancellationError() : FigmaAuthenticationError.refreshFailed
                                await self?.finishRefresh(id: id, generation: requestedGeneration, result: .failure(safeError))
                            }
                        }
                        flight = RefreshFlight(id: id, generation: requestedGeneration, task: task, waiters: [waiterID: continuation])
                    }
                }
            } onCancel: { Task { await self.cancelWaiter(waiterID) } }
            try Task.checkCancellation()
            return authorization
        }
    }

    private func invalidateRefresh() {
        generation = UUID()
        guard let old = flight else { return }
        flight = nil
        old.task.cancel()
        for waiter in old.waiters.values { waiter.resume(throwing: CancellationError()) }
    }

    private func cancelWaiter(_ id: UUID) {
        guard let waiter = flight?.waiters.removeValue(forKey: id) else { return }
        waiter.resume(throwing: CancellationError())
        if flight?.waiters.isEmpty == true {
            let old = flight; flight = nil
            old?.task.cancel()
        }
    }

    private func finishRefresh(id: UUID, generation requestedGeneration: UUID, result: Result<FigmaOAuthTokens, Error>) {
        guard generation == requestedGeneration, let finished = flight, finished.id == id else { return }
        flight = nil
        let authorization: Result<FigmaAuthentication, Error>
        switch result {
        case .success(let tokens):
            if tokens.expiresAt.timeIntervalSince(now()) <= 0 {
                authorization = .failure(FigmaAuthenticationError.invalidRefreshedAuthorization)
            } else if case .oauth(_, let kind, let refresh) = state {
                state = .oauth(tokens, kind, refresh)
                authorization = .success(.oauth(accessToken: tokens.accessToken, appKind: kind))
            } else { authorization = .failure(CancellationError()) }
        case .failure(let error): authorization = .failure(error)
        }
        for waiter in finished.waiters.values { waiter.resume(with: authorization) }
    }
}
