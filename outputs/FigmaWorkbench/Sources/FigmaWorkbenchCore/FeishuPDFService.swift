import Foundation
import PDFKit
import Darwin

public enum DocumentServiceBrand: String, Codable, CaseIterable, Identifiable, Sendable {
    case feishu, lark
    public var id: String { rawValue }
    public var title: String { self == .feishu ? L10n.tr("飞书", "Feishu") : "Lark" }
    public var domain: String { self == .feishu ? "feishu.cn" : "larksuite.com" }

    public static func detect(url: URL) -> Self? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", let host = parts.host?.lowercased(),
              parts.user == nil, parts.password == nil, parts.port == nil || parts.port == 443 else { return nil }
        return allCases.first { host == $0.domain || host.hasSuffix("." + $0.domain) }
    }
}

public struct FeishuConnectionStatus: Equatable, Sendable {
    public let isConnected: Bool
    public let detail: String
    public let cliAvailable: Bool

    public init(isConnected: Bool, detail: String, cliAvailable: Bool) {
        self.isConnected = isConnected; self.detail = detail; self.cliAvailable = cliAvailable
    }
}

public enum FeishuPDFError: Error, LocalizedError, Equatable, Sendable {
    case cliUnavailable, invalidURL, unsupportedDocument, configurationRequired, keychainUnavailable
    case authorizationRequired, authorizationFailed, permissionDenied, missingScope, rateLimited
    case brandConfigurationRequired(DocumentServiceBrand), ambiguousProfiles(DocumentServiceBrand)
    case pending, timedOut, network, invalidResponse, invalidPDF, unsafeDirectory, busy, cancelled

