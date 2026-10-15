import Foundation

/// Public endpoint only. Credentials are never accepted in URLs or configuration files.
public struct PlatformConfiguration: Equatable, Sendable {
    public let serviceURL: URL
    public let allowsLocalTest: Bool
    public init(serviceURL: URL, allowsLocalTest: Bool = false) throws {
        guard let parts = URLComponents(url: serviceURL, resolvingAgainstBaseURL: false),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, parts.path.isEmpty || parts.path == "/",
              !(parts.percentEncodedHost ?? "").contains("%"), serviceURL.absoluteString.count < 2048 else { throw PlatformError.invalidConfiguration }
        let secure = parts.scheme == "https" && (parts.port == nil || parts.port == 443)
        let local = allowsLocalTest && parts.scheme == "http" && ["127.0.0.1", "localhost"].contains(host)
        guard secure || local else { throw PlatformError.invalidConfiguration }
        var canonical = parts; canonical.path = ""
        self.serviceURL = canonical.url!; self.allowsLocalTest = allowsLocalTest
    }
}

public enum PlatformFeature: String, Codable, Sendable { case aiExport = "ai_export", codexHandoff = "codex_handoff", cloudSync = "cloud_sync" }
public struct PlatformUser: Codable, Equatable, Sendable { public let id: String; public let email: String; public let role: String }
public struct PlatformEntitlement: Codable, Equatable, Sendable {
    public let environment: String
    public let serverTime: String
    public let trialStartedAt: String
    public let trialEndsAt: String
    public let state: String
    public let canUseProtectedFeatures: Bool
    public let paidUntil: String?
    public let simulationEnabled: Bool
    public var allowsProtectedUsage: Bool {
        guard canUseProtectedFeatures, let server = Self.date(serverTime) else { return false }
        switch state { case "trial": return Self.date(trialEndsAt).map { $0 > server } ?? false
        case "active": return paidUntil.flatMap(Self.date).map { $0 > server } ?? false
        default: return false }
    }
    public static func date(_ value: String) -> Date? {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }
}
public struct PlatformAccount: Codable, Sendable { public let user: PlatformUser; public let entitlement: PlatformEntitlement; public init(user: PlatformUser, entitlement: PlatformEntitlement) { self.user=user; self.entitlement=entitlement } }
public struct PlatformSignIn: Decodable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let token: String; public let user: PlatformUser; public let entitlement: PlatformEntitlement
    public var description: String { "PlatformSignIn(redacted)" }
    public var debugDescription: String { description }
}
public struct PlatformOrder: Codable, Equatable, Identifiable, Sendable {
    public let id: String; public let status: String; public let kind: String; public let environment: String
    public let amountMinor: Int; public let currency: String; public let accessDays: Int
    public let createdAt: String; public let confirmedAt: String?
}
public struct PlatformPaymentResult: Decodable, Sendable { public let order: PlatformOrder; public let entitlement: PlatformEntitlement }
public struct PlatformReceipt: Decodable, Sendable { public let id: String; public let replayed: Bool }
private struct PlatformOrderResponse: Decodable { let order: PlatformOrder }
private struct PlatformAuthorization: Decodable { let allowed: Bool; let feature: String; let entitlement: PlatformEntitlement }
private struct PlatformEmpty: Decodable { }
private struct PlatformErrorBody: Decodable { struct Detail: Decodable { let code: String }; let error: Detail; let entitlement: PlatformEntitlement? }

