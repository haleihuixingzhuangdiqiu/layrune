import XCTest
@testable import FigmaWorkbenchCore

final class PreviewRenderPlanTests: XCTestCase {
    func testSectionDetailDoesNotReuseQuarterScaleThumbnail() throws {
        let node = section(width: 1600, height: 900)
        let detail = PreviewRenderPlan(node: node, purpose: .detail)
        XCTAssertEqual(detail.scale, 2)
        XCTAssertEqual(detail.targetLongEdge, 3200)
        XCTAssertTrue(detail.needsHigherResolution(width: 400, height: 225))
        XCTAssertFalse(detail.needsHigherResolution(width: 3200, height: 1800))
        XCTAssertEqual(PreviewRenderPlan(node: node, purpose: .thumbnail).scale, 0.5)
        XCTAssertEqual(PreviewRenderPlan(node: node, purpose: .thumbnail).targetLongEdge, 768)
    }

    func testLargeAndTallSectionsStayWithinDetailPixelBudget() throws {
        for (width, height) in [(12000.0, 4000.0), (390.0, 65000.0), (409600.0, 300.0)] {
            let plan = PreviewRenderPlan(node: section(width: width, height: height), purpose: .detail)
            let scale = try XCTUnwrap(plan.scale)
            XCTAssertGreaterThanOrEqual(scale, 0.01)
            XCTAssertLessThanOrEqual(max(width, height) * scale, 4096)
            XCTAssertLessThanOrEqual(try XCTUnwrap(plan.targetLongEdge), 4096)
        }
    }

    func testTooLargeSectionCannotRequestUnboundedImageAtAPIMinimumScale() {
        let plan = PreviewRenderPlan(node: section(width: 500000, height: 100000), purpose: .detail)
        XCTAssertNil(plan.scale)
        XCTAssertFalse(plan.needsHigherResolution(width: 2000, height: 400))
    }

    func testMetadataDimensionsAndRenderRoundingAreHandled() {
        let node = SourceNode(id: "1", name: "Screen", type: "FRAME", pageID: "0", properties: ["width": "\"390\"", "height": "844"])
        let plan = PreviewRenderPlan(node: node, purpose: .detail)
        XCTAssertEqual(plan.targetLongEdge, 1688)
        XCTAssertTrue(plan.needsHigherResolution(width: 390, height: 844))
        XCTAssertFalse(plan.needsHigherResolution(width: 779, height: 1687))
    }

    func testMalformedOrNonfiniteDimensionsDoNotCrashOrPretendToKnowQuality() {
        for properties in [[String: String](), ["absoluteBoundingBox": "broken"], ["width": "nan", "height": "Infinity"], ["width": "-12", "height": "30"]] {
            let node = SourceNode(id: "1", name: "Unknown", type: "SECTION", pageID: "0", properties: properties)
            let plan = PreviewRenderPlan(node: node, purpose: .detail)
            XCTAssertEqual(plan.scale, 0.25)
            XCTAssertNil(plan.targetLongEdge)
            XCTAssertFalse(plan.needsHigherResolution(width: 100, height: 100))
        }
    }

    func testNormalCardsReachRetinaBudgetWithoutQuarterScaleBlur() throws {
        for (width, height) in [(972.0, 2348.0), (1200.0, 900.0), (8000.0, 1800.0)] {
            let plan = PreviewRenderPlan(node: section(width: width, height: height), purpose: .thumbnail)
            let scale = try XCTUnwrap(plan.scale)
            XCTAssertGreaterThanOrEqual(max(width, height) * scale, 768)
            XCTAssertLessThanOrEqual(max(width, height) * scale, 1536)
            XCTAssertEqual(plan.targetLongEdge, 768)
            XCTAssertTrue(plan.needsHigherResolution(width: 243, height: 587))
            XCTAssertFalse(plan.needsHigherResolution(width: 768, height: 500))
        }
    }

    func testThumbnailSizesShareScaleBucketsAndMinimumScaleCannotExceedRenderBudget() {
        let first = PreviewRenderPlan(node: section(width: 1000, height: 900), purpose: .thumbnail)
        let second = PreviewRenderPlan(node: section(width: 1100, height: 700), purpose: .thumbnail)
        XCTAssertEqual(first.scale, second.scale)
        XCTAssertEqual(first.scale, 1)
        let large = PreviewRenderPlan(node: section(width: 120000, height: 400), purpose: .thumbnail)
        XCTAssertEqual(large.scale, 0.01)
        XCTAssertEqual(large.targetLongEdge, 768)
        XCTAssertNil(PreviewRenderPlan(node: section(width: 160000, height: 500), purpose: .thumbnail).scale)
    }

    func testTinySourcesAvoidMeaninglessHugeUpscaling() {
        let plan = PreviewRenderPlan(node: section(width: 80, height: 100), purpose: .thumbnail)
        XCTAssertEqual(plan.scale, 2)
        XCTAssertEqual(plan.targetLongEdge, 200)
        XCTAssertFalse(plan.needsHigherResolution(width: 160, height: 200))
    }

    func testDetailOpenIsOnDemandWhileAutomaticCardsRemainOptional() {
        XCTAssertTrue(PreviewAutomaticRequestPolicy.allowsUpgrade(purpose: .detail, hasCredential: true, isOffline: false,
            hasVisibleConsumer: true, automaticThumbnails: false, alreadyAttempted: false))
        XCTAssertFalse(PreviewAutomaticRequestPolicy.allowsUpgrade(purpose: .thumbnail, hasCredential: true, isOffline: false,
            hasVisibleConsumer: true, automaticThumbnails: false, alreadyAttempted: false))
        XCTAssertTrue(PreviewAutomaticRequestPolicy.allowsUpgrade(purpose: .thumbnail, hasCredential: true, isOffline: false,
            hasVisibleConsumer: true, automaticThumbnails: true, alreadyAttempted: false))
    }

    func testNoAutomaticRequestsWithoutAccessVisibilityOrAfterSameAttempt() {
        for purpose in PreviewImagePurpose.allCases {
            XCTAssertFalse(PreviewAutomaticRequestPolicy.allowsUpgrade(purpose: purpose, hasCredential: false, isOffline: false,
                hasVisibleConsumer: true, automaticThumbnails: true, alreadyAttempted: false))
            XCTAssertFalse(PreviewAutomaticRequestPolicy.allowsUpgrade(purpose: purpose, hasCredential: true, isOffline: true,
                hasVisibleConsumer: true, automaticThumbnails: true, alreadyAttempted: false))
            XCTAssertFalse(PreviewAutomaticRequestPolicy.allowsUpgrade(purpose: purpose, hasCredential: true, isOffline: false,
                hasVisibleConsumer: false, automaticThumbnails: true, alreadyAttempted: false))
            XCTAssertFalse(PreviewAutomaticRequestPolicy.allowsUpgrade(purpose: purpose, hasCredential: true, isOffline: false,
                hasVisibleConsumer: true, automaticThumbnails: true, alreadyAttempted: true))
        }
    }

    private func section(width: Double, height: Double) -> SourceNode {
        SourceNode(id: "1", name: "Section", type: "SECTION", pageID: "0", properties: [
            "absoluteBoundingBox": "{\"x\":0,\"y\":0,\"width\":\(width),\"height\":\(height)}"
        ])
    }
}