    public var errorDescription: String? {
        switch self {
        case .brandConfigurationRequired(let brand):
            return L10n.tr("本机还没有 \(brand.title) CLI 应用配置。请在连接面板展开「首次使用 / 缺少应用配置」，点击「首次配置并连接」；会建立独立配置，不会借用其他平台的授权。", "This Mac has no \(brand.title) CLI app configuration. In the connection panel, expand First use / Missing app configuration and choose Configure and connect. This creates a separate profile without using another platform’s authorization.")
        case .ambiguousProfiles(let brand):
            return L10n.tr("找到多个 \(brand.title) CLI profile，但没有明确的当前配置。请在 CLI 中选定要使用的配置后重新检查；Layrune 不会替你切换全局配置。", "Multiple \(brand.title) CLI profiles were found without a selected profile. Choose the profile in the CLI and check again. Layrune will not switch your global profile.")
        case .cliUnavailable: return L10n.tr("未找到已安装的官方 lark-cli。请先安装并配置飞书 / Lark CLI，再连接。", "The official lark-cli was not found. Install and configure the Feishu / Lark CLI before connecting.")
        case .invalidURL: return L10n.tr("请使用 HTTPS 的 feishu.cn 或 larksuite.com 文档链接，链接不能包含账号密码。", "Use an HTTPS document link on feishu.cn or larksuite.com. The URL must not contain credentials.")
        case .unsupportedDocument: return L10n.tr("PDF 导出支持飞书 / Lark doc、docx、slides 及指向这些类型的 Wiki。电子表格、多维表格和其他链接暂不支持。", "PDF export supports Feishu / Lark doc, docx, slides and Wiki links to these types. Spreadsheets, Base and other links are not supported yet.")
        case .configurationRequired: return L10n.tr("飞书 / Lark CLI 尚未完成应用配置。请在连接面板展开「首次使用 / 缺少应用配置」，点击「首次配置并连接」。", "Feishu / Lark CLI app configuration is incomplete. In the connection panel, expand First use / Missing app configuration and choose Configure and connect.")
        case .keychainUnavailable: return L10n.tr("无法访问飞书 / Lark CLI 的 macOS 钥匙串，登录状态尚未核实。请在本机已登录的桌面会话中检查 CLI 配置；本应用不会降级凭据存储。", "The Feishu / Lark CLI macOS Keychain is unavailable, so sign-in status is unverified. Check the CLI configuration in your signed-in desktop session. Layrune will not weaken credential storage.")
        case .authorizationRequired: return L10n.tr("尚未核实可用的飞书 / Lark 用户授权，请先连接对应的飞书 / Lark。浏览器已有登录不等于 CLI 已授权。", "No usable Feishu / Lark user authorization has been verified. Connect the matching service first. Signing in to the browser does not authorize the CLI.")
        case .authorizationFailed: return L10n.tr("文档授权未完成。请在浏览器中由本人确认授权，再重新检查连接；若未打开浏览器，请检查默认浏览器与 CLI 配置。", "Document authorization is incomplete. Confirm authorization in the browser, then check the connection again. If the browser did not open, check your default browser and CLI configuration.")
        case .permissionDenied: return L10n.tr("当前文档账号没有此文档的访问或导出权限，也可能受组织下载策略限制。请联系文档所有者；原链接已保留。", "The document account lacks access or export permission, or the organization restricts downloads. Contact the document owner. The original link is preserved.")
        case .missingScope: return L10n.tr("飞书 / Lark CLI 缺少文档导出或 Wiki 读取权限，请重新连接并确认相应授权。原链接已保留。", "The Feishu / Lark CLI lacks document export or Wiki read permissions. Reconnect and approve the required permissions. The original link is preserved.")
        case .rateLimited: return L10n.tr("文档导出请求受到限流，请至少等待 1 分钟后重试。原链接已保留，尚未生成可用 PDF。", "Document export is rate limited. Wait at least one minute before retrying. The original link is preserved; no usable PDF was produced.")
        case .pending: return L10n.tr("文档服务仍在生成 PDF，本次等待已结束，尚未取得文件。原链接已保留；稍后重试会继续查询本次任务。", "The document service is still generating the PDF. This wait ended without a file. The original link is preserved; retrying later will check the same job.")
        case .timedOut: return L10n.tr("文档操作等待超时，尚未确认成功。原链接和已有 PDF 保持不变，请稍后重试。", "The document operation timed out without confirmed success. The original link and existing PDF are unchanged. Try again later.")
        case .network: return L10n.tr("未能连接对应的飞书 / Lark 服务，请检查网络后重试。原链接和已有 PDF 保持不变。", "Could not connect to the matching Feishu / Lark service. Check your network and retry. The original link and existing PDF are unchanged.")
        case .invalidResponse: return L10n.tr("飞书 / Lark CLI 返回的数据不符合预期，本次操作未确认成功。请检查 CLI 版本与连接状态。", "The Feishu / Lark CLI returned unexpected data. Success was not confirmed. Check the CLI version and connection status.")
        case .invalidPDF: return L10n.tr("导出文件没有通过 PDF 校验，未将其关联为可用资料。原链接和已有 PDF 保持不变。", "The exported file failed PDF validation and was not attached as usable material. The original link and existing PDF are unchanged.")
        case .unsafeDirectory: return L10n.tr("PDF 保存位置不可用或包含不安全的文件路径，已停止导出。", "The PDF destination is unavailable or contains an unsafe path. Export stopped.")
        case .busy: return L10n.tr("已有文档授权或导出正在进行，请等待完成。", "Document authorization or export is already running. Wait for it to finish.")
        case .cancelled: return L10n.tr("文档操作已取消，原链接和已有 PDF 保持不变。", "The document operation was canceled. The original link and existing PDF are unchanged.")
        }
    }
}