public enum PlatformError: Error, LocalizedError, Equatable, Sendable {
    case invalidConfiguration, notConfigured, signInRequired, trialExpired, forbidden, invalidCredentials, accountExists
    case registrationUnavailable, simulationDisabled, invalidInput, conflict, rateLimited, responseInvalid, redirectRejected, network, feedbackStorage, server(Int)
    public var errorDescription: String? {
        switch self {
        case .invalidConfiguration: return L10n.tr("账户服务地址无效。正式服务需 HTTPS；本地测试只允许明确配置的回环地址。", "Invalid account service URL. Production requires HTTPS; local testing requires an explicit loopback configuration.")
        case .notConfigured: return L10n.tr("尚未配置账户服务。当前无法验证试用或执行受限功能；本地已有资料仍可浏览。", "Account service is not configured. Trial access and protected actions cannot be verified; existing local materials remain available.")
        case .signInRequired: return L10n.tr("请先登录 Layrune 账户。", "Sign in to your Layrune account first.")
        case .trialExpired: return L10n.tr("试用已结束。请在账户页面确认模拟付款后继续。", "Your trial has ended. Confirm a simulated payment in Account to continue.")
        case .forbidden: return L10n.tr("此账户没有执行该操作的权限。", "This account does not have permission for this action.")
        case .invalidCredentials: return L10n.tr("邮箱或密码不正确。", "Email or password is incorrect.")
        case .accountExists: return L10n.tr("此邮箱已注册，请登录。", "This email is already registered. Please sign in.")
        case .registrationUnavailable: return L10n.tr("此服务暂未开放注册。", "Registration is not available on this service.")
        case .simulationDisabled: return L10n.tr("此服务未启用模拟支付。", "Simulated payments are not enabled on this service.")
        case .invalidInput: return L10n.tr("请检查输入内容后重试。", "Check your input and try again.")
        case .conflict: return L10n.tr("重试内容与原请求不一致，已停止提交。", "The retry differs from the original request. Submission stopped.")
        case .rateLimited: return L10n.tr("请求过于频繁，请稍后重试。", "Too many requests. Please try again later.")
        case .responseInvalid: return L10n.tr("账户服务返回的数据无效，未授予本地权限。", "The account service returned invalid data. No local access was granted.")
        case .redirectRejected: return L10n.tr("账户服务试图重定向，已停止以保护凭据。", "The account service tried to redirect. The request stopped to protect credentials.")
        case .network: return L10n.tr("无法连接账户服务，请重试。反馈仍保存在待提交列表。", "Could not connect to the account service. Please retry; pending feedback is retained.")
        case .feedbackStorage: return L10n.tr("待提交反馈未能保存。原记录保留，请检查磁盘空间或反馈队列容量后重试。", "Pending feedback could not be saved. Existing records are preserved; check disk space or queue capacity and retry.")
        case .server(let status): return L10n.tr("账户服务暂时不可用（HTTP \(status)）。", "Account service is temporarily unavailable (HTTP \(status)).")
        }
    }
}

