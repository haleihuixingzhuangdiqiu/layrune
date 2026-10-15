import Foundation

public enum FigmaRateLimitType: String, Codable, Sendable { case low, high }
public enum FigmaPlanTier: String, Codable, Sendable { case enterprise, org, pro, starter, student }

public enum FigmaRequestCategory: String, Codable, CaseIterable, Sendable {
    case fileContent, imageRendering, metadata, identity, directory, other
    var isTier1: Bool { self == .fileContent || self == .imageRendering }
    var tier: Int {
        switch self {
        case .fileContent, .imageRendering: return 1
        case .directory: return 2
        case .metadata, .identity, .other: return 3
        }
    }

    static func classify(path: String) -> Self {
        let parts = path.split(separator: "/")
        if parts.count == 4, parts[0] == "v1", parts[1] == "files", parts[3] == "meta" { return .metadata }
        if parts.count == 3, parts[0] == "v1", parts[1] == "images" { return .imageRendering }
        if parts.count >= 3, parts[0] == "v1", parts[1] == "files",
           parts.count == 3 || (parts.count == 4 && parts[3] == "nodes") { return .fileContent }
        if parts.count == 2, parts[0] == "v1", parts[1] == "me" { return .identity }
        if parts.count == 4, parts[0] == "v2", parts[1] == "folders", parts[3] == "meta" { return .metadata }
        if parts.count == 4, parts[0] == "v1", parts[1] == "projects", parts[3] == "meta" { return .metadata }
        if parts.count == 4, parts[0] == "v2", ["folders", "teams"].contains(parts[1]),
           ["folders", "files"].contains(parts[3]) { return .directory }
        if parts.count == 4, parts[0] == "v1",
           (parts[1] == "teams" && parts[3] == "projects") || (parts[1] == "projects" && parts[3] == "files") { return .directory }
        return .other
    }
}

public struct FigmaRequestCounts: Codable, Equatable, Sendable {
    public var started = 0
    public var succeeded = 0
    public var failed = 0
    public var cancelled = 0
    public var rateLimited = 0
    public var blockedByCooldown = 0
}

/// Deliberately excludes file keys, paths, URLs, tokens, user IDs and response bodies.
public struct FigmaRateLimitDiagnostic: Codable, Equatable, Sendable {
    public let timestamp: Date
    public let retryAt: Date
    public let rateLimitType: FigmaRateLimitType?
    public let planTier: FigmaPlanTier?
    public let category: FigmaRequestCategory

    var error: FigmaAPIError {
        FigmaAPIError(kind: .rateLimited, statusCode: 429, retryAt: retryAt,
                      rateLimitType: rateLimitType, planTier: planTier, category: category)
    }
}

public struct FigmaRequestDiagnostics: Codable, Equatable, Sendable {
    public var schemaVersion = 1
    public var updatedAt: Date
    public var cooldown: FigmaRateLimitDiagnostic?
    public var lastRateLimit: FigmaRateLimitDiagnostic?
    public var counts: [String: FigmaRequestCounts] = [:]
    /// The in-memory limit still applies if the small diagnostic file cannot be written.
    public var persistenceFailed = false

    init(now: Date) { updatedAt = now }
}

public enum FigmaRequestPolicyError: Error, LocalizedError {
    case invalidStorage, storageUnavailable
    public var errorDescription: String? {
        switch self {
        case .invalidStorage: return L10n.tr("Figma 请求限制记录无法安全读取，原文件保留。请检查网络策略目录或恢复备份。", "Figma request-limit records could not be read safely. The original is preserved. Check the network policy directory or restore a backup.")
        case .storageUnavailable: return L10n.tr("Figma 请求限制记录无法保存。请检查磁盘空间和目录权限；当前进程仍遵守已知冷却时间。", "Figma request-limit records could not be saved. Check disk space and directory permissions. This process still respects known cooldowns.")
        }
    }
}

