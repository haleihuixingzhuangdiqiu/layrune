import Foundation
import CryptoKit
import Security

public enum FigmaOAuthAppKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case publicApp = "public", privateApp = "private"
    public var id: String { rawValue }
}

/// Public deployment configuration only. A client secret must never be stored in the Mac app.
public struct FigmaOAuthConfiguration: Codable, Equatable, Sendable {
    public let clientID: String
    public let brokerBaseURL: URL
    public let figmaRedirectURL: URL
    public let appKind: FigmaOAuthAppKind
    public static let desktopCallbackURL = URL(string: "figman://oauth/callback")!

    public init(clientID: String, brokerBaseURL: URL, figmaRedirectURL: URL, appKind: FigmaOAuthAppKind) throws {
        guard Self.identifier(clientID, limit: 256), Self.safeHTTPS(brokerBaseURL), Self.safeHTTPS(figmaRedirectURL) else {
            throw FigmaOAuthError.invalidConfiguration
        }
        self.clientID = clientID; self.brokerBaseURL = brokerBaseURL
        self.figmaRedirectURL = figmaRedirectURL; self.appKind = appKind
    }

    private enum CodingKeys: String, CodingKey { case clientID, brokerBaseURL, figmaRedirectURL, appKind }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(clientID: values.decode(String.self, forKey: .clientID),
                      brokerBaseURL: values.decode(URL.self, forKey: .brokerBaseURL),
                      figmaRedirectURL: values.decode(URL.self, forKey: .figmaRedirectURL),
                      appKind: values.decode(FigmaOAuthAppKind.self, forKey: .appKind))
    }

    public var scopes: [String] {
        let common = ["current_user:read", "file_content:read", "file_metadata:read"]
        return appKind == .privateApp ? common + ["folders:read"] : common
    }

    private static func safeHTTPS(_ url: URL) -> Bool {
        guard let value = URLComponents(url: url, resolvingAgainstBaseURL: false),
              value.scheme == "https", let host = value.host, !host.isEmpty,
              value.user == nil, value.password == nil, value.query == nil, value.fragment == nil,
              value.port == nil || value.port == 443, url.absoluteString.utf8.count <= 2048,
              !value.percentEncodedPath.contains("%"), !value.path.contains("\\"),
              !value.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { return false }
        return true
    }

    fileprivate static func identifier(_ value: String, limit: Int) -> Bool {
        !value.isEmpty && value.utf8.count <= limit && value.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }
}

/// Verifier stays in memory until callback exchange. Only state and S256 challenge enter the browser.
public struct FigmaOAuthAttempt: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let configuration: FigmaOAuthConfiguration
    public let state: String
    public let authorizationURL: URL
    public let expiresAt: Date
    fileprivate let codeVerifier: String
    private let createdAt: Date
    public var description: String { "FigmaOAuthAttempt(redacted)" }
    public var debugDescription: String { description }

    public init(configuration: FigmaOAuthConfiguration) throws {
        try self.init(configuration: configuration, now: Date(), randomBytes: Self.secureRandomBytes)
    }

    init(configuration: FigmaOAuthConfiguration, now: Date, randomBytes: (Int) throws -> Data) throws {
        let stateBytes = try randomBytes(32), verifierBytes = try randomBytes(32)
        guard stateBytes.count == 32, verifierBytes.count == 32, now.timeIntervalSince1970.isFinite else {
            throw FigmaOAuthError.randomGenerationFailed
        }
        let state = Self.base64URL(stateBytes), verifier = Self.base64URL(verifierBytes)
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        var url = URLComponents(string: "https://www.figma.com/oauth")!
        url.queryItems = [URLQueryItem(name: "client_id", value: configuration.clientID),
            URLQueryItem(name: "redirect_uri", value: configuration.figmaRedirectURL.absoluteString),
            URLQueryItem(name: "scope", value: configuration.scopes.joined(separator: " ")),
            URLQueryItem(name: "state", value: state), URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "code_challenge", value: challenge), URLQueryItem(name: "code_challenge_method", value: "S256")]
        guard let authorizationURL = url.url else { throw FigmaOAuthError.invalidConfiguration }
        self.configuration = configuration; self.state = state; self.codeVerifier = verifier
        self.authorizationURL = authorizationURL; self.createdAt = now; self.expiresAt = now.addingTimeInterval(600)
    }

    public func validateCallback(_ url: URL) throws -> String { try validateCallback(url, now: Date()) }

    func validateCallback(_ url: URL, now: Date) throws -> String {
        try validateAge(now: now)
        guard url.absoluteString.utf8.count <= 4096,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "figman", parts.host == "oauth", parts.percentEncodedPath == "/callback",
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
              let query = parts.queryItems, !query.isEmpty else { throw FigmaOAuthError.invalidCallback }
        var values = [String: String]()
        for item in query {
            guard values[item.name] == nil, let value = item.value, !value.isEmpty,
                  ["ticket", "state", "error", "error_description"].contains(item.name) else { throw FigmaOAuthError.invalidCallback }
            values[item.name] = value
        }
        guard values["state"] == state else { throw FigmaOAuthError.stateMismatch }
        if values["error"] != nil { throw FigmaOAuthError.authorizationDenied }
        guard values.count == 2, let ticket = values["ticket"], Self.validTicket(ticket) else { throw FigmaOAuthError.invalidTicket }
        return ticket
    }

    fileprivate func validateAge(now: Date) throws {
        guard now.timeIntervalSince1970.isFinite, now >= createdAt, now < expiresAt else { throw FigmaOAuthError.attemptExpired }
    }
    fileprivate static func validTicket(_ ticket: String) -> Bool {
        ticket.utf8.count >= 16 && FigmaOAuthConfiguration.identifier(ticket, limit: 2048)
    }
    private static func secureRandomBytes(_ count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else { throw FigmaOAuthError.randomGenerationFailed }
        return Data(bytes)
    }
    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