public actor PlatformClient {
    public let configuration: PlatformConfiguration
    private let sessionConfiguration: URLSessionConfiguration
    public init(configuration: PlatformConfiguration, sessionConfiguration: URLSessionConfiguration = .ephemeral) {
        self.configuration = configuration
        let config = sessionConfiguration.copy() as! URLSessionConfiguration
        config.urlCache = nil; config.httpCookieStorage = nil; config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 20; config.timeoutIntervalForResource = 30; config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        self.sessionConfiguration = config
    }
    public func signIn(email: String, password: String, register: Bool) async throws -> PlatformSignIn {
        guard !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !password.isEmpty, password.count <= 128,
              !register || password.count >= 12 else { throw PlatformError.invalidInput }
        let result: PlatformSignIn = try await request(register ? "/api/auth/register" : "/api/auth/login", body: ["email":email,"password":password])
        guard !result.token.isEmpty, result.token.count <= 4096, result.token.utf8.allSatisfy({ (33...126).contains($0) }) else { throw PlatformError.responseInvalid }
        return result
    }
    public func me(token: String) async throws -> PlatformAccount { try await request("/api/me", token: token) }
    public func entitlement(token: String) async throws -> PlatformEntitlement { try await request("/api/entitlements", token: token) }
    public func logout(token: String) async throws { let _: PlatformEmpty = try await request("/api/auth/logout", token: token, body: [:]) }
    public func authorize(_ feature: PlatformFeature, token: String) async throws -> PlatformEntitlement {
        let value: PlatformAuthorization = try await request("/api/actions/authorize", token: token, body: ["feature":feature.rawValue])
        guard value.allowed, value.feature == feature.rawValue, value.entitlement.allowsProtectedUsage else { throw PlatformError.trialExpired }
        return value.entitlement
    }
    public func createOrder(token: String, idempotencyKey: String) async throws -> PlatformOrder {
        let value: PlatformOrderResponse = try await request("/api/orders", token: token, body: ["idempotencyKey":idempotencyKey])
        guard value.order.kind == "simulated", value.order.amountMinor == 0, UUID(uuidString: value.order.id) != nil else { throw PlatformError.responseInvalid }
        return value.order
    }
    /// Call only for the final explicit confirmation, never when presenting the sheet.
    public func confirmOrder(_ order: PlatformOrder, token: String, idempotencyKey: String) async throws -> PlatformPaymentResult {
        guard order.kind == "simulated", order.amountMinor == 0, UUID(uuidString: order.id) != nil else { throw PlatformError.invalidInput }
        let value: PlatformPaymentResult = try await request("/api/orders/\(order.id)/confirm", token: token, body: ["idempotencyKey":idempotencyKey,"confirmSimulation":true])
        guard value.order.id == order.id, value.order.kind == "simulated", value.order.status == "confirmed", value.order.amountMinor == 0 else { throw PlatformError.responseInvalid }
        return value
    }
    public func feedback(token: String, idempotencyKey: String, message: String) async throws -> PlatformReceipt {
        let clean = try PlatformFeedbackText.validated(message)
        return try await request("/api/feedback", token: token, body: ["idempotencyKey":idempotencyKey,"message":clean,"source":"app"])
    }
    public func launch(token: String, idempotencyKey: String) async throws -> PlatformReceipt {
        try await request("/api/events/launch", token: token, body: ["idempotencyKey":idempotencyKey,"source":"app"])
    }
    private func request<T: Decodable>(_ path: String, token: String? = nil, body: [String: Any]? = nil) async throws -> T {
        let url = configuration.serviceURL.appendingPathComponent(path)
        var request = URLRequest(url: url); request.httpMethod = body == nil ? "GET" : "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { guard !token.isEmpty, token.utf8.count <= 4096, token.utf8.allSatisfy({ (33...126).contains($0) }) else { throw PlatformError.signInRequired }; request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body); request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let transfer = PlatformTransfer(configuration: sessionConfiguration, expectedURL: url)
        let (data,status): (Data,Int)
        do { (data,status) = try await withTaskCancellationHandler(operation: { try await transfer.perform(request) }, onCancel: { transfer.cancel() }) }
        catch let error as PlatformError { throw error } catch is CancellationError { throw CancellationError() } catch { throw PlatformError.network }
        guard (200..<300).contains(status) else {
            let code = (try? JSONDecoder().decode(PlatformErrorBody.self, from: data))?.error.code
            switch code {
            case "trial_expired": throw PlatformError.trialExpired
            case "invalid_credentials": throw PlatformError.invalidCredentials
            case "account_exists": throw PlatformError.accountExists
            case "registration_unavailable": throw PlatformError.registrationUnavailable
            case "simulation_disabled": throw PlatformError.simulationDisabled
            case "conflict": throw PlatformError.conflict
            default: switch status { case 400,413: throw PlatformError.invalidInput; case 401: throw PlatformError.signInRequired; case 402: throw PlatformError.trialExpired; case 403: throw PlatformError.forbidden; case 409: throw PlatformError.conflict; case 429: throw PlatformError.rateLimited; default: throw PlatformError.server(status) }
            }
        }
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw PlatformError.responseInvalid }
    }
}

