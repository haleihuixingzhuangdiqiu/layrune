import Foundation

public struct FigmaUser: Codable, Equatable, Sendable {
    public let id: String
    public let handle: String

    public init(id: String, handle: String) {
        self.id = id
        self.handle = handle
    }

    private enum CodingKeys: String, CodingKey { case id, handle }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let value = try? container.decode(String.self, forKey: .id) {
            id = value
        } else {
            id = String(try container.decode(Int64.self, forKey: .id))
        }
        let suppliedHandle = try container.decodeIfPresent(String.self, forKey: .handle)
        handle = suppliedHandle?.isEmpty == false ? suppliedHandle! : L10n.tr("Figma 用户", "Figma user")
    }
}

public struct FigmaFileReference: Codable, Identifiable, Equatable, Sendable {
    public var id: String { key }
    public let key: String
    public let name: String

    public init(key: String, name: String) {
        self.key = key
        self.name = name
    }
}

/// GET /v1/files/:key/meta returns these fields under `file`, without the document tree.
/// Missing versions are not evidence that cached content is current.
public struct FigmaFileMetadata: Decodable, Equatable, Sendable {
    public let name: String
    public let version: String?
    public let lastTouchedAt: String?
    public let folderName: String?
    public let editorType: String?
    private enum CodingKeys: String, CodingKey {
        case name, version, editorType
        case lastTouchedAt = "last_touched_at", folderName = "folder_name"
    }
}

/// Contains transfer measurements only: never URLs, credentials, or response bodies.
/// Callbacks may run off the main actor. A missing total must not be shown as a percentage.
public enum FigmaRequestProgress: Equatable, Sendable {
    case waitingForResponse
    case downloading(bytes: Int64, total: Int64?)
}

public enum FigmaLocation: Equatable, Sendable {
    case file(String)
    case folder(String)
    case team(String)

    /// A node-specific design URL deliberately imports the whole file.
    /// Historical "project" links identify the corresponding v2 folder.
    public static func parse(_ input: String) throws -> FigmaLocation {
        guard let components = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.scheme?.lowercased() == "https",
              ["figma.com", "www.figma.com"].contains(components.host?.lowercased() ?? ""),
              components.user == nil, components.password == nil,
              components.port == nil || components.port == 443,
              let url = components.url else { throw FigmaAPIError(kind: .invalidLocation) }
        let parts = url.path.split(separator: "/").map(String.init)
        guard let first = parts.first else { throw FigmaAPIError(kind: .invalidLocation) }
        if ["file", "design"].contains(first), parts.count >= 2 {
            let key: String
            if parts.count >= 3 && parts[2] == "branch" {
                guard parts.count >= 4 else { throw FigmaAPIError(kind: .invalidLocation) }
                key = parts[3]
            } else {
                key = parts[1]
            }
            guard safeIdentifier(key) else { throw FigmaAPIError(kind: .invalidLocation) }
            return .file(key)
        }
        guard ["files", "project", "folder", "folders", "team"].contains(first) else {
            throw FigmaAPIError(kind: .invalidLocation)
        }
        for marker in ["project", "folder", "folders", "team"] {
            if let index = parts.firstIndex(of: marker), index + 1 < parts.count {
                let id = parts[index + 1]
                guard safeIdentifier(id) else { throw FigmaAPIError(kind: .invalidLocation) }
                return marker == "team" ? .team(id) : .folder(id)
            }
        }
        throw FigmaAPIError(kind: .invalidLocation)
    }
}

public struct FigmaAPIError: Error, LocalizedError, Equatable, Sendable {
    public enum Kind: String, Sendable {
        case invalidLocation, invalidIdentifier, invalidResponse
        case unauthorized, forbidden, notFound, conflict, rateLimited, http, network
        case unsafePagination, incompleteListing, paginationLoop, publicOAuthDirectoryUnsupported
    }

