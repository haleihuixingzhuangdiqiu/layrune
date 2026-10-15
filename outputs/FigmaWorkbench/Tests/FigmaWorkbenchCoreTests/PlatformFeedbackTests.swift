import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class PlatformFeedbackTests: XCTestCase {
    private let origin="https://feedback.example.test", user="synthetic-user"
    private func temporaryFile() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("figman-feedback-" + UUID().uuidString).appendingPathComponent("outbox.json") }
    private func writeLegacy(_ items:[PendingPlatformFeedback],to url:URL) throws {
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        try JSONEncoder().encode(items).write(to:url)
    }
    private func item(_ text:String) -> PendingPlatformFeedback { .init(serviceOrigin:origin,userID:user,message:text) }

    func testUnicodeScalarBoundariesAndECMAScriptWhitespace() throws {
        for text in [String(repeating:"😀",count:2500),String(repeating:"😀",count:4000),String(repeating:"e\u{0301}",count:2000),String(repeating:"👩‍💻",count:1333)+"a"] {
            XCTAssertTrue(PlatformFeedbackText.isValid(text));XCTAssertNoThrow(try PlatformFeedbackText.validated(text))
        }
        for text in ["", " \n\u{FEFF}",String(repeating:"😀",count:4001),String(repeating:"e\u{0301}",count:2000)+"a",String(repeating:"👩‍💻",count:1333)+"ab"] {XCTAssertFalse(PlatformFeedbackText.isValid(text));XCTAssertThrowsError(try PlatformFeedbackText.validated(text))}
        XCTAssertEqual(PlatformFeedbackText.normalized("\u{FEFF}  sample \u{3000}"),"sample")
        XCTAssertEqual(PlatformFeedbackText.normalized("\u{0085}"),"\u{0085}") // JS trim deliberately retains NEL.
        XCTAssertEqual(PlatformFeedbackText.count("👩‍💻"),3)
        XCTAssertEqual(PlatformFeedbackText.count("e\u{0301}"),2)
    }
    func testLegacyInvalidItemPersistsWithoutStarvingLaterFeedback() async throws {
        let path=temporaryFile();defer{try? FileManager.default.removeItem(at:path.deletingLastPathComponent())}
        let bad=item(String(repeating:"x",count:4001)),good=item("Good feedback")
        try writeLegacy([bad,good],to:path)
        let store=PlatformFeedbackOutbox(url:path),recorder=FeedbackSendRecorder()
        let result=await store.retry(serviceOrigin:origin,userID:user) {try await recorder.send($0)}
        XCTAssertEqual(result.sentCount,1);XCTAssertEqual(result.rejectedCount,1);XCTAssertNil(result.pausedError)
        let remaining=try await PlatformFeedbackOutbox(url:path).items(serviceOrigin:origin,userID:user)
        XCTAssertEqual(remaining.count,1);XCTAssertEqual(remaining.first?.message,bad.message);XCTAssertEqual(remaining.first?.failure,.invalidInput)
        let sent=await recorder.ids;XCTAssertEqual(sent,[good.id])
        _ = await store.retry(serviceOrigin:origin,userID:user) {try await recorder.send($0)}
        let after=await recorder.ids;XCTAssertEqual(after,[good.id],"Rejected items wait for explicit correction")
    }
    func testPermanentHTTPRejectionsContinueToNextItem() async throws {
        for failure in [PlatformError.invalidInput,.conflict,.server(400),.server(413),.server(422)] {
            let path=temporaryFile();defer{try? FileManager.default.removeItem(at:path.deletingLastPathComponent())}
            let first=item("First feedback"),second=item("Second feedback"),store=PlatformFeedbackOutbox(url:path)
            try await store.append(first);try await store.append(second)
            let recorder=FeedbackSendRecorder(failure:failure)
            let result=await store.retry(serviceOrigin:origin,userID:user) {try await recorder.send($0)}
            XCTAssertEqual(result.sentCount,1);XCTAssertEqual(result.rejectedCount,1)
            let sent=await recorder.ids;XCTAssertEqual(sent,[first.id,second.id])
            let remaining=try await store.items(serviceOrigin:origin,userID:user);XCTAssertEqual(remaining.first?.id,first.id);XCTAssertNotNil(remaining.first?.failure)
        }
    }
    func testAuthRateLimitAndUncertainFailuresPauseBatchAndKeepKeys() async throws {
        for failure in [PlatformError.signInRequired,.forbidden,.rateLimited,.network,.responseInvalid,.redirectRejected,.server(503),.server(408)] {
            let path=temporaryFile();defer{try? FileManager.default.removeItem(at:path.deletingLastPathComponent())}
            let first=item("First feedback"),second=item("Second feedback"),store=PlatformFeedbackOutbox(url:path)
            try await store.append(first);try await store.append(second)
            let recorder=FeedbackSendRecorder(failure:failure)
            let result=await store.retry(serviceOrigin:origin,userID:user) {try await recorder.send($0)}
            XCTAssertEqual(result.pausedError,failure);XCTAssertEqual(result.sentCount,0)
            let sent=await recorder.ids;XCTAssertEqual(sent,[first.id])
            let remaining=try await store.items(serviceOrigin:origin,userID:user);XCTAssertEqual(remaining,[first,second])
            do {_ = try await store.editRejected(first.id,serviceOrigin:origin,userID:user,message:"Changed uncertain request");XCTFail("Unknown delivery must keep original request")}catch{XCTAssertEqual(error as? PlatformError,.conflict)}
            _ = await store.retry(serviceOrigin:origin,userID:user) {try await recorder.send($0)}
            let resumed=await recorder.ids;XCTAssertEqual(resumed,[first.id,first.id,second.id])
        }
    }
    func testEditedRejectionGetsNewKeyAndHistorySurvivesSuccessfulDelivery() async throws {
        let path=temporaryFile();defer{try? FileManager.default.removeItem(at:path.deletingLastPathComponent())}
        let first=item("Original rejected content"),store=PlatformFeedbackOutbox(url:path)
        try await store.append(first)
        _ = await store.retry(serviceOrigin:origin,userID:user) {_ in throw PlatformError.conflict}
        do {_ = try await store.editRejected(first.id,serviceOrigin:origin,userID:"other-user",message:"Unauthorized edit");XCTFail()}catch{XCTAssertEqual(error as? PlatformError,.conflict)}
        let corrected=try await store.editRejected(first.id,serviceOrigin:origin,userID:user,message:"Corrected feedback")
        XCTAssertNotEqual(corrected.id,first.id);XCTAssertEqual(corrected.revisions?.first?.message,first.message);XCTAssertEqual(corrected.revisions?.first?.id,first.id);XCTAssertNil(corrected.failure)
        let recorder=FeedbackSendRecorder()
        let result=await store.retry(serviceOrigin:origin,userID:user) {try await recorder.send($0)}
        XCTAssertEqual(result.sentCount,1)
        let reopened=PlatformFeedbackOutbox(url:path),pending=try await reopened.items(serviceOrigin:origin,userID:user),history=try await reopened.history(serviceOrigin:origin,userID:user)
        XCTAssertTrue(pending.isEmpty);XCTAssertEqual(history.count,1);XCTAssertEqual(history.first?.message,corrected.message);XCTAssertEqual(history.first?.revisions,corrected.revisions)
        let other=try await reopened.history(serviceOrigin:origin,userID:"other-user");XCTAssertTrue(other.isEmpty)
        _ = await reopened.retry(serviceOrigin:origin,userID:user) {try await recorder.send($0)}
        let sent=await recorder.ids;XCTAssertEqual(sent,[corrected.id],"Delivered history is never resent")
    }
    func testUnchangedExplicitRetryPreservesIdAndOriginalRecord() async throws {
        let path=temporaryFile();defer{try? FileManager.default.removeItem(at:path.deletingLastPathComponent())}
        let original=item("Unchanged feedback"),store=PlatformFeedbackOutbox(url:path)
        try await store.append(original);_ = await store.retry(serviceOrigin:origin,userID:user) {_ in throw PlatformError.invalidInput}
        let retry=try await store.editRejected(original.id,serviceOrigin:origin,userID:user,message:original.message)
        XCTAssertEqual(retry.id,original.id);XCTAssertEqual(retry.revisions?.first?.message,original.message);XCTAssertNil(retry.failure)
    }
    func testCanonicallyEquivalentCorrectionUsesNewPayloadAndKey() async throws {
        let path=temporaryFile();defer{try? FileManager.default.removeItem(at:path.deletingLastPathComponent())}
        let decomposed=String(repeating:"e\u{0301}",count:2001),corrected=String(repeating:"é",count:2001)
        XCTAssertEqual(decomposed,corrected,"Swift String equality is canonical, but request payloads are byte-distinct")
        XCTAssertFalse(PlatformFeedbackText.isValid(decomposed));XCTAssertTrue(PlatformFeedbackText.isValid(corrected))
        var legacy=item(decomposed);legacy.failure = .invalidInput;try writeLegacy([legacy],to:path)
        let store=PlatformFeedbackOutbox(url:path),edited=try await store.editRejected(legacy.id,serviceOrigin:origin,userID:user,message:corrected)
        XCTAssertNotEqual(edited.id,legacy.id);XCTAssertTrue(edited.message.utf8.elementsEqual(corrected.utf8))
        let result=await store.retry(serviceOrigin:origin,userID:user) {_ in}
        XCTAssertEqual(result.sentCount,1)
        let history=try await store.history(serviceOrigin:origin,userID:user)
        XCTAssertTrue(history.first?.revisions?.first?.message.utf8.elementsEqual(decomposed.utf8) == true)
    }
    func testCancellationDoesNotRejectOrLoseFeedback() async throws {
        let path=temporaryFile();defer{try? FileManager.default.removeItem(at:path.deletingLastPathComponent())}
        let first=item("First feedback"),second=item("Second feedback"),store=PlatformFeedbackOutbox(url:path)
        try await store.append(first);try await store.append(second)
        let result=await store.retry(serviceOrigin:origin,userID:user) {_ in throw CancellationError()}
        XCTAssertTrue(result.cancelled);XCTAssertNil(result.pausedError)
        let remaining=try await store.items(serviceOrigin:origin,userID:user);XCTAssertEqual(remaining,[first,second])
    }
    func testOversizeEditCannotWriteAnUnreadableQueueOrLoseOriginal() async throws {
        let path=temporaryFile();defer{try? FileManager.default.removeItem(at:path.deletingLastPathComponent())}
        var legacy=item(String(repeating:"x",count:8*1024*1024-1024));legacy.failure = .invalidInput
        try writeLegacy([legacy],to:path);let before=try Data(contentsOf:path)
        XCTAssertLessThan(before.count,8*1024*1024)
        let store=PlatformFeedbackOutbox(url:path)
        do {_ = try await store.editRejected(legacy.id,serviceOrigin:origin,userID:user,message:String(repeating:"a",count:4000));XCTFail("Write must reject before replacing existing data")}catch{XCTAssertEqual(error as? PlatformError,.feedbackStorage)}
        XCTAssertEqual(try Data(contentsOf:path),before)
        do {try await store.append(item(String(repeating:"a",count:4000)));XCTFail("Oversize append must preserve existing data")}catch{XCTAssertEqual(error as? PlatformError,.feedbackStorage)}
        XCTAssertEqual(try Data(contentsOf:path),before)
        let remaining=try await store.items(serviceOrigin:origin,userID:user);XCTAssertEqual(remaining,[legacy])
    }
    func testInvalidNewFeedbackNeverEntersQueue() async throws {
        let path=temporaryFile();defer{try? FileManager.default.removeItem(at:path.deletingLastPathComponent())}
        let store=PlatformFeedbackOutbox(url:path)
        do{try await store.append(item(String(repeating:"😀",count:4001)));XCTFail()}catch{XCTAssertEqual(error as? PlatformError,.invalidInput)}
        XCTAssertFalse(FileManager.default.fileExists(atPath:path.path))
    }
}
private actor FeedbackSendRecorder {
    var ids:[String]=[]
    var failure:PlatformError?
    init(failure:PlatformError?=nil){self.failure=failure}
    func send(_ item:PendingPlatformFeedback) throws {ids.append(item.id);if let failure{self.failure=nil;throw failure}}
}