/// Optional official-CLI integration. It never reads credential files or copies tokens into Figman.
/// PDF export uses the official server export task, not browser printing or a reconstructed document.
public actor FeishuPDFService {
    private var active = false
    private var retryAfter = Date.distantPast
    // Export tickets are not credentials. Keep them only in this process to avoid duplicate jobs on retry.
    private var pending: [String: PendingExport] = [:]
    private struct PendingExport { let ticket: String; let sourceToken: String }

    public init() {}

    public func status(brand: DocumentServiceBrand = .feishu) async -> FeishuConnectionStatus {
        guard let cli = Self.findCLI() else {
            return .init(isConnected: false, detail: FeishuPDFError.cliUnavailable.localizedDescription, cliAvailable: false)
        }
        do {
            let profile = try await Self.resolveProfile(cli, brand: brand)
            let result = try await Self.run(cli, arguments: ["--profile", profile, "auth", "status", "--json", "--verify"], timeout: 35)
            let envelope = try Self.checkedJSON(result)
            let payload = envelope["data"] as? [String: Any] ?? envelope
            let identities = payload["identities"] as? [String: Any]
            let user = identities?["user"] as? [String: Any]
            let verified = payload["verified"] as? Bool == true
            // Explicit user readiness is required; an available bot does not authorize personal documents.
            let ready = user?["status"] as? String == "ready"
            if verified && ready {
                return .init(isConnected: true, detail: L10n.tr("\(brand.title) 用户授权已核实；具体文档仍需允许访问和导出。", "\(brand.title) user authorization is verified. Each document must still permit access and export."), cliAvailable: true)
            }
            return .init(isConnected: false, detail: FeishuPDFError.authorizationRequired.localizedDescription, cliAvailable: true)
        } catch {
            return .init(isConnected: false, detail: (error as? FeishuPDFError ?? .invalidResponse).localizedDescription, cliAvailable: true)
        }
    }

    /// Called only from an explicit Connect action. The user must approve in their own browser.
    public func authorize(brand: DocumentServiceBrand = .feishu,
                          onAuthorizationURL: @escaping @Sendable (URL) -> Void) async throws {
        guard !active else { throw FeishuPDFError.busy }
        guard let cli = Self.findCLI() else { throw FeishuPDFError.cliUnavailable }
        active = true; defer { active = false }
        // Exact read/export scopes declared by the official drive +export shortcut, plus Wiki resolution.
        // Never request whole docs/drive domains, which also include unrelated write capabilities.
        let scopes = "docs:document.content:read docs:document:export docx:document:readonly drive:drive.metadata:readonly wiki:node:retrieve"
        let profile = try await Self.resolveProfile(cli, brand: brand)
        let result = try await Self.run(cli, arguments: ["--profile", profile, "auth", "login", "--scope", scopes, "--json"],
                                        timeout: 300, authorizationBrand: brand, onAuthorizationURL: onAuthorizationURL)
        if result.exitCode != 0 { throw Self.classify(result.stderr) }
        let verified = await status(brand: brand)
        guard verified.isConnected else { throw FeishuPDFError.authorizationFailed }
    }

    /// Explicit first-time setup only. A fresh name preserves existing profiles and their default.
    /// The CLI keeps the app secret in its own secure store; only the browser URL reaches Figman.
    public func configure(brand: DocumentServiceBrand,
                          onAuthorizationURL: @escaping @Sendable (URL) -> Void) async throws {
        guard !active else { throw FeishuPDFError.busy }
        guard let cli = Self.findCLI() else { throw FeishuPDFError.cliUnavailable }
        active = true; defer { active = false }
        do {
            _ = try await Self.resolveProfile(cli, brand: brand)
            return
        } catch let error as FeishuPDFError {
            switch error {
            case .brandConfigurationRequired: break
            case .ambiguousProfiles: return // Existing profiles must never be replaced by setup.
            default: throw error
            }
        }
        let profile = "Figman-" + (brand == .lark ? "Lark-" : "Feishu-") + String(UUID().uuidString.lowercased().prefix(12))
        let result = try await Self.run(cli, arguments: Self.configurationArguments(brand: brand, profile: profile),
                                        timeout: 300, authorizationBrand: brand, configuration: true,
                                        onAuthorizationURL: onAuthorizationURL)
        try Task.checkCancellation()
        guard result.exitCode == 0 else { throw Self.classify(result.stderr) }
        // Registration can discover another platform. Verify the saved brand before any document call.
        let saved = try await Self.resolveProfile(cli, brand: brand)
        guard saved == profile else { throw FeishuPDFError.invalidResponse }
    }

    static func configurationArguments(brand: DocumentServiceBrand, profile: String) -> [String] {
        ["config", "init", "--new", "--name", profile, "--brand", brand.rawValue, "--lang", "zh_cn"]
    }

    public func exportPDF(sourceURL: URL, directory: URL) async throws -> URL {
        let source = try Self.validSourceURL(sourceURL)
        guard !active else { throw FeishuPDFError.busy }
        guard Date() >= retryAfter else { throw FeishuPDFError.rateLimited }
        guard let cli = Self.findCLI() else { throw FeishuPDFError.cliUnavailable }
        active = true; defer { active = false }
        guard let brand = DocumentServiceBrand.detect(url: source) else { throw FeishuPDFError.invalidURL }
        let profile = try await Self.resolveProfile(cli, brand: brand)
        let destination = try Self.makeExportDirectory(in: directory)
        let key = profile + "|" + source.absoluteString
        do {
            let arguments: [String]
            if let task = pending[key] {
                arguments = ["drive", "+task_result", "--scenario", "export", "--ticket", task.ticket,
                             "--file-token", task.sourceToken, "--as", "user", "--json"]
            } else {
                arguments = ["drive", "+export", "--url", source.absoluteString, "--file-extension", "pdf", "--file-name", "document.pdf",
                             "--output-dir", ".", "--as", "user", "--json"]
            }
            let result = try await Self.run(cli, arguments: ["--profile", profile] + arguments, directory: destination, timeout: 100)
            let envelope = try Self.checkedJSON(result)
            let payload = envelope["data"] as? [String: Any] ?? envelope
            if payload["failed"] as? Bool == true { pending.removeValue(forKey: key); throw FeishuPDFError.invalidResponse }
            if payload["ready"] as? Bool == false || payload["timed_out"] as? Bool == true {
                if let ticket = payload["ticket"] as? String, let token = payload["token"] as? String,
                   Self.safeIdentifier(ticket), Self.safeIdentifier(token) {
                    pending[key] = PendingExport(ticket: ticket, sourceToken: token)
                }
                guard pending[key] != nil else { throw FeishuPDFError.invalidResponse }
                throw FeishuPDFError.pending
            }
            // A resumed task produces a file token, not a downloaded PDF. Download it explicitly.
            if pending[key] != nil {
                guard payload["ready"] as? Bool == true,
                      let fileToken = payload["file_token"] as? String, Self.safeIdentifier(fileToken) else {
                    throw FeishuPDFError.invalidResponse
                }
                let download = try await Self.run(cli, arguments: ["--profile", profile, "drive", "+export-download", "--file-token", fileToken,
                    "--file-name", "document.pdf", "--output-dir", ".", "--as", "user", "--json"],
                    directory: destination, timeout: 100)
                _ = try Self.checkedJSON(download)
            }
            let pdf = destination.appendingPathComponent("document.pdf")
            try Self.validatePDF(pdf)
            pending.removeValue(forKey: key)
            return pdf
        } catch {
            if error as? FeishuPDFError == .rateLimited { retryAfter = Date().addingTimeInterval(60) }
            // This directory was created exclusively for this attempt; never delete previous user PDFs.
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    static func validSourceURL(_ input: URL) throws -> URL {
        guard var parts = URLComponents(url: input, resolvingAgainstBaseURL: false), allowedHTTPS(parts) else {
            throw FeishuPDFError.invalidURL
        }
        let path = input.path.split(separator: "/").map(String.init)
        guard path.count == 2, ["doc", "docx", "slides", "wiki"].contains(path[0]), safeIdentifier(path[1]) else {
            throw FeishuPDFError.unsupportedDocument
        }
        // Query and fragment tracking parameters are not needed to address a source document.
        parts.query = nil; parts.fragment = nil
        guard let value = parts.url else { throw FeishuPDFError.invalidURL }
        return value
    }

    static func profileName(from data: Data, brand: DocumentServiceBrand) throws -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) else { throw FeishuPDFError.invalidResponse }
        let envelope = object as? [String: Any]
        guard let profiles = object as? [[String: Any]] ?? envelope?["data"] as? [[String: Any]] else {
            throw FeishuPDFError.invalidResponse
        }
        let matching = profiles.filter { value in
            guard value["brand"] as? String == brand.rawValue, let name = value["name"] as? String,
                  !name.isEmpty, name.count <= 200, !name.hasPrefix("-"),
                  !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return false }
            return true
        }
        guard !matching.isEmpty else { throw FeishuPDFError.brandConfigurationRequired(brand) }
        let preferred = matching.filter { $0["effective"] as? Bool == true }
        let active = matching.filter { $0["active"] as? Bool == true }
        let selected = preferred.count == 1 ? preferred : active.count == 1 ? active : matching
        guard selected.count == 1, let name = selected.first?["name"] as? String else {
            throw FeishuPDFError.ambiguousProfiles(brand)
        }
        return name
    }

    private static func resolveProfile(_ cli: URL, brand: DocumentServiceBrand) async throws -> String {
        let result = try await run(cli, arguments: ["profile", "list"], timeout: 15)
        guard result.exitCode == 0 else { throw classify(result.stderr) }
        guard !result.overflow else { throw FeishuPDFError.invalidResponse }
        return try profileName(from: result.stdout, brand: brand)
    }

    fileprivate static func allowedHTTPS(_ parts: URLComponents) -> Bool {
        parts.url.flatMap { DocumentServiceBrand.detect(url: $0) } != nil
    }

    private static func safeIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 512 && value.unicodeScalars.allSatisfy {
            CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-").contains($0)
        }
    }

    private static func makeExportDirectory(in input: URL) throws -> URL {
        guard input.isFileURL else { throw FeishuPDFError.unsafeDirectory }
        let fm = FileManager.default
        let directory = input.standardizedFileURL
        if fm.fileExists(atPath: directory.path) {
            let attributes = try fm.attributesOfItem(atPath: directory.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw FeishuPDFError.unsafeDirectory }
        } else {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let canonical = directory.resolvingSymlinksInPath()
        let result = canonical.appendingPathComponent("document-export-" + UUID().uuidString.lowercased(), isDirectory: true)
        try fm.createDirectory(at: result, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return result
    }

    private static func validatePDF(_ url: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.int64Value > 8, size.int64Value <= 200 * 1024 * 1024 else {
            throw FeishuPDFError.invalidPDF
        }
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        guard try handle.read(upToCount: 5) == Data("%PDF-".utf8),
              let document = PDFDocument(url: url), !document.isEncrypted, document.pageCount > 0 else {
            throw FeishuPDFError.invalidPDF
        }
        try handle.seek(toOffset: UInt64(max(0, size.int64Value - 4096)))
        let tail = try handle.readToEnd() ?? Data()
        guard tail.range(of: Data("%%EOF".utf8)) != nil else { throw FeishuPDFError.invalidPDF }
    }

    private static func checkedJSON(_ result: FeishuCommandResult) throws -> [String: Any] {
        if result.exitCode != 0 { throw classify(result.stderr.isEmpty ? result.stdout : result.stderr) }
        guard !result.overflow, let object = try? JSONSerialization.jsonObject(with: result.stdout) as? [String: Any] else {
            throw FeishuPDFError.invalidResponse
        }
        if object["ok"] as? Bool == false { throw classify(result.stdout) }
        return object
    }

    /// Map diagnostics to fixed messages; never surface CLI output, hints, URLs, identities or tokens.
    private static func classify(_ data: Data) -> FeishuPDFError {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let error = object?["error"] as? [String: Any] ?? [:]
        let kind = error["type"] as? String ?? ""
        let subtype = error["subtype"] as? String ?? ""
        let code = (error["code"] as? NSNumber)?.intValue
        let message = (error["message"] as? String ?? "").lowercased()
        if subtype == "storage" || message.contains("keychain") { return .keychainUnavailable }
        if kind == "config" || subtype == "not_configured" { return .configurationRequired }
        if code == 99991679 || subtype == "missing_scope" { return .missingScope }
        if code == 99991400 || subtype == "rate_limit" || (code == 9499 && message.contains("too many")) { return .rateLimited }
        if [1069902, 131006].contains(code ?? -1) || subtype == "permission_denied" { return .permissionDenied }
        if [1069914, 1069918].contains(code ?? -1) || kind == "validation" { return .unsupportedDocument }
        if kind == "authentication" || kind == "authorization" { return .authorizationRequired }
        if kind == "network" { return .network }
        return .invalidResponse
    }

    /// Find only native binaries in conventional installation locations; never execute a project/PATH shim.
    private static func findCLI() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var paths = ["/opt/homebrew/bin/lark-cli", "/usr/local/bin/lark-cli",
                     "/opt/homebrew/lib/node_modules/@larksuite/cli/bin/lark-cli",
                     "/usr/local/lib/node_modules/@larksuite/cli/bin/lark-cli",
                     home.appendingPathComponent(".local/bin/lark-cli").path]
        let nvm = home.appendingPathComponent(".nvm/versions/node", isDirectory: true)
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvm.path) {
            for version in versions.sorted(by: >) where version.range(of: "^v[0-9]+\\.[0-9]+\\.[0-9]+$", options: .regularExpression) != nil {
                paths.append(nvm.appendingPathComponent(version + "/lib/node_modules/@larksuite/cli/bin/lark-cli").path)
            }
        }
        let roots = ["/opt/homebrew/", "/usr/local/", home.appendingPathComponent(".local/").path + "/",
                     nvm.path + "/"]
        for path in paths {
            var url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            if url.path.hasSuffix("/@larksuite/cli/scripts/run.js") {
                url = url.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("bin/lark-cli")
                    .resolvingSymlinksInPath()
            }
            guard roots.contains(where: { url.path.hasPrefix($0) }), FileManager.default.isExecutableFile(atPath: url.path),
                  let handle = try? FileHandle(forReadingFrom: url) else { continue }
            let prefix = try? handle.read(upToCount: 4); try? handle.close()
            let machOMagic = [Data([0xcf, 0xfa, 0xed, 0xfe]), Data([0xfe, 0xed, 0xfa, 0xcf]),
                              Data([0xca, 0xfe, 0xba, 0xbe]), Data([0xbe, 0xba, 0xfe, 0xca])]
            if let prefix, machOMagic.contains(prefix) { return url }
        }
        return nil
    }

    static func run(_ executable: URL, arguments: [String], directory: URL? = nil,
                            timeout: TimeInterval, authorizationBrand: DocumentServiceBrand? = nil, configuration: Bool = false,
                            onAuthorizationURL: (@Sendable (URL) -> Void)? = nil) async throws -> FeishuCommandResult {
        let execution = FeishuCommandExecution()
        return try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do { continuation.resume(returning: try execution.run(executable, arguments: arguments,
                        directory: directory, timeout: timeout, authorizationBrand: authorizationBrand, configuration: configuration, onAuthorizationURL: onAuthorizationURL)) }
                    catch { continuation.resume(throwing: error) }
                }
            }
        }, onCancel: { execution.stop(with: .cancelled) })
    }
}

