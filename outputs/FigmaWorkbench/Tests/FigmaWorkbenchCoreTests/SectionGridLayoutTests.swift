import XCTest
@testable import FigmaWorkbenchCore

final class SectionGridLayoutTests: XCTestCase {
    func testDefaultSizePreservesExistingCardAndPreviewAtExactTwoColumnWidth() {
        let layout = SectionGridLayout(availableWidth: 708)
        XCTAssertEqual(layout.effectiveColumns, 2)
        XCTAssertEqual(layout.tileWidth, 320, accuracy: 0.001)
        XCTAssertEqual(layout.previewHeight, 252, accuracy: 0.001)
        XCTAssertEqual(layout.effectiveHorizontalInset, 24)
        XCTAssertTrue(layout.isAutomatic)
        assertFits(layout, availableWidth: 708)
    }

    func testAutomaticLayoutCrossesThresholdWithoutSqueezingCardsBelowChosenSize() {
        let below = SectionGridLayout(availableWidth: 707.9)
        let at = SectionGridLayout(availableWidth: 708)
        XCTAssertEqual(below.effectiveColumns, 1)
        XCTAssertEqual(at.effectiveColumns, 2)
        XCTAssertGreaterThanOrEqual(below.tileWidth, 320)
        XCTAssertGreaterThanOrEqual(at.tileWidth, 320)
        assertFits(below, availableWidth: 707.9)
        assertFits(at, availableWidth: 708)
    }

    func testAutomaticCardSizeChangesDensityButFixedColumnsIgnoreRememberedSize() {
        let small = SectionGridLayout(availableWidth: 1_300, preferredCardWidth: 240)
        let large = SectionGridLayout(availableWidth: 1_300, preferredCardWidth: 520)
        XCTAssertEqual(small.effectiveColumns, 4)
        XCTAssertEqual(large.effectiveColumns, 2)
        let fixedSmall = SectionGridLayout(availableWidth: 1_300, preferredColumns: 3, preferredCardWidth: 240)
        let fixedLarge = SectionGridLayout(availableWidth: 1_300, preferredColumns: 3, preferredCardWidth: 520)
        XCTAssertEqual(fixedSmall.effectiveColumns, 3)
        XCTAssertEqual(fixedLarge.effectiveColumns, 3)
        XCTAssertEqual(fixedSmall.tileWidth, fixedLarge.tileWidth)
        XCTAssertEqual(fixedLarge.preferredCardWidth, 520)
    }

    func testFixedSixColumnsReduceInNarrowWindowAndRecoverWithoutChangingTarget() {
        let narrow = SectionGridLayout(availableWidth: 900, preferredColumns: 6)
        let wide = SectionGridLayout(availableWidth: 1_600, preferredColumns: 6)
        XCTAssertEqual(narrow.preferredColumns, 6)
        XCTAssertEqual(narrow.effectiveColumns, 3)
        XCTAssertTrue(narrow.isColumnCountReduced)
        XCTAssertGreaterThanOrEqual(narrow.tileWidth, 240)
        XCTAssertEqual(wide.preferredColumns, 6)
        XCTAssertEqual(wide.effectiveColumns, 6)
        XCTAssertFalse(wide.isColumnCountReduced)
        assertFits(narrow, availableWidth: 900)
        assertFits(wide, availableWidth: 1_600)
    }

    func testFixedColumnCountIsAnUpperBoundEvenWithRoomForMore() {
        for columns in 1...6 {
            let layout = SectionGridLayout(availableWidth: 3_000, preferredColumns: columns)
            XCTAssertEqual(layout.effectiveColumns, columns)
            assertFits(layout, availableWidth: 3_000)
        }
        XCTAssertGreaterThan(SectionGridLayout(availableWidth: 3_000).effectiveColumns, 6)
    }

    func testNarrowWindowsReduceGuttersBeforeShrinkingSingleCard() {
        let readable = SectionGridLayout(availableWidth: 256, preferredColumns: 6)
        XCTAssertEqual(readable.effectiveHorizontalInset, 8)
        XCTAssertEqual(readable.tileWidth, 240)
        let tiny = SectionGridLayout(availableWidth: 120, preferredColumns: 6)
        XCTAssertEqual(tiny.effectiveColumns, 1)
        XCTAssertEqual(tiny.effectiveHorizontalInset, 0)
        XCTAssertEqual(tiny.tileWidth, 120)
        XCTAssertLessThanOrEqual(tiny.previewHeight, 120)
        assertFits(readable, availableWidth: 256)
        assertFits(tiny, availableWidth: 120)
    }

