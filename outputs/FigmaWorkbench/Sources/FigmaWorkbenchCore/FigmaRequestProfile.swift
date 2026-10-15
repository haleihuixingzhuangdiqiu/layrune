import Foundation

public enum FigmaSeatChoice: String, Codable, CaseIterable, Identifiable, Sendable {
    case unknown, view, collab, dev, full
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .unknown: return L10n.tr("不确定席位", "Seat unknown")
        case .view: return L10n.tr("View · 查看席位", "View seat")
        case .collab: return L10n.tr("Collab · 协作席位", "Collab seat")
        case .dev: return L10n.tr("Dev · 开发席位", "Dev seat")
        case .full: return L10n.tr("Full · 完整席位", "Full seat")
        }
    }
    public var isDeveloperSeat: Bool { self == .dev || self == .full }
}

/// The plan that owns the requested Figma files, not the user's profession or another team.
public enum FigmaResourcePlan: String, Codable, CaseIterable, Identifiable, Sendable {
    case unknown, starter, pro, org, enterprise, student
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .unknown: return L10n.tr("不确定所属方案", "Resource plan unknown")
        case .starter: return L10n.tr("Starter · 免费方案", "Starter plan")
        case .pro: return L10n.tr("Professional · 专业方案", "Professional plan")
        case .org: return L10n.tr("Organization · 组织方案", "Organization plan")
        case .enterprise: return L10n.tr("Enterprise · 企业方案", "Enterprise plan")
        case .student: return L10n.tr("Education · 教育方案", "Education plan")
        }
    }
}

public enum FigmaBackgroundMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case manual, checkOnly, fullSync
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .manual: return L10n.tr("手动同步", "Manual sync")
        case .checkOnly: return L10n.tr("后台仅检查更新", "Check for updates in background")
        case .fullSync: return L10n.tr("后台检查并同步", "Check and sync in background")
        }
    }
}

/// Local request preferences. These values never grant access or override Figma's Retry-After.
public struct FigmaRequestSettings: Codable, Equatable, Sendable {
    public var seat: FigmaSeatChoice
    public var plan: FigmaResourcePlan
    public var concurrency: Int
    public var tier1Interval: TimeInterval
    public var tier2Interval: TimeInterval
    public var tier3Interval: TimeInterval
    public var syncIntervalMinutes: Int
    public var backgroundMode: FigmaBackgroundMode
    public var automaticPreviews: Bool
    public var previewBatchSize: Int

    public init(seat: FigmaSeatChoice = .unknown, plan: FigmaResourcePlan = .unknown,
                concurrency: Int = 4, tier1Interval: TimeInterval = 6,
                tier2Interval: TimeInterval = 13, tier3Interval: TimeInterval = 6.5,
                syncIntervalMinutes: Int = 60, backgroundMode: FigmaBackgroundMode = .manual,
                automaticPreviews: Bool = false, previewBatchSize: Int = 100) {
        self.seat = seat; self.plan = plan; self.concurrency = concurrency
        self.tier1Interval = tier1Interval; self.tier2Interval = tier2Interval; self.tier3Interval = tier3Interval
        self.syncIntervalMinutes = syncIntervalMinutes; self.backgroundMode = backgroundMode
        self.automaticPreviews = automaticPreviews; self.previewBatchSize = previewBatchSize
        self = normalized()
    }

    public func normalized() -> Self {
        var value = self
        value.concurrency = min(8, max(1, value.concurrency))
        value.tier1Interval = Self.interval(value.tier1Interval, fallback: 6)
        value.tier2Interval = Self.interval(value.tier2Interval, fallback: 13)
        value.tier3Interval = Self.interval(value.tier3Interval, fallback: 6.5)
        value.syncIntervalMinutes = min(1440, max(5, value.syncIntervalMinutes))
        value.previewBatchSize = min(100, max(1, value.previewBatchSize))
        return value
    }

    private static func interval(_ value: TimeInterval, fallback: TimeInterval) -> TimeInterval {
        value.isFinite ? min(3600, max(0.1, value)) : fallback
    }