struct FeishuCommandResult { let exitCode: Int32; let stdout: Data; let stderr: Data; let overflow: Bool }

/// Owns only an invocation, bounded diagnostic buffers and a transient browser authorization URL.
private final class FeishuCommandExecution: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var stopReason: FeishuPDFError?
    private var stdout = Data(), stderr = Data()
    private var authorizationParser: DocumentAuthorizationParser?
    private var overflow = false
    private let limit = 256 * 1024

    func stop(with reason: FeishuPDFError) {
        lock.lock(); if stopReason == nil { stopReason = reason }; let child = process; lock.unlock()
        guard let child, child.isRunning else { return }
        child.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if child.isRunning { kill(child.processIdentifier, SIGKILL) }
        }
    }

    func run(_ executable: URL, arguments: [String], directory: URL?, timeout: TimeInterval,
             authorizationBrand: DocumentServiceBrand?, configuration: Bool, onAuthorizationURL: (@Sendable (URL) -> Void)?) throws -> FeishuCommandResult {
        if let authorizationBrand { authorizationParser = DocumentAuthorizationParser(brand: authorizationBrand, allowsConfigurationURL: configuration) }
        let child = Process(), out = Pipe(), err = Pipe()
        child.executableURL = executable; child.arguments = arguments
        child.currentDirectoryURL = directory ?? FileManager.default.homeDirectoryForCurrentUser
        child.standardInput = FileHandle.nullDevice; child.standardOutput = out; child.standardError = err
        // Do not inherit credential environment variables, custom loader paths or workspace CLI bindings.
        child.environment = ["HOME": FileManager.default.homeDirectoryForCurrentUser.path,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8",
            "LARKSUITE_CLI_NO_UPDATE_NOTIFIER": "1", "LARKSUITE_CLI_NO_SKILLS_NOTIFIER": "1"]
        lock.lock()
        if let reason = stopReason { lock.unlock(); throw reason }
        process = child
        do { try child.run() } catch { lock.unlock(); throw FeishuPDFError.cliUnavailable }
        lock.unlock()
        let readers = DispatchGroup()
        for (handle, isError) in [(out.fileHandleForReading, false), (err.fileHandleForReading, true)] {
            readers.enter()
            DispatchQueue.global(qos: .utility).async {
                defer { try? handle.close(); readers.leave() }
                while true {
                    // availableData returns the bytes currently present in the pipe. A count-sized
                    // read can wait for more output while the CLI is waiting for browser approval.
                    let bytes = handle.availableData
                    if bytes.isEmpty { break }
                    self.consume(bytes, isError: isError, onAuthorizationURL: onAuthorizationURL)
                }
            }
        }
        let deadline = DispatchWorkItem { [weak self] in self?.stop(with: .timedOut) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
        child.waitUntilExit(); deadline.cancel(); readers.wait()
        lock.lock(); defer { lock.unlock() }
        process = nil
        if let reason = stopReason { throw reason }
        return FeishuCommandResult(exitCode: child.terminationStatus, stdout: stdout, stderr: stderr, overflow: overflow)
    }

    private func consume(_ bytes: Data, isError: Bool, onAuthorizationURL: (@Sendable (URL) -> Void)?) {
        lock.lock()
        let url = authorizationParser?.consume(bytes, isError: isError)
        if isError {
            let remaining = max(0, limit - stderr.count); stderr.append(bytes.prefix(remaining))
            if bytes.count > remaining { overflow = true }
        } else if authorizationParser == nil {
            let remaining = max(0, limit - stdout.count); stdout.append(bytes.prefix(remaining))
            if bytes.count > remaining { overflow = true }
        }
        let stillActive = stopReason == nil && process?.isRunning == true
        lock.unlock()
        // Deliberately retain neither full auth output nor device/access tokens. The app owns
        // browser presentation and its transient fallback link; cancellation stops this child.
        if stillActive, let url { onAuthorizationURL?(url) }
    }
}