/// One production actor is shared across API clients. Concurrency controls transfers; this
/// gate independently spaces requests within each REST tier. Its budget is never keyed by a credential.
public actor FigmaRequestPolicy {
    static let shared = FigmaRequestPolicy()
    private var intervals: [Int: TimeInterval]
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private var nextStarts: [Int: Date] = [:]
    private var lastStarts: [Int: Date] = [:]
    private var diagnostics: FigmaRequestDiagnostics
    private var persistenceURL: URL?
    private var configurationFailure: FigmaRequestPolicyError?

    public init(minimumTier1Interval: TimeInterval = 6) {
        intervals = [1: max(0, minimumTier1Interval.isFinite ? minimumTier1Interval : 6)]
        now = { Date() }
        sleep = { delay in try await Task.sleep(nanoseconds: UInt64(min(delay, 60) * 1_000_000_000)) }
        diagnostics = FigmaRequestDiagnostics(now: Date())
    }

    /// Deterministic clocks/sleepers keep policy tests independent of wall-clock delays.
    init(minimumTier1Interval: TimeInterval, now: @escaping @Sendable () -> Date,
         sleep: @escaping @Sendable (TimeInterval) async throws -> Void) {
        intervals = [1: max(0, minimumTier1Interval.isFinite ? minimumTier1Interval : 6)]
        self.now = now; self.sleep = sleep
        diagnostics = FigmaRequestDiagnostics(now: now())
    }

    public func configure(directory: URL) throws {
        let file = directory.appendingPathComponent("requests.json")
        guard persistenceURL == nil || persistenceURL == file else { throw FigmaRequestPolicyError.invalidStorage }
        if persistenceURL == file {
            guard persist() else {
                configurationFailure = .storageUnavailable
                throw FigmaRequestPolicyError.storageUnavailable
            }
            configurationFailure = nil
            return
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let directoryValues = try directory.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            guard directoryValues.isSymbolicLink != true, directoryValues.isDirectory == true else { throw FigmaRequestPolicyError.invalidStorage }
            if FileManager.default.fileExists(atPath: file.path) {
                let values = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
                guard values.isSymbolicLink != true, values.isRegularFile == true,
                      (values.fileSize ?? Int.max) <= 1_048_576 else { throw FigmaRequestPolicyError.invalidStorage }
                let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
                let saved = try decoder.decode(FigmaRequestDiagnostics.self, from: Data(contentsOf: file))
                guard saved.schemaVersion == 1,
                      Set(saved.counts.keys).isSubset(of: Set(FigmaRequestCategory.allCases.map(\.rawValue))),
                      saved.counts.values.allSatisfy({ [$0.started, $0.succeeded, $0.failed, $0.cancelled, $0.rateLimited, $0.blockedByCooldown].allSatisfy { $0 >= 0 && $0 <= Int.max / 2 } }) else {
                    throw FigmaRequestPolicyError.invalidStorage
                }
                var combined = saved
                if let current = diagnostics.cooldown, current.retryAt > (saved.cooldown?.retryAt ?? .distantPast) { combined.cooldown = current }
                if let current = diagnostics.lastRateLimit, current.timestamp > (saved.lastRateLimit?.timestamp ?? .distantPast) { combined.lastRateLimit = current }
                for (key, value) in diagnostics.counts {
                    var count = combined.counts[key] ?? FigmaRequestCounts()
                    count.started += value.started; count.succeeded += value.succeeded; count.failed += value.failed
                    count.cancelled += value.cancelled; count.rateLimited += value.rateLimited; count.blockedByCooldown += value.blockedByCooldown
                    combined.counts[key] = count
                }
                diagnostics = combined
            }
        } catch let error as FigmaRequestPolicyError { configurationFailure = error; throw error }
        catch { configurationFailure = .invalidStorage; throw FigmaRequestPolicyError.invalidStorage }
        persistenceURL = file
        guard persist() else {
            configurationFailure = .storageUnavailable
            throw FigmaRequestPolicyError.storageUnavailable
        }
        configurationFailure = nil
    }

    public func snapshot() -> FigmaRequestDiagnostics { diagnostics }

    public func updateSettings(_ settings: FigmaRequestSettings) {
        let settings = settings.normalized()
        intervals = [1: settings.tier1Interval, 2: settings.tier2Interval, 3: settings.tier3Interval]
        // A slower profile takes effect before the next request; a faster profile cannot
        // erase an already scheduled wait. Server cooldowns are intentionally untouched.
        for (tier, interval) in intervals {
            if let last = lastStarts[tier] {
                nextStarts[tier] = max(nextStarts[tier] ?? .distantPast, last.addingTimeInterval(interval))
            }
        }
    }

    func acquire(category: FigmaRequestCategory) async throws {
        while true {
            try Task.checkCancellation()
            if let configurationFailure { throw configurationFailure }
            let current = now()
            if let cooldown = diagnostics.cooldown, cooldown.retryAt > current {
                mutateCounts(category) { $0.blockedByCooldown += 1 }
                _ = persist()
                throw cooldown.error
            }
            let tier = category.tier
            let delay = (nextStarts[tier] ?? .distantPast).timeIntervalSince(current)
            if delay > 0 {
                // No reservation is consumed until this task actually proceeds; cancellation
                // of a queued request therefore sends nothing and does not reserve future slots.
                try await sleep(delay)
                continue
            }
            try Task.checkCancellation()
            lastStarts[tier] = current
            nextStarts[tier] = current.addingTimeInterval(intervals[tier] ?? 0)
            mutateCounts(category) { $0.started += 1 }
            _ = persist()
            return
        }
    }

    enum Outcome: Sendable { case succeeded, failed, cancelled }
    func finish(category: FigmaRequestCategory, outcome: Outcome) {
        mutateCounts(category) {
            switch outcome {
            case .succeeded: $0.succeeded += 1
            case .failed: $0.failed += 1
            case .cancelled: $0.cancelled += 1
            }
        }
        _ = persist()
    }

    func recordRateLimit(retryAfter: String?, rateLimitType: String?, planTier: String?, category: FigmaRequestCategory) -> FigmaAPIError {
        let timestamp = now()
        let retry = Self.retryDelay(retryAfter, now: timestamp)
        // Persisted ISO-8601 dates use whole seconds. Round upward so restart never makes
        // the stored deadline earlier than the actual server-mandated recovery time.
        let deadline = Date(timeIntervalSince1970: ceil(timestamp.timeIntervalSince1970 + max(1, retry.delay)))
        let entry = FigmaRateLimitDiagnostic(timestamp: timestamp, retryAt: deadline,
            rateLimitType: rateLimitType.flatMap(FigmaRateLimitType.init(rawValue:)),
            planTier: planTier.flatMap(FigmaPlanTier.init(rawValue:)), category: category)
        diagnostics.lastRateLimit = entry
        if entry.retryAt > (diagnostics.cooldown?.retryAt ?? .distantPast) { diagnostics.cooldown = entry }
        mutateCounts(category) { $0.rateLimited += 1 }
        _ = persist()
        let effective = diagnostics.cooldown ?? entry
        return FigmaAPIError(kind: .rateLimited, statusCode: 429, retryAfter: effective == entry ? retry.safeHeader : nil,
            retryAt: effective.retryAt, rateLimitType: effective.rateLimitType, planTier: effective.planTier, category: effective.category)
    }

    static func retryDelay(_ raw: String?, now: Date) -> (delay: TimeInterval, safeHeader: String?) {
        guard let raw, raw.utf8.count <= 128 else { return (60, nil) }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let seconds = Double(value), seconds.isFinite, seconds >= 0,
           now.addingTimeInterval(seconds).timeIntervalSince1970.isFinite {
            return (seconds, String(format: "%.0f", seconds.rounded(.up)))
        }
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0); formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
        if let date = formatter.date(from: value) { return (max(0, date.timeIntervalSince(now)), formatter.string(from: date)) }
        return (60, nil)
    }

    private func mutateCounts(_ category: FigmaRequestCategory, _ mutation: (inout FigmaRequestCounts) -> Void) {
        var count = diagnostics.counts[category.rawValue] ?? FigmaRequestCounts()
        mutation(&count); diagnostics.counts[category.rawValue] = count; diagnostics.updatedAt = now()
    }

    @discardableResult private func persist() -> Bool {
        guard let persistenceURL else { return true }
        do {
            diagnostics.persistenceFailed = false
            let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(diagnostics).write(to: persistenceURL, options: .atomic)
            return true
        } catch { diagnostics.persistenceFailed = true; return false }
    }
}