    public static func recommended(seat: FigmaSeatChoice, plan: FigmaResourcePlan) -> Self {
        guard seat.isDeveloperSeat else { return Self(seat: seat, plan: plan) }
        switch plan {
        case .pro:
            return Self(seat: seat, plan: plan, concurrency: 4, tier1Interval: 7, tier2Interval: 3,
                        tier3Interval: 1.5, syncIntervalMinutes: 30, backgroundMode: .fullSync, automaticPreviews: true)
        case .org:
            return Self(seat: seat, plan: plan, concurrency: 6, tier1Interval: 4.5, tier2Interval: 1.5,
                        tier3Interval: 0.75, syncIntervalMinutes: 30, backgroundMode: .fullSync, automaticPreviews: true)
        case .enterprise:
            return Self(seat: seat, plan: plan, concurrency: 8, tier1Interval: 3.5, tier2Interval: 0.75,
                        tier3Interval: 0.5, syncIntervalMinutes: 30, backgroundMode: .fullSync, automaticPreviews: true)
        case .unknown, .starter, .student:
            return Self(seat: seat, plan: plan)
        }
    }

    public var isRecommended: Bool { self == Self.recommended(seat: seat, plan: plan) }

    public var recommendationName: String {
        guard seat.isDeveloperSeat else { return seat == .unknown ? L10n.tr("保守方案 · 席位待确认", "Conservative · confirm seat") : L10n.tr("节省额度方案", "Request-saving profile") }
        switch plan {
        case .pro: return L10n.tr("专业方案 · 均衡同步", "Professional · balanced sync")
        case .org: return L10n.tr("组织方案 · 加速同步", "Organization · faster sync")
        case .enterprise: return L10n.tr("企业方案 · 高效同步", "Enterprise · efficient sync")
        case .starter: return L10n.tr("节省额度方案", "Request-saving profile")
        case .unknown: return L10n.tr("保守方案 · 所属方案待确认", "Conservative · confirm resource plan")
        case .student: return L10n.tr("保守方案 · 教育额度以实际为准", "Conservative · verify Education limits")
        }
    }

    public var limitExplanation: String {
        let common = L10n.tr("席位以你在文件所属团队中的实际席位为准；其他团队的付费席位不会提高这个文件的额度。PAT 按用户与所属方案共享额度，其他应用或脚本也会消耗。此处是请求建议，不是剩余额度；实际 429 冷却时间始终优先。", "Limits use your actual seat in the team that owns the file. Paid seats in other teams do not increase this file’s limits. PAT requests share limits by user and resource plan with other apps and scripts. These are recommendations, not remaining quota; actual 429 cooldowns always take precedence.")
        let limits: String
        if plan == .student {
            limits = L10n.tr("教育方案没有独立列出的固定额度，先采用保守方案，实际以服务端响应为准。推荐手动同步、按需加载预览；确认适用限制后可自定义。", "Education has no separately documented fixed limit. Use the conservative profile and follow server responses. Manual sync and on-demand previews are recommended; customize after confirming your limits.")
        } else if seat == .view || seat == .collab || plan == .starter {
            limits = L10n.tr("文件内容与图片渲染（Tier 1）可能受月额度限制。官方表格标为最高 20 次/月，并非保证可用次数；目录（Tier 2）最高 5 次/分钟，元信息（Tier 3）最高 10 次/分钟，实际可能更低。推荐手动同步、按需加载预览，并尽量合并请求。", "File content and image rendering (Tier 1) may have monthly limits. The official table lists up to 20 requests/month, not a guaranteed allowance; directories (Tier 2) up to 5/minute and metadata (Tier 3) up to 10/minute. Actual limits may be lower. Prefer manual sync, on-demand previews and batched requests.")
        } else if seat.isDeveloperSeat && [.pro, .org, .enterprise].contains(plan) {
            let numbers: (Int, Int, Int) = plan == .pro ? (10, 25, 50) : plan == .org ? (15, 50, 100) : (20, 100, 150)
            limits = L10n.tr("这个组合的官方表格按分钟限制：Tier 1 文件内容/渲染 \(numbers.0) 次，Tier 2 目录 \(numbers.1) 次，Tier 3 元信息 \(numbers.2) 次。推荐间隔留有余量；下载并发只控制同时处理的任务，不会增加额度。", "For this combination, the official table lists per-minute limits of \(numbers.0) for Tier 1 content/rendering, \(numbers.1) for Tier 2 directories and \(numbers.2) for Tier 3 metadata. Recommended intervals leave headroom. Download concurrency controls simultaneous work; it does not increase quota.")
        } else {
            limits = L10n.tr("此组合的实际额度尚未确认，先采用保守方案。教育方案没有独立列出的固定额度，不能套用企业额度。确认文件所属方案及席位后可恢复相应推荐值，也可自定义。", "Limits for this combination are unconfirmed; use the conservative profile. Education has no separately documented fixed limit and cannot be treated as Enterprise. After confirming the file’s owning plan and your seat, restore its recommended values or customize them.")
        }
        return limits + "\n" + common + "\n" + L10n.tr("官方限流页面的表格与部分示例存在不一致，以上表格数值仅作配置参考；实际服务端响应、Retry-After 和权限检查优先。", "The official rate-limit page has inconsistencies between its table and some examples. These table values are configuration references only; actual server responses, Retry-After and permission checks take precedence.")
    }

