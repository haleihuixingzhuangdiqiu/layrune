import XCTest
@testable import FigmaWorkbenchCore

final class BrowseBackGesturePolicyTests: XCTestCase {
    func testOnlyExplicitDetailSheetOwnsEventsAndChildOrModalBlocksBothSurfaces() {
        XCTAssertTrue(BrowseBackGesturePolicy.allowsWindow(ownsEvent: true, isKeyWindow: true, isSheet: false, supportsDetailSheet: false, hasChildWindow: false, hasModalWindow: false))
        XCTAssertTrue(BrowseBackGesturePolicy.allowsWindow(ownsEvent: true, isKeyWindow: true, isSheet: true, supportsDetailSheet: true, hasChildWindow: false, hasModalWindow: false))
        XCTAssertFalse(BrowseBackGesturePolicy.allowsWindow(ownsEvent: true, isKeyWindow: true, isSheet: true, supportsDetailSheet: false, hasChildWindow: false, hasModalWindow: false))
        for sheet in [false, true] {
            for (owns, key, child, modal) in [(false, true, false, false), (true, false, false, false), (true, true, true, false), (true, true, false, true)] {
                XCTAssertFalse(BrowseBackGesturePolicy.allowsWindow(ownsEvent: owns, isKeyWindow: key, isSheet: sheet, supportsDetailSheet: sheet, hasChildWindow: child, hasModalWindow: modal))
            }
        }
    }
    func testOneNavigationPerPhysicalGestureAndNoMomentumNavigation() {
        var policy = BrowseBackGesturePolicy()
        XCTAssertFalse(policy.receive(phase: .began, physicalX: 12, physicalY: 1, precise: true, momentum: false, allowed: true))
        XCTAssertTrue(policy.receive(phase: .changed, physicalX: 60, physicalY: 1, precise: true, momentum: false, allowed: true))
        XCTAssertFalse(policy.receive(phase: .changed, physicalX: 90, physicalY: 0, precise: true, momentum: false, allowed: true))
        XCTAssertFalse(policy.receive(phase: .ended, physicalX: 0, physicalY: 0, precise: true, momentum: false, allowed: true))
        XCTAssertFalse(policy.receive(phase: .changed, physicalX: 200, physicalY: 0, precise: true, momentum: true, allowed: true))
        XCTAssertTrue(policy.receive(phase: .began, physicalX: 70, physicalY: 0, precise: true, momentum: false, allowed: true))
    }
    func testRightVerticalAndShortGesturesDoNotNavigateEvenAfterDirectionTurns() {
        for (x, y) in [(-20.0, 0.0), (2.0, 25.0)] {
            var policy = BrowseBackGesturePolicy()
            XCTAssertFalse(policy.receive(phase: .began, physicalX: x, physicalY: y, precise: true, momentum: false, allowed: true))
            XCTAssertFalse(policy.receive(phase: .changed, physicalX: 200, physicalY: 0, precise: true, momentum: false, allowed: true))
        }
        var policy = BrowseBackGesturePolicy()
        XCTAssertFalse(policy.receive(phase: .began, physicalX: 20, physicalY: 2, precise: true, momentum: false, allowed: true))
        XCTAssertFalse(policy.receive(phase: .ended, physicalX: 100, physicalY: 0, precise: true, momentum: false, allowed: true))
    }
    func testBlockedStartCannotBecomeNavigationAfterMovingOutOfProtectedRegion() {
        for (precise, momentum, allowed) in [(true, false, false), (false, false, true), (true, true, true)] {
            var policy = BrowseBackGesturePolicy()
            XCTAssertFalse(policy.receive(phase: .began, physicalX: 20, physicalY: 0, precise: precise, momentum: momentum, allowed: allowed))
            XCTAssertFalse(policy.receive(phase: .changed, physicalX: 100, physicalY: 0, precise: true, momentum: false, allowed: true))
        }
    }
    func testNewSheetTextFocusOrHorizontalRegionCancelsPendingGesture() {
        var policy = BrowseBackGesturePolicy()
        XCTAssertFalse(policy.receive(phase: .began, physicalX: 20, physicalY: 0, precise: true, momentum: false, allowed: true))
        XCTAssertFalse(policy.receive(phase: .changed, physicalX: 20, physicalY: 0, precise: true, momentum: false, allowed: false))
        XCTAssertFalse(policy.receive(phase: .changed, physicalX: 100, physicalY: 0, precise: true, momentum: false, allowed: true))
        XCTAssertFalse(policy.receive(phase: .cancelled, physicalX: 0, physicalY: 0, precise: true, momentum: false, allowed: true))
        XCTAssertFalse(policy.receive(phase: .changed, physicalX: 100, physicalY: 0, precise: true, momentum: false, allowed: true))
    }
    func testLiteralLeftAndRightRemainTheSameUnderEitherNaturalScrollPreference() {
        for inverted in [false, true] {
            let leftSample = inverted ? 35.0 : -35.0
            var left = BrowseBackGesturePolicy()
            XCTAssertFalse(left.receiveScroll(phase: .began, deltaX: leftSample, deltaY: 0, directionInverted: inverted, precise: true, momentum: false, allowed: true))
            XCTAssertTrue(left.receiveScroll(phase: .changed, deltaX: leftSample, deltaY: 0, directionInverted: inverted, precise: true, momentum: false, allowed: true))
            var right = BrowseBackGesturePolicy()
            XCTAssertFalse(right.receiveScroll(phase: .began, deltaX: -leftSample, deltaY: 0, directionInverted: inverted, precise: true, momentum: false, allowed: true))
            XCTAssertFalse(right.receiveScroll(phase: .changed, deltaX: -leftSample, deltaY: 0, directionInverted: inverted, precise: true, momentum: false, allowed: true))
        }
    }

}