/// Contains credentials: persist only in Keychain. String/debug formatting never reveals them.
public struct FigmaOAuthTokens: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let accessToken: String
    public let refreshToken: String
    public let expiresAt: Date
    public var isExpired: Bool { expiresAt <= Date() }
    public var description: String { "FigmaOAuthTokens(redacted)" }
    public var debugDescription: String { description }

    public init(accessToken: String, refreshToken: String, expiresAt: Date) throws {
        guard Self.validToken(accessToken), Self.validToken(refreshToken),
              expiresAt.timeIntervalSince1970.isFinite, expiresAt.timeIntervalSince1970 > 0 else { throw FigmaOAuthError.invalidTokenResponse }
        self.accessToken = accessToken; self.refreshToken = refreshToken; self.expiresAt = expiresAt
    }
    private enum CodingKeys: String, CodingKey { case accessToken, refreshToken, expiresAt }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(accessToken: values.decode(String.self, forKey: .accessToken),
                      refreshToken: values.decode(String.self, forKey: .refreshToken),
                      expiresAt: values.decode(Date.self, forKey: .expiresAt))
    }
    fileprivate static func validToken(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 4096 && value.utf8.allSatisfy { (33...126).contains($0) }
    }
}

public enum FigmaOAuthError: Error, LocalizedError, Equatable, Sendable {
    case invalidConfiguration, randomGenerationFailed, invalidCallback, stateMismatch, attemptExpired
    case authorizationDenied, invalidTicket, attemptAlreadyUsed, configurationMismatch, invalidTokenResponse
    case responseTooLarge, redirectRejected, unauthorized, rateLimited, brokerRejected(Int), network