    public var summary: String {
        let schedule = backgroundMode == .manual ? "" : L10n.tr("（每 \(syncIntervalMinutes) 分钟）", " (every \(syncIntervalMinutes) min)")
        let previews = automaticPreviews ? L10n.tr("自动加载预览", "automatic previews") : L10n.tr("按需加载预览", "on-demand previews")
        return L10n.tr("\(concurrency) 路下载 · 内容 \(Self.seconds(tier1Interval)) 秒 / 目录 \(Self.seconds(tier2Interval)) 秒 / 元信息 \(Self.seconds(tier3Interval)) 秒 · \(backgroundMode.title)\(schedule) · \(previews) · 每批最多 \(previewBatchSize) 张",
            "\(concurrency) concurrent downloads · content \(Self.seconds(tier1Interval))s / directory \(Self.seconds(tier2Interval))s / metadata \(Self.seconds(tier3Interval))s · \(backgroundMode.title)\(schedule) · \(previews) · up to \(previewBatchSize) images/batch")
    }

    private static func seconds(_ value: TimeInterval) -> String { String(format: "%g", value) }

    private enum CodingKeys: String, CodingKey {
        case seat, plan, concurrency, tier1Interval, tier2Interval, tier3Interval
        case syncIntervalMinutes, backgroundMode, automaticPreviews, previewBatchSize
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // Unknown future labels fall back conservatively while preserving custom numeric settings.
        seat = (try values.decodeIfPresent(String.self, forKey: .seat)).flatMap(FigmaSeatChoice.init(rawValue:)) ?? .unknown
        plan = (try values.decodeIfPresent(String.self, forKey: .plan)).flatMap(FigmaResourcePlan.init(rawValue:)) ?? .unknown
        let fallback = Self.recommended(seat: seat, plan: plan)
        concurrency = try values.decodeIfPresent(Int.self, forKey: .concurrency) ?? fallback.concurrency
        tier1Interval = try values.decodeIfPresent(Double.self, forKey: .tier1Interval) ?? fallback.tier1Interval
        tier2Interval = try values.decodeIfPresent(Double.self, forKey: .tier2Interval) ?? fallback.tier2Interval
        tier3Interval = try values.decodeIfPresent(Double.self, forKey: .tier3Interval) ?? fallback.tier3Interval
        syncIntervalMinutes = try values.decodeIfPresent(Int.self, forKey: .syncIntervalMinutes) ?? fallback.syncIntervalMinutes
        if let mode = try values.decodeIfPresent(String.self, forKey: .backgroundMode) {
            backgroundMode = FigmaBackgroundMode(rawValue: mode) ?? .manual
        } else { backgroundMode = fallback.backgroundMode }
        automaticPreviews = try values.decodeIfPresent(Bool.self, forKey: .automaticPreviews) ?? fallback.automaticPreviews
        previewBatchSize = try values.decodeIfPresent(Int.self, forKey: .previewBatchSize) ?? fallback.previewBatchSize
        self = normalized()
    }
}
