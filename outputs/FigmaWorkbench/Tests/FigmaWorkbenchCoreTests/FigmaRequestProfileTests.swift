import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class FigmaRequestProfileTests: XCTestCase {
    func testOnlyPaidDeveloperSeatsRecommendAutomaticContentAndPreviews() {
        for seat in FigmaSeatChoice.allCases {
            for plan in FigmaResourcePlan.allCases {
                let value = FigmaRequestSettings.recommended(seat: seat, plan: plan)
                let eligible = seat.isDeveloperSeat && [.pro, .org, .enterprise].contains(plan)
                XCTAssertEqual(value.automaticPreviews, eligible, "\(seat) / \(plan)")
                XCTAssertEqual(value.backgroundMode, eligible ? .fullSync : .manual)
                XCTAssertTrue(value.isRecommended)
                XCTAssertEqual(value.previewBatchSize, 100)
                XCTAssertGreaterThanOrEqual(value.concurrency, 4)
                XCTAssertFalse(value.limitExplanation.isEmpty)
            }
        }
        XCTAssertTrue(FigmaRequestSettings.recommended(seat: .full, plan: .starter).limitExplanation.contains("月"))
        XCTAssertTrue(FigmaRequestSettings.recommended(seat: .full, plan: .student).limitExplanation.contains("没有独立列出的固定额度"))
    }

    func testPaidRecommendationKeepsHeadroomUnderEachDocumentedRate() {
        let rates: [(FigmaResourcePlan, [Double], Int)] = [(.pro, [10, 25, 50], 4), (.org, [15, 50, 100], 6), (.enterprise, [20, 100, 150], 8)]
        for (plan, limits, concurrency) in rates {
            let value = FigmaRequestSettings.recommended(seat: .dev, plan: plan)
            let intervals = [value.tier1Interval, value.tier2Interval, value.tier3Interval]
            for (interval, limit) in zip(intervals, limits) { XCTAssertLessThan(60 / interval, limit) }
            XCTAssertEqual(value.concurrency, concurrency)
            XCTAssertEqual(value.syncIntervalMinutes, 30)
        }
    }

    func testCustomControlsRoundTripAndRestoreRecommendation() throws {
        let recommended = FigmaRequestSettings.recommended(seat: .dev, plan: .org)
        var custom = recommended
        custom.concurrency = 3; custom.tier1Interval = 20; custom.tier2Interval = 25; custom.tier3Interval = 30
        custom.backgroundMode = .checkOnly; custom.syncIntervalMinutes = 45
        custom.automaticPreviews = false; custom.previewBatchSize = 35
        XCTAssertFalse(custom.isRecommended)
        let decoded = try JSONDecoder().decode(FigmaRequestSettings.self, from: JSONEncoder().encode(custom))
        XCTAssertEqual(custom, decoded)
        XCTAssertEqual(FigmaRequestSettings.recommended(seat: custom.seat, plan: custom.plan), recommended)
    }

    func testMissingFieldsUseMatchingRecommendationsAndFutureLabelsStayConservative() throws {
        let decoder = JSONDecoder()
        let paid = try decoder.decode(FigmaRequestSettings.self, from: Data(#"{"seat":"dev","plan":"enterprise"}"#.utf8))
        XCTAssertEqual(paid, .recommended(seat: .dev, plan: .enterprise))
        let unknown = try decoder.decode(FigmaRequestSettings.self, from: Data(#"{"seat":"future-seat","plan":"future-plan","backgroundMode":"future-mode","concurrency":5}"#.utf8))
        XCTAssertEqual(unknown.seat, .unknown); XCTAssertEqual(unknown.plan, .unknown)
        XCTAssertEqual(unknown.backgroundMode, .manual); XCTAssertFalse(unknown.automaticPreviews)
        XCTAssertEqual(unknown.concurrency, 5)
    }

    func testInitDecodeAndNormalizationBoundEveryNumericControl() throws {
        let invalid = FigmaRequestSettings(concurrency: 99, tier1Interval: .infinity, tier2Interval: -10, tier3Interval: .nan,
            syncIntervalMinutes: -99, previewBatchSize: 0)
        XCTAssertEqual(invalid.concurrency, 8); XCTAssertEqual(invalid.tier1Interval, 6)
        XCTAssertEqual(invalid.tier2Interval, 0.1); XCTAssertEqual(invalid.tier3Interval, 6.5)
        XCTAssertEqual(invalid.syncIntervalMinutes, 5); XCTAssertEqual(invalid.previewBatchSize, 1)
        let decoded = try JSONDecoder().decode(FigmaRequestSettings.self, from: Data(#"{"concurrency":0,"tier1Interval":10000,"tier2Interval":0,"tier3Interval":10000,"syncIntervalMinutes":999999,"previewBatchSize":101}"#.utf8))
        XCTAssertEqual(decoded.concurrency, 1); XCTAssertEqual(decoded.tier1Interval, 3600)
        XCTAssertEqual(decoded.tier2Interval, 0.1); XCTAssertEqual(decoded.tier3Interval, 3600)
        XCTAssertEqual(decoded.syncIntervalMinutes, 1440); XCTAssertEqual(decoded.previewBatchSize, 100)
        var edited = decoded; edited.concurrency = -1; edited.tier1Interval = .nan
        XCTAssertEqual(edited.normalized().concurrency, 1); XCTAssertEqual(edited.normalized().tier1Interval, 6)
    }
}