    public var errorDescription: String? {
        switch self {
        case .invalidConfiguration: return L10n.tr("Figma 浏览器登录尚未配置完整；请使用可信 HTTPS 授权服务和已登记的回调地址。", "Figma browser sign-in is not fully configured. Use a trusted HTTPS authorization service and a registered callback URL.")
        case .randomGenerationFailed: return L10n.tr("未能安全建立登录会话，请重新发起登录。", "A secure sign-in session could not be created. Start sign-in again.")
        case .invalidCallback, .stateMismatch: return L10n.tr("登录回调与本次请求不匹配，已拒绝接收。请重新发起登录。", "The sign-in callback does not match this request and was rejected. Start sign-in again.")
        case .attemptExpired: return L10n.tr("本次登录已过期，请重新发起登录。", "This sign-in attempt expired. Start again.")
        case .authorizationDenied: return L10n.tr("Figma 授权未完成，已有连接保持不变。", "Figma authorization did not finish. The existing connection is unchanged.")
        case .invalidTicket, .attemptAlreadyUsed: return L10n.tr("本次登录凭证无效或已使用，请重新发起登录。", "This sign-in ticket is invalid or already used. Start sign-in again.")
        case .configurationMismatch: return L10n.tr("授权服务配置已改变，请重新登录；旧凭据不会发送到新的服务。", "The authorization service configuration changed. Sign in again. Existing credentials will not be sent to the new service.")
        case .invalidTokenResponse: return L10n.tr("授权服务返回的凭据无效，本次连接未保存。", "The authorization service returned invalid credentials. This connection was not saved.")
        case .responseTooLarge: return L10n.tr("授权服务响应超出安全大小限制，本次连接已停止。", "The authorization response exceeded the safe size limit. This connection stopped.")
        case .redirectRejected: return L10n.tr("授权服务试图跳转到其他地址，已停止请求以保护凭据。", "The authorization service tried to redirect. The request stopped to protect credentials.")
        case .unauthorized: return L10n.tr("Figma 登录已失效或未获授权，请重新登录。", "Figma sign-in expired or was not authorized. Sign in again.")
        case .rateLimited: return L10n.tr("授权服务请求过于频繁，请稍后重试。", "Too many authorization requests. Try again later.")
        case .brokerRejected(let status): return L10n.tr("授权服务未完成请求（HTTP \(status)），请稍后重新登录。", "The authorization service did not complete the request (HTTP \(status)). Sign in again later.")
        case .network: return L10n.tr("无法连接授权服务，请检查网络后重试。", "Could not connect to the authorization service. Check your network and retry.")
        }
    }
}

/// The trusted HTTPS broker owns the Figma client secret. The Mac never receives or sends it.
public actor FigmaOAuthBrokerClient {
    private let configuration: FigmaOAuthConfiguration
    private let sessionConfiguration: URLSessionConfiguration
    private let now: @Sendable () -> Date
    private var attemptedStates: [String: Date] = [:]

    public init(configuration: FigmaOAuthConfiguration) {
        self.configuration = configuration; self.sessionConfiguration = Self.privateSessionConfiguration(); self.now = { Date() }
    }
    init(configuration: FigmaOAuthConfiguration, sessionConfiguration: URLSessionConfiguration, now: @escaping @Sendable () -> Date) {
        self.configuration = configuration
        self.sessionConfiguration = Self.privateSessionConfiguration(copying: sessionConfiguration)
        self.now = now
    }

    public func exchange(ticket: String, attempt: FigmaOAuthAttempt) async throws -> FigmaOAuthTokens {
        try Task.checkCancellation()
        guard attempt.configuration == configuration else { throw FigmaOAuthError.configurationMismatch }
        let current = now(); try attempt.validateAge(now: current)
        guard FigmaOAuthAttempt.validTicket(ticket) else { throw FigmaOAuthError.invalidTicket }
        attemptedStates = attemptedStates.filter { $0.value > current }
        guard attemptedStates[attempt.state] == nil else { throw FigmaOAuthError.attemptAlreadyUsed }
        attemptedStates[attempt.state] = attempt.expiresAt
        let body = ["ticket": ticket, "state": attempt.state, "code_verifier": attempt.codeVerifier,
                    "redirect_uri": configuration.figmaRedirectURL.absoluteString]
        return try await request(route: "exchange", body: body, previousRefreshToken: nil)
    }

    public func refresh(refreshToken: String) async throws -> FigmaOAuthTokens {
        try Task.checkCancellation()
        guard FigmaOAuthTokens.validToken(refreshToken) else { throw FigmaOAuthError.invalidTokenResponse }
        return try await request(route: "refresh", body: ["refresh_token": refreshToken], previousRefreshToken: refreshToken)
    }

    private func request(route: String, body: [String: String], previousRefreshToken: String?) async throws -> FigmaOAuthTokens {
        let endpoint = configuration.brokerBaseURL.appendingPathComponent("v1/oauth/figma").appendingPathComponent(route)
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 25)
        request.httpMethod = "POST"; request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let transfer = FigmaOAuthTransfer(configuration: sessionConfiguration, expectedURL: endpoint)
        let data = try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            return try await transfer.perform(request)
        }, onCancel: { transfer.cancel() })
        try Task.checkCancellation()
        return try Self.decodeTokens(data, previousRefreshToken: previousRefreshToken, now: now())
    }

    static func decodeTokens(_ data: Data, previousRefreshToken: String?, now: Date) throws -> FigmaOAuthTokens {
        struct Response: Decodable {
            let access_token: String
            let token_type: String
            let expires_in: Double
            let refresh_token: String?
        }
        guard data.count <= FigmaOAuthTransfer.maximumBytes,
              let response = try? JSONDecoder().decode(Response.self, from: data),
              response.token_type.lowercased() == "bearer", response.expires_in.isFinite,
              response.expires_in > 0, response.expires_in <= 366 * 24 * 60 * 60,
              let refresh = response.refresh_token ?? previousRefreshToken,
              now.timeIntervalSince1970.isFinite else { throw FigmaOAuthError.invalidTokenResponse }
        return try FigmaOAuthTokens(accessToken: response.access_token, refreshToken: refresh,
                                    expiresAt: now.addingTimeInterval(response.expires_in))
    }

    static func privateSessionConfiguration(copying input: URLSessionConfiguration? = nil) -> URLSessionConfiguration {
        let result = (input?.copy() as? URLSessionConfiguration) ?? .ephemeral
        result.urlCache = nil; result.httpCookieStorage = nil; result.urlCredentialStorage = nil
        result.httpShouldSetCookies = false; result.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        result.timeoutIntervalForRequest = 25; result.timeoutIntervalForResource = 30
        result.waitsForConnectivity = false; result.httpMaximumConnectionsPerHost = 2
        return result
    }
}

