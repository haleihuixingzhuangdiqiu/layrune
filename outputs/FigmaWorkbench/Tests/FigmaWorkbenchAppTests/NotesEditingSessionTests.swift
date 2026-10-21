import XCTest
@testable import FigmaWorkbench

final class NotesEditingSessionTests: XCTestCase {
    @MainActor func testBrowsingAndCancelNeverWriteAndResumeRetainsDraft() {
        let session = NotesEditingSession(notes: "Saved notes")
        XCTAssertFalse(session.editing); XCTAssertFalse(session.isDirty)
        var writes: [String] = []
        XCTAssertFalse(session.save(currentNotes: "Saved notes") { writes.append($0); return true })
        session.begin(); session.draft = "Unsaved notes"; session.cancel()
        XCTAssertFalse(session.editing); XCTAssertTrue(session.isDirty); XCTAssertEqual(session.saved, "Saved notes")
        session.refresh(notes: "New external notes")
        XCTAssertEqual(session.draft, "Unsaved notes", "Refresh must not discard a suspended draft")
        session.begin(); XCTAssertEqual(session.draft, "Unsaved notes"); XCTAssertTrue(writes.isEmpty)
    }
    @MainActor func testSaveFailureAndConcurrentChangePreserveDraftThenSuccessfulSaveEndsEditing() {
        let session = NotesEditingSession(notes: "Original")
        session.begin(); session.draft = "Draft"
        XCTAssertFalse(session.save(currentNotes: "Original") { _ in false })
        XCTAssertTrue(session.editing); XCTAssertTrue(session.isDirty); XCTAssertTrue(session.saveFailed)
        var writes = 0
        XCTAssertFalse(session.save(currentNotes: "Changed externally") { _ in writes += 1; return true })
        XCTAssertEqual(writes, 0); XCTAssertEqual(session.draft, "Draft")
        XCTAssertTrue(session.save(currentNotes: "Original") { value in XCTAssertEqual(value, "Draft"); writes += 1; return true })
        XCTAssertEqual(writes, 1); XCTAssertFalse(session.editing); XCTAssertFalse(session.isDirty)
        XCTAssertFalse(session.save(currentNotes: "Draft") { _ in XCTFail("Duplicate save"); return true })
    }
    @MainActor func testDiscardOnlyAffectsDraftAndCleanSessionRefreshesExternalChanges() {
        let session = NotesEditingSession(notes: "Original")
        session.begin(); session.draft = "Draft"; session.cancel(); session.discard()
        XCTAssertEqual(session.draft, "Original"); XCTAssertFalse(session.isDirty)
        session.refresh(notes: "Updated"); XCTAssertEqual(session.draft, "Updated"); XCTAssertEqual(session.saved, "Updated")
    }
}