private final class PlatformTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let configuration: URLSessionConfiguration; private let expectedURL: URL
    private let lock=NSLock(); private var continuation: CheckedContinuation<(Data,Int),Error>?
    private var session: URLSession?; private var bytes=Data(); private var status=0; private var completed=false; private var cancelled=false
    init(configuration: URLSessionConfiguration, expectedURL: URL) { self.configuration=configuration; self.expectedURL=expectedURL }
    func perform(_ request: URLRequest) async throws -> (Data,Int) {
        try await withCheckedThrowingContinuation { next in
            lock.lock(); if cancelled { lock.unlock(); next.resume(throwing: CancellationError()); return }; continuation=next
            let session=URLSession(configuration:configuration,delegate:self,delegateQueue:nil); self.session=session
            let task=session.dataTask(with:request); lock.unlock(); task.resume()
        }
    }
    func cancel() { lock.lock(); cancelled=true; lock.unlock(); finish(.failure(CancellationError())) }
    private func finish(_ result: Result<(Data,Int),Error>) { lock.lock();guard !completed else{lock.unlock();return};completed=true;let continuation=self.continuation;self.continuation=nil;let session=self.session;self.session=nil;bytes.removeAll();lock.unlock();session?.invalidateAndCancel();continuation?.resume(with:result) }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil);finish(.failure(PlatformError.redirectRejected)) }
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition,URLCredential?)->Void) { completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust ? .performDefaultHandling : .cancelAuthenticationChallenge,nil) }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition)->Void) {
        guard let response=response as? HTTPURLResponse,response.url == expectedURL,response.mimeType == "application/json",response.expectedContentLength<=262144 else {completionHandler(.cancel);finish(.failure(PlatformError.responseInvalid));return}
        guard !(300..<400).contains(response.statusCode) else {completionHandler(.cancel);finish(.failure(PlatformError.redirectRejected));return}
        lock.lock();status=response.statusCode;lock.unlock();completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) { lock.lock();guard !completed else{lock.unlock();return};guard bytes.count+data.count<=262144 else{lock.unlock();finish(.failure(PlatformError.responseInvalid));return};bytes.append(data);lock.unlock() }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) { if let error {finish(.failure(error));return};lock.lock();let data=bytes,code=status;lock.unlock();finish(.success((data,code))) }
}

/// Feedback only: 1...4000 Unicode scalar values after ECMAScript-compatible trim.
/// A composed emoji/combining sequence can contain multiple scalar values. Password rules are independent.
public enum PlatformFeedbackText {
    public static let maximumCount = 4000
    private static let boundaryWhitespace = CharacterSet(charactersIn: "\u{0009}\u{000A}\u{000B}\u{000C}\u{000D}\u{0020}\u{00A0}\u{1680}\u{2000}\u{2001}\u{2002}\u{2003}\u{2004}\u{2005}\u{2006}\u{2007}\u{2008}\u{2009}\u{200A}\u{2028}\u{2029}\u{202F}\u{205F}\u{3000}\u{FEFF}")
    public static func normalized(_ value: String) -> String { value.trimmingCharacters(in: boundaryWhitespace) }
    public static func count(_ value: String) -> Int { normalized(value).unicodeScalars.count }
    public static func isValid(_ value: String) -> Bool { (1...maximumCount).contains(count(value)) }
    public static func validated(_ value: String) throws -> String {
        let clean = normalized(value)
        guard (1...maximumCount).contains(clean.unicodeScalars.count) else { throw PlatformError.invalidInput }
        return clean
    }
}

