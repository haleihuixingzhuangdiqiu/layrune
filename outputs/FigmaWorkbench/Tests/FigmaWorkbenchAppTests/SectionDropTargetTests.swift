import Foundation
import XCTest
@testable import FigmaWorkbench

final class SectionDropTargetTests: XCTestCase {
    private let viewport = CGSize(width: 600, height: 500)

    func testFolderWinsWhenScrolledCardExtendsBehindFixedFolderStrip() {
        let frames: [SectionBoardDropTarget: CGRect] = [
            .card("scrolled-card"): CGRect(x: 0, y: -80, width: 300, height: 260),
            .folder("destination"): CGRect(x: 20, y: 8, width: 140, height: 36)
        ]
        XCTAssertEqual(hit(CGPoint(x: 70, y: 25), frames: frames), .folder("destination"))
    }

    func testBlankFolderStripDoesNotReorderAnOffscreenCardOrMoveToAColumn() {
        let frames: [SectionBoardDropTarget: CGRect] = [
            .card("scrolled-card"): CGRect(x: 0, y: -80, width: 500, height: 260),
            .folder("destination"): CGRect(x: 20, y: 8, width: 140, height: 36),
            .column("done"): CGRect(x: 0, y: -100, width: 600, height: 600)
        ]
        XCTAssertNil(hit(CGPoint(x: 250, y: 25), frames: frames))
    }

    func testVisibleRemainderOfScrolledCardIsStillAReorderTarget() {
        let frames: [SectionBoardDropTarget: CGRect] = [
            .card("partly-visible"): CGRect(x: 0, y: -80, width: 300, height: 260)
        ]
        XCTAssertEqual(hit(CGPoint(x: 120, y: 80), frames: frames), .card("partly-visible"))
    }

    func testDroppingOutsideViewportDoesNothingEvenIfMeasuredTargetsExtendBeyondIt() {
        let frames: [SectionBoardDropTarget: CGRect] = [
            .card("oversized"): CGRect(x: -100, y: -100, width: 1000, height: 1000),
            .folder("oversized-folder"): CGRect(x: -100, y: -100, width: 1000, height: 150),
            .end: CGRect(x: -100, y: 400, width: 1000, height: 500)
        ]
        for point in [CGPoint(x: -1, y: 25), CGPoint(x: 100, y: -1),
                      CGPoint(x: 601, y: 100), CGPoint(x: 100, y: 501)] {
            XCTAssertNil(hit(point, frames: frames), "Outside point \(point) must not change organization")
        }
    }

    func testDraggedCardsAreExcludedFromReorderTargets() {
        let frames: [SectionBoardDropTarget: CGRect] = [
            .card("selected-one"): CGRect(x: 10, y: 70, width: 240, height: 300),
            .card("selected-two"): CGRect(x: 280, y: 70, width: 240, height: 300)
        ]
        let excluded: Set<String> = ["selected-one", "selected-two"]
        XCTAssertNil(hit(CGPoint(x: 100, y: 100), frames: frames, excluding: excluded))
        XCTAssertNil(hit(CGPoint(x: 350, y: 100), frames: frames, excluding: excluded))
    }

    func testNoFolderStripLeavesTopOfListAvailableForReordering() {
        let frames: [SectionBoardDropTarget: CGRect] = [
            .card("first"): CGRect(x: 10, y: 0, width: 240, height: 300)
        ]
        XCTAssertEqual(hit(CGPoint(x: 100, y: 25), frames: frames, stripHeight: 0), .card("first"))
    }

    func testFolderFrameCannotCaptureDropBelowFixedStrip() {
        let frames: [SectionBoardDropTarget: CGRect] = [
            .folder("stale-frame"): CGRect(x: 20, y: 8, width: 140, height: 100)
        ]
        XCTAssertNil(hit(CGPoint(x: 70, y: 80), frames: frames))
    }

    func testVisibleColumnAndEndTargetsRemainAvailable() {
        let frames: [SectionBoardDropTarget: CGRect] = [
            .column("done"): CGRect(x: 10, y: 80, width: 240, height: 250),
            .end: CGRect(x: 10, y: 380, width: 500, height: 70)
        ]
        XCTAssertEqual(hit(CGPoint(x: 100, y: 100), frames: frames), .column("done"))
        XCTAssertEqual(hit(CGPoint(x: 100, y: 400), frames: frames), .end)
    }

    func testVisibleFolderCardAcceptsDropWithoutUsingFixedStripTarget() {
        let frames: [SectionBoardDropTarget: CGRect] = [.folderCard("folder"): CGRect(x: 20, y: 80, width: 240, height: 90)]
        XCTAssertEqual(hit(CGPoint(x: 100, y: 110), frames: frames), .folderCard("folder"))
    }
    func testScrolledFolderCardCannotStealFixedStripDrop() {
        let frames: [SectionBoardDropTarget: CGRect] = [.folderCard("folder"): CGRect(x: 20, y: -20, width: 240, height: 90)]
        XCTAssertNil(hit(CGPoint(x: 100, y: 25), frames: frames))
        XCTAssertEqual(hit(CGPoint(x: 100, y: 60), frames: frames), .folderCard("folder"))
    }
    func testOffscreenFolderCardIsNotADropTarget() {
        let frames: [SectionBoardDropTarget: CGRect] = [.folderCard("folder"): CGRect(x: 20, y: -120, width: 240, height: 90)]
        XCTAssertNil(hit(CGPoint(x: 100, y: 80), frames: frames))
    }

    private func hit(_ point: CGPoint, frames: [SectionBoardDropTarget: CGRect],
                     excluding: Set<String> = [], stripHeight: CGFloat = 54) -> SectionBoardDropTarget? {
        SectionDropTargetHitTesting.target(at: point, excluding: excluding, frames: frames,
                                          viewport: viewport, folderStripHeight: stripHeight)
    }
}
