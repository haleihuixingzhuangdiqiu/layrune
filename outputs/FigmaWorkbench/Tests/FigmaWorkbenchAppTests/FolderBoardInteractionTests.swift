import Foundation
import XCTest
@testable import FigmaWorkbench

final class FolderBoardInteractionTests: XCTestCase {
    private let viewport = CGSize(width: 600, height: 500)

    func testFolderCardAndFolderEndAreValidDistinctReorderTargets() {
        let frames: [SectionBoardDropTarget: CGRect] = [
            .folderCard("destination"): CGRect(x: 20, y: 20, width: 240, height: 130),
            .folderEnd: CGRect(x: 20, y: 180, width: 550, height: 60)
        ]
        XCTAssertEqual(hit(CGPoint(x: 100, y: 70), frames: frames), .folderCard("destination"))
        XCTAssertEqual(hit(CGPoint(x: 100, y: 205), frames: frames), .folderEnd)
        XCTAssertNil(hit(CGPoint(x: 100, y: 165), frames: frames), "Empty space must not imply a reorder")
    }

    func testDraggedFolderCannotTargetItself() {
        let frames: [SectionBoardDropTarget: CGRect] = [
            .folderCard("dragged"): CGRect(x: 20, y: 20, width: 240, height: 130)
        ]
        XCTAssertNil(hit(CGPoint(x: 100, y: 70), frames: frames, excluding: ["dragged"]))
    }

    func testEverySelectedFolderIsExcludedWhileUnselectedFolderAndEndRemainValid() {
        let frames: [SectionBoardDropTarget: CGRect] = [
            .folderCard("first"): CGRect(x: 20, y: 20, width: 240, height: 130),
            .folderCard("second"): CGRect(x: 300, y: 20, width: 240, height: 130),
            .folderCard("destination"): CGRect(x: 20, y: 180, width: 240, height: 130),
            .folderEnd: CGRect(x: 20, y: 350, width: 550, height: 60)
        ]
        let selected: Set<String> = ["first", "second"]
        XCTAssertNil(hit(CGPoint(x: 100, y: 70), frames: frames, excluding: selected))
        XCTAssertNil(hit(CGPoint(x: 350, y: 70), frames: frames, excluding: selected))
        XCTAssertEqual(hit(CGPoint(x: 100, y: 230), frames: frames, excluding: selected), .folderCard("destination"))
        XCTAssertEqual(hit(CGPoint(x: 100, y: 375), frames: frames, excluding: selected), .folderEnd)
    }

    func testOutsideViewportCannotHitOversizedOrScrolledFolderTargets() {
        for target in [SectionBoardDropTarget.folderCard("oversized"), .folderEnd] {
            let frames = [target: CGRect(x: -100, y: -100, width: 1000, height: 1000)]
            for point in [CGPoint(x: -1, y: 30), CGPoint(x: 30, y: -1),
                          CGPoint(x: 601, y: 30), CGPoint(x: 30, y: 501)] {
                XCTAssertNil(hit(point, frames: frames), "Outside \(point) must not reorder folders")
            }
        }
    }

    func testOnlyVisiblePartOfScrolledFolderRemainsAvailable() {
        let frames: [SectionBoardDropTarget: CGRect] = [
            .folderCard("partly-visible"): CGRect(x: 20, y: -60, width: 240, height: 130),
            .folderCard("offscreen"): CGRect(x: 300, y: -180, width: 240, height: 130)
        ]
        XCTAssertEqual(hit(CGPoint(x: 100, y: 25), frames: frames), .folderCard("partly-visible"))
        XCTAssertNil(hit(CGPoint(x: 350, y: 25), frames: frames))
    }

    func testSectionCardStatusColumnSectionEndAndFolderChipAreNotFolderTargets() {
        for target in [SectionBoardDropTarget.card("section"), .column("planned"), .end, .folder("chip"), .folder("")] {
            let frames = [target: CGRect(x: 20, y: 20, width: 400, height: 300)]
            XCTAssertNil(hit(CGPoint(x: 100, y: 70), frames: frames), "Folder drag must reject \(target)")
        }
    }

    func testSectionDragIgnoresFolderOnlyEndTarget() {
        let frames: [SectionBoardDropTarget: CGRect] = [.folderEnd: CGRect(x: 20, y: 80, width: 550, height: 60)]
        XCTAssertNil(SectionDropTargetHitTesting.target(at: CGPoint(x: 100, y: 100), excluding: [],
            frames: frames, viewport: viewport, folderStripHeight: 54))
        XCTAssertNil(SectionDropTargetHitTesting.target(at: CGPoint(x: 100, y: 100), excluding: [],
            frames: frames, viewport: viewport, folderStripHeight: 0))
    }

    func testIgnoredFolderEndCannotStealAValidSectionDrop() {
        let frames: [SectionBoardDropTarget: CGRect] = [
            .folderEnd: CGRect(x: 20, y: 80, width: 550, height: 80),
            .column("planned"): CGRect(x: 20, y: 80, width: 240, height: 300)
        ]
        XCTAssertEqual(SectionDropTargetHitTesting.target(at: CGPoint(x: 100, y: 100), excluding: [],
            frames: frames, viewport: viewport, folderStripHeight: 0), .column("planned"))
    }

    private func hit(_ point: CGPoint, frames: [SectionBoardDropTarget: CGRect],
                     excluding: Set<String> = []) -> SectionBoardDropTarget? {
        FolderDropTargetHitTesting.target(at: point, excluding: excluding, frames: frames, viewport: viewport)
    }
}