    public let kind: Kind
    public let statusCode: Int?
    /// Preserve the server header for scheduling. Never automatically retry earlier.
    public let retryAfter: String?
    public let retryAt: Date?
    public let networkCode: Int?
    public let rateLimitType: FigmaRateLimitType?
    public let planTier: FigmaPlanTier?
    public let category: FigmaRequestCategory?

    public init(kind: Kind, statusCode: Int? = nil, retryAfter: String? = nil, networkCode: Int? = nil, retryAt: Date? = nil,
                rateLimitType: FigmaRateLimitType? = nil, planTier: FigmaPlanTier? = nil, category: FigmaRequestCategory? = nil) {
        self.kind = kind
        self.statusCode = statusCode
        self.retryAfter = retryAfter
        self.retryAt = retryAt
        self.networkCode = networkCode
        self.rateLimitType = rateLimitType
        self.planTier = planTier
        self.category = category
    }

    public var retryAfterSeconds: TimeInterval? {
        if let retryAt { return max(0, retryAt.timeIntervalSinceNow) }
        guard let value = retryAfter?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        if let seconds = Double(value), seconds.isFinite, seconds >= 0 { return seconds }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
        return formatter.date(from: value).map { max(0, $0.timeIntervalSinceNow) }
    }

    public var errorDescription: String? {
        switch kind {
        case .invalidLocation: return L10n.tr("请输入完整的 https://www.figma.com 文件、文件夹或团队链接。", "Enter a complete https://www.figma.com file, folder or team link.")
        case .invalidIdentifier: return L10n.tr("Figma 文件或节点标识无效。", "Invalid Figma file or node ID.")
        case .invalidResponse: return L10n.tr("Figma 返回的数据不完整或格式不符合预期，本次读取未完成。", "Figma returned incomplete or unexpected data. This read did not finish.")
        case .unauthorized: return L10n.tr("Figma 授权无效或已过期（401），请重新连接。", "Figma authorization is invalid or expired (401). Reconnect.")
        case .forbidden: return L10n.tr("Figma 拒绝访问（403）。请检查令牌有效期、文件访问权限及所需权限；目录导入需要 folders:read，且不支持公开 OAuth 应用。", "Figma denied access (403). Check token expiry, file access and required scopes. Directory imports require folders:read and are unavailable to public OAuth apps.")
        case .notFound: return L10n.tr("Figma 来源不可用（404）。可能已移除或当前账号无权访问，已有缓存应予保留。", "The Figma source is unavailable (404). It may have been removed or this account may lack access. Existing cache should be preserved.")
        case .conflict: return L10n.tr("Figma 请求发生冲突（409），不是限流或权限不足。已完成的批次保留；继续同步会重新校验远端版本。", "Figma reported a conflict (409), not rate limiting or a permission error. Completed batches are retained; resume revalidates the remote version.")
        case .rateLimited:
            if let retryAt {
                let formatter = DateFormatter(); formatter.locale = Locale(identifier: "zh_CN")
                formatter.dateFormat = "yyyy-MM-dd HH:mm:ss zzz"
                let limit = rateLimitType.map { L10n.tr("，限制类型 \($0.rawValue)", ", limit type \($0.rawValue)") } ?? ""
                let plan = planTier.map { L10n.tr("，资源方案 \($0.rawValue)", ", resource plan \($0.rawValue)") } ?? ""
                return L10n.tr("Figma 请求额度受限（429\(limit)\(plan)），最早可于 \(formatter.string(from: retryAt)) 再试。冷却期间不会继续请求，已有缓存保留。", "Figma rate limit reached (429\(limit)\(plan)). Retry no earlier than \(formatter.string(from: retryAt)). Requests pause during cooldown; existing cache is preserved.")
            }
            if let seconds = retryAfterSeconds {
                return L10n.tr("Figma 请求额度受限（429），请至少等待 \(Int(ceil(min(seconds, Double(Int.max / 2))))) 秒后再试。已有缓存应予保留。", "Figma rate limit reached (429). Wait at least \(Int(ceil(min(seconds, Double(Int.max / 2))))) seconds before retrying. Existing cache should be preserved.")
            }
            return L10n.tr("Figma 请求额度受限（429），请稍后再试。已有缓存应予保留。", "Figma rate limit reached (429). Try again later. Existing cache should be preserved.")
        case .http: return L10n.tr("Figma 请求未完成（HTTP \(statusCode ?? 0)），本次读取未保存为成功结果。", "Figma request failed (HTTP \(statusCode ?? 0)). This read was not saved as a successful result.")
        case .network:
            let code = networkCode.map { L10n.tr("（网络错误 \($0)）", " (network error \($0))") } ?? ""
            let reason: String
            switch networkCode {
            case NSURLErrorTimedOut: reason = L10n.tr("Figma 请求超时，服务器处理或数据传输未在时限内完成。", "The Figma request timed out during server processing or data transfer.")
            case NSURLErrorNetworkConnectionLost: reason = L10n.tr("下载期间网络连接中断。", "The network connection was lost during download.")
            case NSURLErrorNotConnectedToInternet: reason = L10n.tr("当前无法连接互联网，请检查网络连接。", "Internet access is unavailable. Check your connection.")
            case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: reason = L10n.tr("无法解析 Figma 服务器地址，请检查网络、DNS 或代理设置。", "Could not resolve the Figma server. Check your network, DNS or proxy settings.")
            case NSURLErrorCannotConnectToHost: reason = L10n.tr("无法连接 Figma 服务器，请检查网络或代理设置。", "Could not connect to Figma. Check your network or proxy settings.")
            case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate,
                 NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot,
                 NSURLErrorServerCertificateNotYetValid, NSURLErrorClientCertificateRejected,
                 NSURLErrorClientCertificateRequired:
                reason = L10n.tr("Figma 安全连接或证书验证失败，请检查系统时间及网络或代理设置。", "Figma’s secure connection or certificate validation failed. Check the system clock, network or proxy settings.")
            case NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff:
                reason = L10n.tr("系统限制了当前网络的数据访问，请检查网络设置。", "macOS restricted data access on this network. Check network settings.")
            default: reason = L10n.tr("无法完成 Figma 网络请求，请检查网络后重试。", "The Figma network request failed. Check your connection and retry.")
            }
            return L10n.tr("\(reason)\(code) 已有缓存保留，本次读取未保存为成功结果。", "\(reason)\(code) Existing cache is preserved; this read was not saved as a successful result.")
        case .unsafePagination: return L10n.tr("Figma 返回了不安全的分页地址，已停止读取，未向该地址发送凭据。", "Figma returned an unsafe pagination URL. Reading stopped and no credentials were sent to that address.")
        case .incompleteListing: return L10n.tr("Figma 目录尚未完整读取，本次导入未完成。", "The Figma directory has not been fully read. This import is incomplete.")
        case .paginationLoop: return L10n.tr("Figma 目录分页重复，已停止读取，本次导入未完成。", "Figma directory pagination repeated. Reading stopped and this import is incomplete.")
        case .publicOAuthDirectoryUnsupported: return L10n.tr("Figma 不向公开 OAuth 应用开放文件夹或团队目录读取。请导入单个文件链接，或改用具备 folders:read 的 PAT；未尝试旧项目接口。", "Figma does not provide folder or team directory access to public OAuth apps. Import a file link or use a PAT with folders:read. No legacy project endpoint was attempted.")
        }
    }
}

