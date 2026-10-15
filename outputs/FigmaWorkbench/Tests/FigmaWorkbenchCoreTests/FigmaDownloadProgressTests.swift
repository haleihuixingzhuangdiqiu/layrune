import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class FigmaDownloadProgressTests: XCTestCase {
    func testByteEventsAreThrottledAndFinalBytesAreAlwaysReported() {
        let state = DownloadProgressTestState()
        let delegate = FigmaDownloadProgressDelegate(progress: { state.append($0) }, clock: { state.time })
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        // This task is never resumed; delegate events below are an entirely local fixture.
        let url = URL(string: "https://api.figma.com/v1/files/Fixture")!
        let task = session.downloadTask(with: url)
        delegate.urlSession(session, downloadTask: task, didWriteData: 10, totalBytesWritten: 10, totalBytesExpectedToWrite: 100)
        state.advance(to: 0.1)
        delegate.urlSession(session, downloadTask: task, didWriteData: 20, totalBytesWritten: 30, totalBytesExpectedToWrite: 100)
        XCTAssertEqual(state.events, [.downloading(bytes: 10, total: 100)])
        state.advance(to: 0.31)
        delegate.urlSession(session, downloadTask: task, didWriteData: 20, totalBytesWritten: 50, totalBytesExpectedToWrite: 100)
        state.advance(to: 0.4)
        delegate.urlSession(session, downloadTask: task, didWriteData: 30, totalBytesWritten: 80, totalBytesExpectedToWrite: 100)
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Length": "100"])!
        delegate.reportCompletion(bytes: 100, response: response)
        XCTAssertEqual(state.events, [.downloading(bytes: 10, total: 100), .downloading(bytes: 50, total: 100),
                                      .downloading(bytes: 100, total: 100)])
        state.advance(to: 1)
        delegate.urlSession(session, downloadTask: task, didWriteData: 1, totalBytesWritten: 101, totalBytesExpectedToWrite: 101)
        XCTAssertEqual(state.events.count, 3, "Late callbacks cannot overwrite completion")
    }

    func testUnknownOrCompressedLengthsNeverBecomeInventedPercentages() {
        let state = DownloadProgressTestState()
        let delegate = FigmaDownloadProgressDelegate(progress: { state.append($0) }, clock: { state.time })
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let url = URL(string: "https://api.figma.com/v1/files/Fixture")!
        let task = session.downloadTask(with: url)
        delegate.urlSession(session, downloadTask: task, didWriteData: 10, totalBytesWritten: 10, totalBytesExpectedToWrite: NSURLSessionTransferSizeUnknown)
        XCTAssertEqual(state.events.last, .downloading(bytes: 10, total: nil))
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Length": "15", "Content-Encoding": "gzip"])!
        delegate.reportCompletion(bytes: 40, response: response)
        XCTAssertEqual(state.events.last, .downloading(bytes: 40, total: nil))
    }

    func testCancelledReporterStopsByteEventsAndTaskDelegateRejectsRedirects() {
        let state = DownloadProgressTestState()
        let delegate = FigmaDownloadProgressDelegate(progress: { state.append($0) })
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let url = URL(string: "https://api.figma.com/v1/files/Fixture")!
        let task = session.downloadTask(with: url)
        delegate.stopReporting()
        delegate.urlSession(session, downloadTask: task, didWriteData: 5, totalBytesWritten: 5, totalBytesExpectedToWrite: 10)
        XCTAssertTrue(state.events.isEmpty)
        let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: nil)!
        let redirect = URLRequest(url: URL(string: "https://untrusted.invalid/redirect")!)
        let completed = expectation(description: "Redirect was rejected")
        delegate.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: redirect) { request in
            XCTAssertNil(request)
            completed.fulfill()
        }
        wait(for: [completed], timeout: 1)
    }
}

private final class DownloadProgressTestState: @unchecked Sendable {
    private let lock = NSLock()
    private var timestamp: TimeInterval = 0
    private var recorded: [FigmaRequestProgress] = []
    var time: TimeInterval { lock.lock(); defer { lock.unlock() }; return timestamp }
    var events: [FigmaRequestProgress] { lock.lock(); defer { lock.unlock() }; return recorded }
    func advance(to value: TimeInterval) { lock.lock(); defer { lock.unlock() }; timestamp = value }
    func append(_ event: FigmaRequestProgress) { lock.lock(); defer { lock.unlock() }; recorded.append(event) }
}