    func testCustomSpacingAndInsetsParticipateInColumnCountAndNeverOverflow() {
        let layout = SectionGridLayout(availableWidth: 1_000, gap: 32, horizontalInset: 40, preferredColumns: 4)
        XCTAssertEqual(layout.contentWidth, 920)
        XCTAssertEqual(layout.effectiveColumns, 3)
        XCTAssertEqual(layout.tileWidth, (920 - 64) / 3, accuracy: 0.001)
        assertFits(layout, availableWidth: 1_000)
    }

    func testInvalidPreferencesClampWithoutPropagatingNonfiniteDimensions() {
        XCTAssertEqual(SectionGridLayout.normalizedColumns(Int.min), 0)
        XCTAssertEqual(SectionGridLayout.normalizedColumns(Int.max), 6)
        XCTAssertEqual(SectionGridLayout.normalizedCardWidth(-1), 240)
        XCTAssertEqual(SectionGridLayout.normalizedCardWidth(900), 520)
        for invalid in [Double.nan, Double.infinity, -Double.infinity] {
            XCTAssertEqual(SectionGridLayout.normalizedCardWidth(invalid), 320)
            let layout = SectionGridLayout(availableWidth: invalid, gap: invalid, horizontalInset: invalid,
                                           preferredColumns: Int.max, preferredCardWidth: invalid)
            XCTAssertEqual(layout.effectiveColumns, 1)
            XCTAssertEqual(layout.tileWidth, 0)
            XCTAssertEqual(layout.previewHeight, 0)
            XCTAssertEqual(layout.gap, 20)
            XCTAssertEqual(layout.effectiveHorizontalInset, 0)
        }
        let negative = SectionGridLayout(availableWidth: -5, gap: -2, horizontalInset: -2)
        XCTAssertEqual(negative.tileWidth, 0)
        XCTAssertEqual(negative.gap, 0)
    }

    func testExtremeFiniteGeometryCannotOverflowIntegerConversionOrOutputInfinity() {
        let largest = Double.greatestFiniteMagnitude
        for gap in [0, 20, largest] {
            let layout = SectionGridLayout(availableWidth: largest, gap: gap)
            XCTAssertTrue(layout.tileWidth.isFinite)
            XCTAssertTrue(layout.contentWidth.isFinite)
            XCTAssertTrue(layout.previewHeight.isFinite)
            XCTAssertGreaterThanOrEqual(layout.effectiveColumns, 1)
            XCTAssertLessThanOrEqual(layout.effectiveColumns, 64)
        }
    }

    func testPreviewGrowsWithCardWhileCappingSingleColumnHeight() {
        let small = SectionGridLayout(availableWidth: 288)
        let normal = SectionGridLayout(availableWidth: 368)
        let large = SectionGridLayout(availableWidth: 568, preferredCardWidth: 520)
        let single = SectionGridLayout(availableWidth: 1_600, preferredColumns: 1)
        XCTAssertLessThan(small.previewHeight, normal.previewHeight)
        XCTAssertLessThan(normal.previewHeight, large.previewHeight)
        XCTAssertEqual(normal.previewHeight, 252)
        XCTAssertEqual(single.previewHeight, 420)
    }

    func testWidthsAcrossCommonWindowsAlwaysFitAndRetainReadableMultiColumnCards() {
        for width in stride(from: 0.0, through: 3_840.0, by: 17.25) {
            for columns in 0...6 {
                let layout = SectionGridLayout(availableWidth: width, preferredColumns: columns)
                assertFits(layout, availableWidth: width)
                if layout.effectiveColumns > 1 {
                    XCTAssertGreaterThanOrEqual(layout.tileWidth, 240)
                }
            }
        }
    }

    private func assertFits(_ layout: SectionGridLayout, availableWidth: Double, file: StaticString = #filePath, line: UInt = #line) {
        let occupied = layout.tileWidth * Double(layout.effectiveColumns)
            + layout.gap * Double(layout.effectiveColumns - 1) + 2 * layout.effectiveHorizontalInset
        XCTAssertEqual(occupied, availableWidth, accuracy: 0.00001, file: file, line: line)
        XCTAssertGreaterThanOrEqual(layout.tileWidth, 0, file: file, line: line)
        XCTAssertGreaterThanOrEqual(layout.previewHeight, 0, file: file, line: line)
    }
}