/// Per-request bounded transport. No disk cache, cookies, redirects, or raw server errors escape it.
private final class FigmaOAuthTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let maximumBytes = 64 * 1024
    private let configuration: URLSessionConfiguration
    private let expectedURL: URL
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, Error>?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var bytes = Data()
    private var completed = false
    private var cancelled = false

    init(configuration: URLSessionConfiguration, expectedURL: URL) {
        self.configuration = configuration; self.expectedURL = expectedURL
    }

    func perform(_ request: URLRequest) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if cancelled { lock.unlock(); continuation.resume(throwing: CancellationError()); return }
            self.continuation = continuation
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
            self.session = session
            let task = session.dataTask(with: request); self.task = task
            lock.unlock(); task.resume()
        }
    }

    func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
        finish(.failure(CancellationError()))
    }

    private func finish(_ result: Result<Data, Error>) {
        lock.lock()
        guard !completed else { lock.unlock(); return }
        completed = true
        let continuation = self.continuation; self.continuation = nil
        let session = self.session; self.session = nil; self.task = nil
        bytes.removeAll(); lock.unlock()
        session?.invalidateAndCancel(); continuation?.resume(with: result)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil); finish(.failure(FigmaOAuthError.redirectRejected))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completionHandler(.performDefaultHandling, nil)
        } else { completionHandler(.cancelAuthenticationChallenge, nil) }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let response = response as? HTTPURLResponse, response.url == expectedURL else {
            completionHandler(.cancel); finish(.failure(FigmaOAuthError.invalidTokenResponse)); return
        }
        let error: FigmaOAuthError?
        switch response.statusCode {
        case 200: error = nil
        case 300..<400: error = .redirectRejected
        case 401, 403: error = .unauthorized
        case 429: error = .rateLimited
        default: error = .brokerRejected(response.statusCode)
        }
        if let error { completionHandler(.cancel); finish(.failure(error)); return }
        guard response.mimeType?.lowercased() == "application/json" else {
            completionHandler(.cancel); finish(.failure(FigmaOAuthError.invalidTokenResponse)); return
        }
        guard response.expectedContentLength <= Int64(Self.maximumBytes) else {
            completionHandler(.cancel); finish(.failure(FigmaOAuthError.responseTooLarge)); return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard !completed else { lock.unlock(); return }
        guard data.count <= Self.maximumBytes - bytes.count else {
            lock.unlock(); finish(.failure(FigmaOAuthError.responseTooLarge)); return
        }
        bytes.append(data); lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock(); let data = bytes; let cancelled = self.cancelled; lock.unlock()
        if cancelled { finish(.failure(CancellationError())) }
        else if error != nil { finish(.failure(FigmaOAuthError.network)) }
        else { finish(.success(data)) }
    }
}
