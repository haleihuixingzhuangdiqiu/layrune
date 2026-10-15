import Foundation

public enum PreviewImagePurpose: String, CaseIterable, Sendable {
    case thumbnail, detail

    public var maximumDimension: Int { self == .thumbnail ? 768 : 4096 }
    public var defaultByteLimit: Int { 128 * 1024 * 1024 }
}

/// Accounting for decoded bitmaps, independent of AppKit and disk originals.
/// A visible consumer pins its image. Temporary visible overage is reported and is
/// reclaimed as soon as its last consumer leaves; it never blanks an on-screen image.
public struct PreviewMemoryBudget: Sendable {
    private struct Entry: Sendable {
        let purpose: PreviewImagePurpose
        let byteCost: Int
        var lastUse: UInt64
    }
    private var entries: [String: Entry] = [:]
    private var consumers: [UUID: String] = [:]
    private var clock: UInt64 = 0
    private let limits: [PreviewImagePurpose: Int]
    public private(set) var peakVisibleOverageBytes = 0

    public init(thumbnailBytes: Int = PreviewImagePurpose.thumbnail.defaultByteLimit,
                detailBytes: Int = PreviewImagePurpose.detail.defaultByteLimit) {
        limits = [.thumbnail: max(0, thumbnailBytes), .detail: max(0, detailBytes)]
    }

    public var count: Int { entries.count }
    public var totalByteCost: Int { entries.values.reduce(0) { $0 + $1.byteCost } }
    public func byteCost(for purpose: PreviewImagePurpose) -> Int {
        entries.values.filter { $0.purpose == purpose }.reduce(0) { $0 + $1.byteCost }
    }
    public var visibleOverageBytes: Int {
        PreviewImagePurpose.allCases.reduce(0) { $0 + max(0, byteCost(for: $1) - (limits[$1] ?? 0)) }
    }
    public func isRetained(_ key: String) -> Bool { consumers.values.contains(key) }

    public mutating func touch(_ key: String) {
        guard entries[key] != nil else { return }
        clock &+= 1; entries[key]?.lastUse = clock
    }

    @discardableResult
    public mutating func retain(_ key: String, consumer: UUID) -> [String] {
        consumers[consumer] = key
        touch(key)
        return trim()
    }

    @discardableResult
    public mutating func release(consumer: UUID) -> [String] {
        consumers.removeValue(forKey: consumer)
        return trim()
    }

    @discardableResult
    public mutating func insert(_ key: String, purpose: PreviewImagePurpose, byteCost: Int) -> [String] {
        clock &+= 1
        entries[key] = Entry(purpose: purpose, byteCost: max(0, byteCost), lastUse: clock)
        return trim()
    }

    /// Invalidation removes the old pixels but preserves live consumers for a reload.
    public mutating func remove(_ key: String) { entries.removeValue(forKey: key) }
    public mutating func removeAll() {
        entries.removeAll(); consumers.removeAll(); clock = 0; peakVisibleOverageBytes = 0
    }

    private mutating func trim() -> [String] {
        let pinned = Set(consumers.values)
        var removed: [String] = []
        for purpose in PreviewImagePurpose.allCases {
            var cost = byteCost(for: purpose)
            let limit = limits[purpose] ?? 0
            guard cost > limit else { continue }
            let candidates = entries.filter { $0.value.purpose == purpose && !pinned.contains($0.key) }
                .sorted { $0.value.lastUse < $1.value.lastUse }
            for (key, entry) in candidates where cost > limit {
                entries.removeValue(forKey: key); cost -= entry.byteCost; removed.append(key)
            }
        }
        peakVisibleOverageBytes = max(peakVisibleOverageBytes, visibleOverageBytes)
        return removed
    }
}