public enum PlatformFeedbackFailure: String, Codable, Sendable {
    case invalidInput, conflict
    public var description: String {
        switch self {
        case .invalidInput: return L10n.tr("内容不符合提交规则。请编辑后重试；原内容会保留。", "This content was rejected. Edit it and retry; the original is retained.")
        case .conflict: return L10n.tr("这条反馈与之前提交的内容冲突。请修改后再试，原内容保留。", "This feedback conflicts with an earlier submission. Edit it and retry; the original is retained.")
        }
    }
    public static func permanent(_ error: Error) -> Self? {
        switch error as? PlatformError {
        case .invalidInput, .server(400), .server(413), .server(422): return .invalidInput
        case .conflict, .server(409): return .conflict
        default: return nil
        }
    }
}
public struct PlatformFeedbackRevision: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let message: String
    public let failure: PlatformFeedbackFailure
}
public struct PendingPlatformFeedback: Codable, Equatable, Identifiable, Sendable {
    public let id: String; public let serviceOrigin: String; public let userID: String; public let message: String
    public var failure: PlatformFeedbackFailure?
    public var revisions: [PlatformFeedbackRevision]?
    public var delivered: Bool?
    public init(serviceOrigin: String, userID: String, message: String, id: String = UUID().uuidString) { self.id=id;self.serviceOrigin=serviceOrigin;self.userID=userID;self.message=message }
}
public struct PlatformFeedbackRetryResult: Sendable {
    public var sentCount = 0
    public var rejectedCount = 0
    public var pausedError: PlatformError?
    public var cancelled = false
}
/// Outbox is separate from disposable cache and scoped to the signed-in user and service.
public actor PlatformFeedbackOutbox {
    private let url: URL
    public init(url: URL) { self.url=url }
    public func items(serviceOrigin: String, userID: String) throws -> [PendingPlatformFeedback] { try all().filter { $0.serviceOrigin == serviceOrigin && $0.userID == userID && $0.delivered != true } }
    public func history(serviceOrigin: String, userID: String) throws -> [PendingPlatformFeedback] { try all().filter { $0.serviceOrigin == serviceOrigin && $0.userID == userID && $0.delivered == true } }
    public func append(_ item: PendingPlatformFeedback) throws {
        _ = try PlatformFeedbackText.validated(item.message)
        var items=try all();if let existing=items.first(where:{$0.id==item.id}) {guard existing==item else{throw PlatformError.conflict};return}
        guard items.count<1000 else{throw PlatformError.feedbackStorage};items.append(item);try save(items)
    }
    public func remove(_ id: String) throws { try save(all().filter{$0.id != id}) }
    /// Only a definitively rejected item can be edited. A network-unknown item must retry its original key.
    @discardableResult public func editRejected(_ id: String, serviceOrigin: String, userID: String, message: String) throws -> PendingPlatformFeedback {
        let clean = try PlatformFeedbackText.validated(message)
        var items = try all()
        guard let index = items.firstIndex(where: { $0.id == id && $0.serviceOrigin == serviceOrigin && $0.userID == userID }), let failure = items[index].failure else { throw PlatformError.conflict }
        let original = items[index]
        var revisions = original.revisions ?? []
        let revision = PlatformFeedbackRevision(id:original.id,message:original.message,failure:failure)
        if !revisions.contains(revision) { revisions.append(revision) }
        // Canonically equivalent strings may have different scalar counts and HTTP bodies.
        if original.message.utf8.elementsEqual(clean.utf8) { items[index].failure = nil;items[index].revisions = revisions }
        else {
            var replacement = PendingPlatformFeedback(serviceOrigin:serviceOrigin,userID:userID,message:clean)
            replacement.revisions = revisions
            items[index] = replacement
        }
        try save(items);return items[index]
    }
    /// A permanent item rejection cannot starve following items. Session, rate, transport, and storage failures pause.
    public func retry(serviceOrigin: String, userID: String, send: @Sendable (PendingPlatformFeedback) async throws -> Void) async -> PlatformFeedbackRetryResult {
        var result = PlatformFeedbackRetryResult()
        do {
            let pending = try items(serviceOrigin:serviceOrigin,userID:userID)
            for item in pending where item.failure == nil {
                if Task.isCancelled { result.cancelled = true;break }
                do {
                    _ = try PlatformFeedbackText.validated(item.message)
                    try await send(item)
                } catch is CancellationError { result.cancelled = true;break }
                catch {
                    if let failure = PlatformFeedbackFailure.permanent(error) {
                        var current = try all()
                        if let index = current.firstIndex(where: { $0.id == item.id && $0.serviceOrigin == serviceOrigin && $0.userID == userID }) { current[index].failure = failure;try save(current) }
                        result.rejectedCount += 1;continue
                    }
                    result.pausedError = error as? PlatformError ?? .network;break
                }
                // Keep the same key if removal fails after the server accepted the item.
                do {
                    var current = try all()
                    if let index = current.firstIndex(where: { $0.id == item.id && $0.serviceOrigin == serviceOrigin && $0.userID == userID }) {
                        if current[index].revisions?.isEmpty == false { current[index].delivered = true }
                        else { current.remove(at:index) }
                        try save(current)
                    }
                } catch { result.pausedError = .feedbackStorage;break }
                result.sentCount += 1
            }
        } catch { result.pausedError = .feedbackStorage }
        return result
    }
    private func all() throws -> [PendingPlatformFeedback] {guard FileManager.default.fileExists(atPath:url.path) else{return []};let data=try Data(contentsOf:url);guard data.count<=8*1024*1024 else{throw PlatformError.invalidInput};return try JSONDecoder().decode([PendingPlatformFeedback].self,from:data) }
    private func save(_ items: [PendingPlatformFeedback]) throws {let data=try JSONEncoder().encode(items);guard data.count<=8*1024*1024 else{throw PlatformError.feedbackStorage};try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700]);try data.write(to:url,options:.atomic);try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path) }
}