/// Read-only client. PAT uses X-Figma-Token; OAuth uses Authorization: Bearer.
/// Folder v2 API: https://developers.figma.com/docs/rest-api/folders-endpoints/
/// No documented pagination parameters exist for v2 folder endpoints today.
/// Explicit continuation links are followed defensively; an unknown continuation
/// is an incomplete import, never a successful empty/final page.
public actor FigmaAPIClient {
    private let session: URLSession
    private let policy: FigmaRequestPolicy
    private var authenticationSession: FigmaAuthenticationSession?

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpMaximumConnectionsPerHost = 8 // Match the selectable HTTP/1 parallelism; HTTP/2 streams remain server-controlled.
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 180
        session = URLSession(configuration: configuration, delegate: NoRedirectDelegate(), delegateQueue: nil)
        policy = .shared
    }

    /// Test injection has no scheduling delay or disk writes unless an explicit policy is supplied.
    init(session: URLSession, policy: FigmaRequestPolicy = FigmaRequestPolicy(minimumTier1Interval: 0)) {
        self.session = session; self.policy = policy
    }

    /// Configure once at application startup, outside individual projects and credentials.
    public func configurePolicy(directory: URL) async throws { try await policy.configure(directory: directory) }
    public func configureRequestSettings(_ settings: FigmaRequestSettings) async { await policy.updateSettings(settings) }
    public func requestDiagnostics() async -> FigmaRequestDiagnostics { await policy.snapshot() }
    public func configureAuthenticationSession(_ session: FigmaAuthenticationSession?) { authenticationSession = session }

    /// Tier 3; requires file_metadata:read. A 403 is returned normally for caller fallback.
    public func fetchMetadata(key: String, token: String) async throws -> FigmaFileMetadata {
        try checkIdentifier(key)
        let data = try await request(path: "/v1/files/\(key)/meta", token: token)
        let response: FileMetadataResponse = try decode(data)
        return response.file
    }

    public func validateToken(_ token: String) async throws -> FigmaUser {
        try await validateAuthentication(.personalAccessToken(token))
    }

    /// Validate a candidate without replacing or consulting the active session.
    public func validateAuthentication(_ authentication: FigmaAuthentication) async throws -> FigmaUser {
        let data = try await request(url: apiURL(path: "/v1/me"), token: "", authentication: authentication)
        let user: FigmaUser = try decode(data)
        guard !user.id.isEmpty else { throw FigmaAPIError(kind: .invalidResponse) }
        return user
    }

    public func files(in location: FigmaLocation, token: String) async throws -> [FigmaFileReference] {
        if let authenticationSession {
            let isDirectory: Bool
            if case .file = location { isDirectory = false } else { isDirectory = true }
            try await authenticationSession.validateSourceAccess(isDirectory: isDirectory)
        } else { _ = try KeychainCredentialStore.validatedToken(token) }
        var pending: [String]
        switch location {
        case .file(let key):
            try checkIdentifier(key)
            return [FigmaFileReference(key: key, name: key)]
        case .folder(let id):
            try checkIdentifier(id)
            pending = [id]
        case .team(let id):
            try checkIdentifier(id)
            let folders: [Folder] = try await list(path: "/v2/teams/\(id)/folders", arrayKey: "folders", token: token)
            pending = folders.map(\.id)
        }
        var visited = Set<String>()
        var keys = Set<String>()
        var result: [FigmaFileReference] = []
        var index = 0
        while index < pending.count {
            try Task.checkCancellation()
            let folder = pending[index]
            index += 1
            try checkIdentifier(folder)
            guard visited.insert(folder).inserted else { continue }
            guard visited.count <= 10_000 else { throw FigmaAPIError(kind: .incompleteListing) }
            let files: [FigmaFileReference] = try await list(path: "/v2/folders/\(folder)/files", arrayKey: "files", token: token)
            for file in files {
                try checkIdentifier(file.key)
                if keys.insert(file.key).inserted { result.append(file) }
            }
            let children: [Folder] = try await list(path: "/v2/folders/\(folder)/folders", arrayKey: "folders", token: token)
            pending.append(contentsOf: children.map(\.id))
        }
        return result
    }

    /// Deliberately excludes depth/ids filters so the importer receives a full tree.
    public func fetchFile(key: String, token: String,
                          progress: (@Sendable (FigmaRequestProgress) -> Void)? = nil) async throws -> Data {
        try checkIdentifier(key)
        return try await request(path: "/v1/files/\(key)", token: token, progress: progress, download: true)
    }

    /// A shallow manifest is not a complete snapshot. The loader must fetch all required descendants.
    public func fetchFileManifest(key: String, token: String,
                                  progress: (@Sendable (FigmaRequestProgress) -> Void)? = nil) async throws -> Data {
        try checkIdentifier(key)
        return try await request(path: "/v1/files/\(key)", query: [URLQueryItem(name: "depth", value: "2")],
                                 token: token, progress: progress, download: true)
    }

    /// Read complete subtrees from one explicitly pinned file version. Never limit descendant depth.
    public func fetchNodes(fileKey: String, nodeIDs: [String], version: String, token: String,
                           progress: (@Sendable (FigmaRequestProgress) -> Void)? = nil) async throws -> Data {
        try checkIdentifier(fileKey)
        try checkIdentifier(version)
        guard validNodeIDs(nodeIDs) else { throw FigmaAPIError(kind: .invalidIdentifier) }
        return try await request(path: "/v1/files/\(fileKey)/nodes", query: [
            URLQueryItem(name: "ids", value: nodeIDs.joined(separator: ",")),
            URLQueryItem(name: "version", value: version)
        ], token: token, progress: progress, download: true)
    }

    /// URLs are temporary. Callers may cache pixels, not this URL or credentials.
    public func imageURL(fileKey: String, nodeID: String, token: String) async throws -> URL? {
        try await imageURLs(fileKey: fileKey, nodeIDs: [nodeID], token: token)[nodeID]
    }

    /// Batch visible cards to avoid one API call per child screen.
    public func imageURLs(fileKey: String, nodeIDs: [String], scale: Double = 0.25, token: String) async throws -> [String: URL] {
        try checkIdentifier(fileKey)
        guard validNodeIDs(nodeIDs), scale.isFinite, scale >= 0.01, scale <= 4 else {
            throw FigmaAPIError(kind: .invalidIdentifier)
        }
        let data = try await request(path: "/v1/images/\(fileKey)", query: [
            URLQueryItem(name: "ids", value: nodeIDs.joined(separator: ",")),
            URLQueryItem(name: "format", value: "png"),
            URLQueryItem(name: "scale", value: String(scale))
        ], token: token)
        let response: ImagesResponse = try decode(data)
        var result: [String: URL] = [:]
        for nodeID in nodeIDs {
            guard let value = response.images[nodeID] else { throw FigmaAPIError(kind: .invalidResponse) }
            guard let value else { continue }
            guard let url = URL(string: value), url.scheme == "https", url.host != nil,
                  url.user == nil, url.password == nil else { throw FigmaAPIError(kind: .invalidResponse) }
            result[nodeID] = url
        }
        return result
    }

    private func list<Item: Decodable>(path: String, arrayKey: String, token: String) async throws -> [Item] {
        let first = try apiURL(path: path)
        var next: URL? = first
        var visited = Set<URL>()
        var items: [Item] = []
        while let url = next {
            try Task.checkCancellation()
            guard visited.insert(url).inserted else { throw FigmaAPIError(kind: .paginationLoop) }
            guard visited.count <= 1_000 else { throw FigmaAPIError(kind: .incompleteListing) }
            let data = try await request(url: url, token: token)
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let array = object[arrayKey] as? [Any],
                  let arrayData = try? JSONSerialization.data(withJSONObject: array) else {
                throw FigmaAPIError(kind: .invalidResponse)
            }
            let page: [Item] = try decode(arrayData)
            items.append(contentsOf: page)
            next = try continuation(in: object, from: url, first: first)
        }
        return items
    }

    private func continuation(in object: [String: Any], from current: URL, first: URL) throws -> URL? {
        let pagination = object["pagination"] as? [String: Any] ?? [:]
        let values = [object["next_page"], pagination["next_page"]].compactMap { $0 }.filter { !($0 is NSNull) }
        var nextValue: String?
        for value in values {
            guard let string = value as? String else { throw FigmaAPIError(kind: .incompleteListing) }
            if !string.isEmpty {
                if let existing = nextValue, existing != string { throw FigmaAPIError(kind: .incompleteListing) }
                nextValue = string
            }
        }
        if let nextValue {
            guard let next = URL(string: nextValue, relativeTo: current)?.absoluteURL,
                  isAllowedAPIURL(next), next.path == first.path, next.fragment == nil else {
                throw FigmaAPIError(kind: .unsafePagination)
            }
            return next
        }
        let hasMore = [object["has_more"], pagination["has_more"]].contains { ($0 as? Bool) == true }
        let unknownCursor = [object["next_cursor"], pagination["next_cursor"], object["nextCursor"]]
            .contains { value in
                guard let value, !(value is NSNull) else { return false }
                return (value as? String)?.isEmpty != true
            }
        guard !hasMore && !unknownCursor else { throw FigmaAPIError(kind: .incompleteListing) }
        return nil
    }

    private func request(path: String, query: [URLQueryItem] = [], token: String,
                         progress: (@Sendable (FigmaRequestProgress) -> Void)? = nil,
                         download: Bool = false) async throws -> Data {
        try await request(url: apiURL(path: path, query: query), token: token, progress: progress, download: download)
    }

    private func request(url: URL, token: String,
                         authentication: FigmaAuthentication? = nil,
                         progress: (@Sendable (FigmaRequestProgress) -> Void)? = nil,
                         download: Bool = false) async throws -> Data {
        try Task.checkCancellation()
        guard isAllowedAPIURL(url) else { throw FigmaAPIError(kind: .invalidLocation) }
        let isDirectory = url.path.hasPrefix("/v2/folders/") || url.path.hasPrefix("/v2/teams/")
        // Validate before reserving quota. The session mode check cannot trigger refresh.
        _ = try await resolveAuthentication(token: token, explicit: authentication, isDirectory: isDirectory)
        let category = FigmaRequestCategory.classify(path: url.path)
        try await policy.acquire(category: category)
        try Task.checkCancellation()
        let data: Data
        let response: URLResponse
        let downloadDelegate = download ? FigmaDownloadProgressDelegate(progress: progress) : nil
        defer { downloadDelegate?.stopReporting() }
        do {
            // A rate gate may wait longer than an access token's remaining life. Resolve again
            // immediately before dispatch, including any session clear or mode change.
            let credential = try await resolveAuthentication(token: token, explicit: authentication, isDirectory: isDirectory)
            try Task.checkCancellation()
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            credential.apply(to: &request)
            progress?(.waitingForResponse)
            if let downloadDelegate {
                let (location, downloadedResponse) = try await session.download(for: request, delegate: downloadDelegate)
                // The system-managed temporary file is consumed here and never retained in the project.
                defer { try? FileManager.default.removeItem(at: location) }
                response = downloadedResponse
                // Remember a received 429 even if the caller cancelled while this response was arriving.
                // Error bodies need not be read into memory at all.
                try await validateResponse(response, category: category)
                do { data = try Data(contentsOf: location) }
                catch { throw FigmaAPIError(kind: .invalidResponse) }
            } else {
                (data, response) = try await session.data(for: request)
                try await validateResponse(response, category: category)
            }
            try Task.checkCancellation()
            guard !data.isEmpty else { throw FigmaAPIError(kind: .invalidResponse) }
        } catch {
            let nsError = error as NSError
            let networkCode = nsError.domain == NSURLErrorDomain ? nsError.code : nil
            if Task.isCancelled || error is CancellationError || networkCode == NSURLErrorCancelled {
                await policy.finish(category: category, outcome: .cancelled)
                throw CancellationError()
            }
            await policy.finish(category: category, outcome: .failed)
            if let error = error as? FigmaAPIError { throw error }
            if let error = error as? FigmaAuthenticationError { throw error }
            if let error = error as? CredentialStoreError { throw error }
            // Do not propagate NSError.userInfo or a server body: either can contain URLs or credentials.
            throw FigmaAPIError(kind: .network, networkCode: networkCode)
        }
        await policy.finish(category: category, outcome: .succeeded)
        if let downloadDelegate {
            downloadDelegate.reportCompletion(bytes: Int64(data.count), response: response)
        } else if let progress {
            progress(.downloading(bytes: Int64(data.count), total: nil))
        }
        return data
    }

    private func resolveAuthentication(token: String, explicit: FigmaAuthentication?, isDirectory: Bool) async throws -> FigmaAuthentication {
        let authorization: FigmaAuthentication
        if let explicit { authorization = explicit }
        else if let authenticationSession {
            try await authenticationSession.validateSourceAccess(isDirectory: isDirectory)
            authorization = try await authenticationSession.currentAuthorization()
        } else { authorization = .personalAccessToken(token) }
        if isDirectory { try authorization.checkDirectoryAccess() }
        return try authorization.validated()
    }

    private func validateResponse(_ response: URLResponse, category: FigmaRequestCategory) async throws {
        guard let http = response as? HTTPURLResponse else {
            try Task.checkCancellation()
            throw FigmaAPIError(kind: .invalidResponse)
        }
        guard (200..<300).contains(http.statusCode) else {
            let kind: FigmaAPIError.Kind
            switch http.statusCode {
            case 401: kind = .unauthorized
            case 403: kind = .forbidden
            case 404: kind = .notFound
            case 409: kind = .conflict
            case 429: kind = .rateLimited
            default: kind = .http
            }
            if kind == .rateLimited {
                let cooldown = await policy.recordRateLimit(retryAfter: http.value(forHTTPHeaderField: "Retry-After"),
                    rateLimitType: http.value(forHTTPHeaderField: "X-Figma-Rate-Limit-Type"),
                    planTier: http.value(forHTTPHeaderField: "X-Figma-Plan-Tier"), category: category)
                try Task.checkCancellation()
                throw cooldown
            }
            let safeRetry = FigmaRequestPolicy.retryDelay(http.value(forHTTPHeaderField: "Retry-After"), now: Date()).safeHeader
            let error = FigmaAPIError(kind: kind, statusCode: http.statusCode, retryAfter: safeRetry, category: category)
            try Task.checkCancellation()
            throw error
        }
        try Task.checkCancellation()
    }

    private func apiURL(path: String, query: [URLQueryItem] = []) throws -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.figma.com"
        components.path = path
        components.queryItems = query.isEmpty ? nil : query
        guard let url = components.url, isAllowedAPIURL(url) else { throw FigmaAPIError(kind: .invalidLocation) }
        return url
    }

    private func decode<Value: Decodable>(_ data: Data) throws -> Value {
        do { return try JSONDecoder().decode(Value.self, from: data) }
        catch { throw FigmaAPIError(kind: .invalidResponse) }
    }

    private func checkIdentifier(_ value: String) throws {
        guard safeIdentifier(value) else { throw FigmaAPIError(kind: .invalidIdentifier) }
    }
}

private func validNodeIDs(_ nodeIDs: [String]) -> Bool {
    !nodeIDs.isEmpty && nodeIDs.count <= 50 && nodeIDs.allSatisfy {
        !$0.isEmpty && $0.utf8.count <= 512 && !$0.contains(",") &&
        $0.unicodeScalars.allSatisfy { $0.value >= 33 && $0.value <= 126 }
    }
}

private func safeIdentifier(_ value: String) -> Bool {
    !value.isEmpty && value.utf8.count <= 256 && value.unicodeScalars.allSatisfy {
        (48...57).contains($0.value) || (65...90).contains($0.value) || (97...122).contains($0.value) || $0 == "_" || $0 == "-"
    }
}

private func isAllowedAPIURL(_ url: URL) -> Bool {
    url.scheme == "https" && url.host?.lowercased() == "api.figma.com"
        && url.user == nil && url.password == nil && (url.port == nil || url.port == 443)
}

private struct Folder: Decodable { let id: String }
private struct ImagesResponse: Decodable { let images: [String: String?] }
private struct FileMetadataResponse: Decodable { let file: FigmaFileMetadata }

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        // API redirects are unexpected. Blocking all redirects prevents the PAT
        // header from ever following a response to a different host.
        completionHandler(nil)
    }
}
