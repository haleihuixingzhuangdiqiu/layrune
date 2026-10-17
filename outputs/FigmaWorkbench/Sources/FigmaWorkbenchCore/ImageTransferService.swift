import Foundation
import ImageIO

/// CGImage is immutable; decoding is completed on a background task before this value is published.
public struct PreparedPNGImage: @unchecked Sendable {
    public let url: URL
    public let thumbnail: CGImage?
}

/// Preview renders, preview downloads and export downloads share one process-wide network budget.
/// Local cache reads use a separate small decode pool so slow requests cannot block cached browsing.
/// Signed source URLs live only for the duration of a request; only PNG bytes are saved.
public actor ImageTransferService {
    public static let shared = ImageTransferService()
    private let limiter = AsyncRequestLimiter()
    private let cacheLimiter = AsyncRequestLimiter(limit: 2)
    private let cachedReader: @Sendable (URL, Int?) async throws -> PreparedPNGImage
    private let session: URLSession
    private var cooldown: FigmaAPIError?

    // The internal reader seam allows deterministic scheduling tests without a live network or large files.
    init(cachedReader: (@Sendable (URL, Int?) async throws -> PreparedPNGImage)? = nil) {
        self.cachedReader = cachedReader ?? { url, maximum in
            try await Self.background { try Self.readPNG(at: url, thumbnailMaxDimension: maximum) }
        }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil; config.httpCookieStorage = nil; config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost = 8
        config.timeoutIntervalForRequest = 60; config.timeoutIntervalForResource = 180
        session = URLSession(configuration: config)
    }

    public func withPermit<Value: Sendable>(limit: Int,
                                            operation: @Sendable () async throws -> Value) async throws -> Value {
        try await limiter.withPermit(limit: limit) {
            try await self.checkCooldown()
            return try await operation()
        }
    }

    public func cachedPNG(at candidates: [URL], limit _: Int, thumbnailMaxDimension: Int? = nil) async throws -> PreparedPNGImage? {
        let reader = cachedReader
        // Network concurrency settings do not expand the local bitmap allocation budget.
        return try await cacheLimiter.withPermit(limit: 2) {
            for candidate in candidates {
                try Task.checkCancellation()
                do {
                    let image = try await reader(candidate, thumbnailMaxDimension)
                    try Task.checkCancellation()
                    return image
                }
                catch is CancellationError { throw CancellationError() }
                catch { continue }
            }
            return nil
        }
    }

    public func downloadPNG(from source: URL, to destination: URL, limit: Int,
                            thumbnailMaxDimension: Int? = nil) async throws -> PreparedPNGImage {
        guard source.scheme?.lowercased() == "https", source.host != nil, source.user == nil, source.password == nil,
              destination.isFileURL else { throw FigmaAPIError(kind: .invalidResponse) }
        return try await limiter.withPermit(limit: limit) {
            try await self.checkCooldown()
            let data: Data
            let response: URLResponse
            do { (data, response) = try await self.session.data(from: source) }
            catch {
                let error = error as NSError
                if Task.isCancelled || (error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled) { throw CancellationError() }
                throw FigmaAPIError(kind: .network, networkCode: error.domain == NSURLErrorDomain ? error.code : nil)
            }
            try await self.validate(response)
            try Task.checkCancellation()
            return try await Self.background {
                try Self.writePNG(data, to: destination, thumbnailMaxDimension: thumbnailMaxDimension)
            }
        }
    }

    private func checkCooldown() throws {
        if let cooldown, let until = cooldown.retryAt, until > Date() { throw cooldown }
        cooldown = nil
    }

    private func validate(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw FigmaAPIError(kind: .invalidResponse) }
        guard http.statusCode == 200 else {
            if http.statusCode == 429 {
                let error = FigmaAPIError(kind: .rateLimited, statusCode: 429, retryAfter: http.value(forHTTPHeaderField: "Retry-After"))
                let next = FigmaAPIError(kind: .rateLimited, statusCode: 429, retryAfter: error.retryAfter,
                                         retryAt: Date().addingTimeInterval(max(1, error.retryAfterSeconds ?? 60)))
                if (cooldown?.retryAt ?? .distantPast) < next.retryAt! { cooldown = next }
                throw cooldown ?? next
            }
            throw FigmaAPIError(kind: .http, statusCode: http.statusCode)
        }
    }

    private nonisolated static func background<Value: Sendable>(_ action: @escaping @Sendable () throws -> Value) async throws -> Value {
        let task = Task.detached(priority: .utility) { try Task.checkCancellation(); return try action() }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    static func readPNG(at url: URL, thumbnailMaxDimension: Int?) throws -> PreparedPNGImage {
        try Task.checkCancellation()
        guard url.isFileURL, let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw FigmaAPIError(kind: .invalidResponse)
        }
        return try prepared(source: source, url: url, thumbnailMaxDimension: thumbnailMaxDimension)
    }

    static func writePNG(_ data: Data, to url: URL, thumbnailMaxDimension: Int?) throws -> PreparedPNGImage {
        try Task.checkCancellation()
        guard url.isFileURL, data.starts(with: [137,80,78,71,13,10,26,10]),
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw FigmaAPIError(kind: .invalidResponse)
        }
        let result = try prepared(source: source, url: url, thumbnailMaxDimension: thumbnailMaxDimension)
        let parent = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let parentValues = try parent.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard parentValues.isDirectory == true, parentValues.isSymbolicLink != true else { throw FigmaAPIError(kind: .invalidResponse) }
        if FileManager.default.fileExists(atPath: url.path) {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { throw FigmaAPIError(kind: .invalidResponse) }
        }
        try Task.checkCancellation()
        try data.write(to: url, options: .atomic)
        return result
    }

    private static func prepared(source: CGImageSource, url: URL, thumbnailMaxDimension: Int?) throws -> PreparedPNGImage {
        guard let type = CGImageSourceGetType(source), type as String == "public.png", CGImageSourceGetCount(source) > 0,
              CGImageSourceGetStatus(source) == .statusComplete else { throw FigmaAPIError(kind: .invalidResponse) }
        // Exports retain the original bytes. A small validation decode avoids eight full-size canvases in RAM.
        let maximum = thumbnailMaxDimension.map { min(4096, max(1, $0)) } ?? 64
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maximum, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw FigmaAPIError(kind: .invalidResponse)
        }
        try Task.checkCancellation()
        return PreparedPNGImage(url: url, thumbnail: thumbnailMaxDimension == nil ? nil : image)
    }
}
