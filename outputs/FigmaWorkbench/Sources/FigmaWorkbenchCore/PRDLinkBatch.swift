import Foundation

public enum PRDPDFState: String, Codable, Sendable {
    case pending, generating, awaitingAuthorization, ready, failed
    public var title: String {
        switch self {
        case .pending: return L10n.tr("待生成 PDF", "PDF pending")
        case .generating: return L10n.tr("正在生成 PDF", "Generating PDF")
        case .awaitingAuthorization: return L10n.tr("PDF 待授权", "PDF needs authorization")
        case .ready: return L10n.tr("PDF 已就绪", "PDF ready")
        case .failed: return L10n.tr("PDF 生成失败 · 可重试", "PDF failed · Retry available")
        }
    }
}

public struct PRDLinkBatch: Equatable, Sendable {
    public let urls: [URL]
    public let duplicateCount: Int
    public static func parse(_ input: String) throws -> PRDLinkBatch {
        guard input.utf8.count <= 64_000 else { throw PRDLinkBatchError.tooMany }
        let values = input.components(separatedBy: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",，"))).filter { !$0.isEmpty }
        guard !values.isEmpty, values.count <= 200 else { throw PRDLinkBatchError.tooMany }
        var urls: [URL] = [], seen = Set<String>(), duplicates = 0
        for (offset, value) in values.enumerated() {
            guard let url = URL(string: value), let host = url.host, !host.isEmpty,
                  ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.user == nil, url.password == nil,
                  value.rangeOfCharacter(from: .controlCharacters) == nil else { throw PRDLinkBatchError.invalid(position: offset + 1) }
            if seen.insert(canonicalKey(url)).inserted { urls.append(url) } else { duplicates += 1 }
        }
        return PRDLinkBatch(urls: urls, duplicateCount: duplicates)
    }
    public static func canonicalKey(_ url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        components.scheme = components.scheme?.lowercased(); components.host = components.host?.lowercased()
        if (components.scheme == "https" && components.port == 443) || (components.scheme == "http" && components.port == 80) { components.port = nil }
        // Fragments identify positions within one document, not a second PRD.
        components.fragment = nil
        if components.path.isEmpty { components.path = "/" }
        return components.string ?? url.absoluteString
    }
}

public enum PRDLinkBatchError: LocalizedError, Equatable {
    case invalid(position: Int), tooMany
    public var errorDescription: String? {
        switch self {
        case .invalid(let position): return L10n.tr("第 \(position) 个链接无效。请用逗号、空格或换行分隔完整 HTTP/HTTPS 链接。", "Link \(position) is invalid. Separate full HTTP/HTTPS URLs with commas, spaces or new lines.")
        case .tooMany: return L10n.tr("请一次填写 1–200 个文档链接。", "Enter 1–200 document links at a time.")
        }
    }
}
