import Foundation

/// Detail renders are sized for inspection, independently of inexpensive board thumbnails.
/// The 4096-pixel ceiling also bounds the decoded viewer image to its existing memory budget.
public struct PreviewRenderPlan: Equatable, Sendable {
    public let scale: Double?
    public let targetLongEdge: Int?

    public init(node: SourceNode, purpose: PreviewImagePurpose) {
        let fallback = node.type.uppercased() == "SECTION" ? 0.25 : 1.0
        guard let edge = Self.longEdge(node) else {
            scale = fallback; targetLongEdge = nil; return
        }
        let requested = min(2, Double(purpose.maximumDimension) / edge)
        // Figma accepts scales >= 0.01. Do not silently exceed the size budget on giant canvases.
        let minimumScaleIsSafe = purpose == .thumbnail
            ? edge * 0.01 <= Double(purpose.maximumDimension * 2) : requested >= 0.01
        guard minimumScaleIsSafe else { scale = nil; targetLongEdge = nil; return }
        let bounded: Double
        if purpose == .thumbnail {
            // Reuse a few rendering scales so visible cards batch together. The encoded
            // render can be up to 2x the 768-pixel target; decode still stops at 768.
            bounded = [0.01, 0.02, 0.04, 0.08, 0.125, 0.25, 0.5, 1, 2].first { $0 >= requested } ?? 2
        } else {
            bounded = max(0.01, floor(requested * 10_000) / 10_000)
        }
        scale = bounded
        targetLongEdge = min(purpose.maximumDimension, max(1, Int(ceil(edge * bounded))))
    }

    public func needsHigherResolution(width: Int, height: Int) -> Bool {
        guard let targetLongEdge, width > 0, height > 0 else { return false }
        // Absorb renderer rounding, while identifying old quarter-scale previews reliably.
        return Double(max(width, height)) < Double(targetLongEdge) * 0.9
    }

    private static func longEdge(_ node: SourceNode) -> Double? {
        struct Bounds: Decodable { let width: Double; let height: Double }
        if let raw = node.properties["absoluteBoundingBox"],
           let box = try? JSONDecoder().decode(Bounds.self, from: Data(raw.utf8)),
           box.width.isFinite, box.height.isFinite, box.width > 0, box.height > 0 {
            return max(box.width, box.height)
        }
        func number(_ raw: String?) -> Double? {
            guard let raw else { return nil }
            if let number = Double(raw) { return number }
            guard let decoded = try? JSONDecoder().decode(String.self, from: Data(raw.utf8)) else { return nil }
            return Double(decoded)
        }
        guard let width = number(node.properties["width"]), let height = number(node.properties["height"]),
              width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        return max(width, height)
    }
}

/// Opening a detail is an explicit on-demand action; background card loading remains optional.
public enum PreviewAutomaticRequestPolicy {
    public static func allowsUpgrade(purpose: PreviewImagePurpose, hasCredential: Bool, isOffline: Bool,
                                     hasVisibleConsumer: Bool, automaticThumbnails: Bool, alreadyAttempted: Bool) -> Bool {
        hasCredential && !isOffline && hasVisibleConsumer && !alreadyAttempted &&
            (purpose == .detail || automaticThumbnails)
    }
}
