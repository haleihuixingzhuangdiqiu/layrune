import XCTest
@testable import FigmaWorkbench

final class SectionContextSelectionTests: XCTestCase {
    func testSelectedCardTargetsEntireSelectionInVisibleDisplayOrder() {
        XCTAssertEqual(SectionContextSelection.ids(clickedID: "b", selectedIDs: ["a", "b", "d"],
                                                   visibleIDs: ["d", "c", "b", "a"]), ["d", "b", "a"])
    }

    func testUnselectedCardTargetsOnlyItselfWithoutBorrowingOtherSelection() {
        XCTAssertEqual(SectionContextSelection.ids(clickedID: "c", selectedIDs: ["a", "b"],
                                                   visibleIDs: ["a", "b", "c"]), ["c"])
    }

    func testHiddenFilteredAndStaleSelectionNeverReenterTheScope() {
        XCTAssertEqual(SectionContextSelection.ids(clickedID: "b", selectedIDs: ["hidden", "old", "a", "b"],
                                                   visibleIDs: ["b", "a"]), ["b", "a"])
        XCTAssertEqual(SectionContextSelection.ids(clickedID: "hidden", selectedIDs: ["hidden", "a", "b"],
                                                   visibleIDs: ["b", "a"]), [])
    }

    func testEmptySelectionOrListAndInvalidClickedIDStaySafe() {
        XCTAssertEqual(SectionContextSelection.ids(clickedID: "a", selectedIDs: [], visibleIDs: ["a", "b"]), ["a"])
        XCTAssertEqual(SectionContextSelection.ids(clickedID: "a", selectedIDs: ["a"], visibleIDs: []), [])
        XCTAssertEqual(SectionContextSelection.ids(clickedID: "missing", selectedIDs: [], visibleIDs: ["a"]), [])
        XCTAssertEqual(SectionContextSelection.ids(clickedID: "", selectedIDs: ["", "a"], visibleIDs: ["", "a"]), [])
    }

    func testRepeatedVisibleIDsProduceOneOperationPerSelectedCard() {
        XCTAssertEqual(SectionContextSelection.ids(clickedID: "b", selectedIDs: ["a", "b", ""],
                                                   visibleIDs: ["", "b", "b", "c", "a", "a"]), ["b", "a"])
    }
}
