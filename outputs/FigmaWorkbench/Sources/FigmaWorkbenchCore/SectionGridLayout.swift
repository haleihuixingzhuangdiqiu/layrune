import Foundation

/// A shared, pure layout calculation for the section overview and its layout controls.
/// Width includes the grid's horizontal gutters. A fixed column count is a target:
/// the visible count decreases in narrow windows without changing that preference.
public struct SectionGridLayout: Equatable, Sendable {
    public static let defaultCardWidth: Double = 320
    public static let minimumCardWidth: Double = 240
    public static let maximumPreferredCardWidth: Double = 520
    public static let defaultGap: Double = 20
    public static let defaultHorizontalInset: Double = 24

    public let preferredColumns: Int
    public let preferredCardWidth: Double
    public let effectiveColumns: Int
    public let tileWidth: Double
    public let previewHeight: Double
    public let effectiveHorizontalInset: Double
    public let gap: Double
    public let contentWidth: Double

    public var isAutomatic: Bool { preferredColumns == 0 }
    public var isColumnCountReduced: Bool { !isAutomatic && effectiveColumns < preferredColumns }

    public init(
        availableWidth: Double,
        gap: Double = SectionGridLayout.defaultGap,
        horizontalInset: Double = SectionGridLayout.defaultHorizontalInset,
        preferredColumns: Int = 0,
        preferredCardWidth: Double = SectionGridLayout.defaultCardWidth
    ) {
        self.preferredColumns = Self.normalizedColumns(preferredColumns)
        self.preferredCardWidth = Self.normalizedCardWidth(preferredCardWidth)
        self.gap = gap.isFinite ? max(0, gap) : Self.defaultGap

        let width = availableWidth.isFinite ? max(0, availableWidth) : 0
        let requestedInset = horizontalInset.isFinite ? max(0, horizontalInset) : Self.defaultHorizontalInset
        // Shrink gutters before sacrificing the minimum readable card width.
        effectiveHorizontalInset = min(requestedInset, max(0, (width - Self.minimumCardWidth) / 2))
        contentWidth = max(0, width - 2 * effectiveHorizontalInset)

        let automatic = self.preferredColumns == 0
        let minimumWidth = automatic ? self.preferredCardWidth : Self.minimumCardWidth
        // The cap only guards impossible/corrupt geometry from allocating huge grids.
        // Normal auto layout may exceed the six explicitly selectable fixed columns.
        let columnLimit = automatic ? 64 : self.preferredColumns
        let fittingColumns: Int
        if contentWidth < minimumWidth {
            fittingColumns = 1
        } else {
            // Subtraction first prevents overflow from contentWidth + gap.
            let additional = floor((contentWidth - minimumWidth) / (minimumWidth + self.gap))
            fittingColumns = 1 + Int(min(Double(columnLimit - 1), max(0, additional)))
        }
        effectiveColumns = max(1, min(columnLimit, fittingColumns))
        tileWidth = max(0, (contentWidth - Double(effectiveColumns - 1) * self.gap) / Double(effectiveColumns))
        // Retain the current 320 × 252 preview at the default size. Bigger cards
        // grow their preview too; the cap keeps a one-column view easy to browse.
        previewHeight = min(420, max(min(176, tileWidth), tileWidth * (252 / 320)))
    }

    public static func normalizedColumns(_ value: Int) -> Int {
        min(6, max(0, value))
    }

    public static func normalizedCardWidth(_ value: Double) -> Double {
        guard value.isFinite else { return defaultCardWidth }
        return min(maximumPreferredCardWidth, max(minimumCardWidth, value))
    }
}