/// Bounded parser for CLI NDJSON. Only a validated, brand-matching browser URL leaves it.
struct DocumentAuthorizationParser {
    let brand: DocumentServiceBrand
    private var stdout = Data(), stderr = Data()
    private(set) var delivered = false
    private var droppingStdout = false, droppingStderr = false
    private let limit = 64 * 1024

    private let allowsConfigurationURL: Bool
    init(brand: DocumentServiceBrand, allowsConfigurationURL: Bool = false) {
        self.brand = brand; self.allowsConfigurationURL = allowsConfigurationURL
    }

    mutating func consume(_ bytes: Data, isError: Bool) -> URL? {
        guard !delivered else { return nil }
        var buffer = isError ? stderr : stdout
        var dropping = isError ? droppingStderr : droppingStdout
        var result: URL?
        for byte in bytes {
            if byte == 0x0a {
                if !dropping { result = result ?? decode(buffer, completeLine: true) }
                buffer.removeAll(keepingCapacity: true); dropping = false
            } else if !dropping {
                buffer.append(byte)
                if buffer.count > limit { buffer.removeAll(keepingCapacity: true); dropping = true }
            }
        }
        // Complete JSON may arrive without a newline. Partial JSON simply waits for more bytes.
        if result == nil && !dropping { result = decode(buffer, completeLine: false) }
        if result != nil { delivered = true; stdout.removeAll(); stderr.removeAll() }
        else if isError { stderr = buffer; droppingStderr = dropping }
        else { stdout = buffer; droppingStdout = dropping }
        return result
    }

    private func decode(_ data: Data, completeLine: Bool) -> URL? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            // config init emits the verification URL on a separate stderr line, not JSON.
            // Wait for its newline: accepting a partial URL could open the wrong authorization page.
            guard allowsConfigurationURL, completeLine, let text = String(data: data, encoding: .utf8) else { return nil }
            let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard raw.hasPrefix("https://"), raw.count <= 16_384,
                  raw.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
                  let url = URL(string: raw), DocumentServiceBrand.detect(url: url) == brand else { return nil }
            return url
        }
        let payload = object["data"] as? [String: Any] ?? object
        let event = payload["event"] as? String ?? object["event"] as? String
        guard event == "device_authorization",
              let raw = payload["verification_uri_complete"] as? String ?? payload["verification_url"] as? String,
              raw.count <= 16_384, let url = URL(string: raw), DocumentServiceBrand.detect(url: url) == brand else { return nil }
        return url
    }
}
