import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class FigmaAPIConcurrencyTests: XCTestCase {
    private let token = "unit-test-placeholder-token"

    func testConcurrentLaterShortRateLimitCannotShortenExistingCooldown() async throws {
        let started = expectation(description: "Both downloads started before either reply")
        started.expectedFulfillmentCount = 2
        let transport = ControlledFigmaTransport { started.fulfill() }
        let first = Task { try await transport.client.fetchFile(key: "First", token: token) }
        let second = Task { try await transport.client.fetchFile(key: "Second", token: token) }
        defer { first.cancel(); second.cancel() }
        await fulfillment(of: [started], timeout: 2)

        try transport.reply(key: "First", status: 429, retryAfter: "120")
        do { _ = try await first.value; XCTFail("First request must be limited") }
        catch let error as FigmaAPIError { XCTAssertGreaterThan(try XCTUnwrap(error.retryAfterSeconds), 115) }

        try transport.reply(key: "Second", status: 429, retryAfter: "1")
        do { _ = try await second.value; XCTFail("Second request must be limited") }
        catch let error as FigmaAPIError { XCTAssertGreaterThan(try XCTUnwrap(error.retryAfterSeconds), 115) }

        do { _ = try await transport.client.validateToken(token); XCTFail("Shared cooldown must still apply") }
        catch let error as FigmaAPIError {
            XCTAssertEqual(error.kind, .rateLimited)
            XCTAssertGreaterThan(try XCTUnwrap(error.retryAfterSeconds), 115)
        }
        XCTAssertEqual(transport.requestCount, 2)
    }

    func testCancellingOneConcurrentDownloadDoesNotCancelItsSibling() async throws {
        let started = expectation(description: "Two independent downloads started")
        started.expectedFulfillmentCount = 2
        let transport = ControlledFigmaTransport { started.fulfill() }
        let first = Task { try await transport.client.fetchFile(key: "First", token: token) }
        let second = Task { try await transport.client.fetchFile(key: "Second", token: token) }
        defer { first.cancel(); second.cancel() }
        await fulfillment(of: [started], timeout: 2)
        first.cancel()
        do { _ = try await first.value; XCTFail("Cancelled task must not produce data") }
        catch { XCTAssertTrue(error is CancellationError) }
        try transport.reply(key: "Second", status: 200, body: #"{"name":"surviving sibling"}"#)
        let data = try await second.value
        XCTAssertEqual(String(data: data, encoding: .utf8), #"{"name":"surviving sibling"}"#)
        XCTAssertEqual(transport.requestCount, 2)
    }

    func testConcurrentSuccessCannotClearAnotherRequestsCooldown() async throws {
        let started = expectation(description: "Both requests started")
        started.expectedFulfillmentCount = 2
        let transport = ControlledFigmaTransport { started.fulfill() }
        let first = Task { try await transport.client.fetchFile(key: "First", token: token) }
        let second = Task { try await transport.client.fetchFile(key: "Second", token: token) }
        defer { first.cancel(); second.cancel() }
        await fulfillment(of: [started], timeout: 2)
        try transport.reply(key: "First", status: 429, retryAfter: "120")
        do { _ = try await first.value; XCTFail("First request must be limited") }
        catch let error as FigmaAPIError { XCTAssertEqual(error.kind, .rateLimited) }
        try transport.reply(key: "Second", status: 200)
        _ = try await second.value
        do { _ = try await transport.client.validateToken(token); XCTFail("Success must not clear cooldown") }
        catch let error as FigmaAPIError { XCTAssertEqual(error.kind, .rateLimited) }
        XCTAssertEqual(transport.requestCount, 2)
    }
}

/// Held URLProtocol replies provide deterministic concurrency, with no real API calls or sleeps.
private final class ControlledFigmaTransport {
    let client: FigmaAPIClient
    private let session: URLSession
    private let identifier = UUID().uuidString
    private let state = ControlledFigmaRequests()
    var requestCount: Int { state.count }

    init(started: @escaping () -> Void) {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ControlledFigmaURLProtocol.self]
        config.httpAdditionalHeaders = ["X-Test-Identifier": identifier]
        config.urlCache = nil
        session = URLSession(configuration: config)
        client = FigmaAPIClient(session: session)
        ControlledFigmaURLProtocol.register(identifier) { [state] request in
            if state.add(request) <= 2 { started() }
            else { request.failUnexpectedRequest() }
        }
    }

    func reply(key: String, status: Int, retryAfter: String? = nil, body: String = "{}") throws {
        guard let request = state.request(key: key) else { throw ControlledFigmaError.missingRequest }
        request.reply(status: status, retryAfter: retryAfter, body: body)
    }

    deinit {
        session.invalidateAndCancel()
        ControlledFigmaURLProtocol.unregister(identifier)
    }
}

private enum ControlledFigmaError: Error { case missingRequest }
private final class ControlledFigmaRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [String: ControlledFigmaURLProtocol] = [:]
    private var started = 0
    var count: Int { lock.lock(); defer { lock.unlock() }; return started }
    func add(_ item: ControlledFigmaURLProtocol) -> Int {
        lock.lock(); defer { lock.unlock() }
        pending[item.request.url!.lastPathComponent] = item
        started += 1
        return started
    }
    func request(key: String) -> ControlledFigmaURLProtocol? {
        lock.lock(); defer { lock.unlock() }; return pending[key]
    }
}

private final class ControlledFigmaURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var handlers: [String: (ControlledFigmaURLProtocol) -> Void] = [:]
    private let stateLock = NSLock()
    private var stopped = false
    static func register(_ id: String, handler: @escaping (ControlledFigmaURLProtocol) -> Void) {
        lock.lock(); defer { lock.unlock() }; handlers[id] = handler
    }
    static func unregister(_ id: String) { lock.lock(); defer { lock.unlock() }; handlers.removeValue(forKey: id) }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        let handler = request.value(forHTTPHeaderField: "X-Test-Identifier").flatMap { Self.handlers[$0] }
        Self.lock.unlock()
        guard let handler else { client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)); return }
        handler(self)
    }
    override func stopLoading() { stateLock.lock(); stopped = true; stateLock.unlock() }
    func failUnexpectedRequest() { client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost)) }
    func reply(status: Int, retryAfter: String?, body: String) {
        stateLock.lock(); let mayReply = !stopped; stateLock.unlock()
        guard mayReply else { return }
        var headers = ["Content-Length": String(body.utf8.count)]
        if let retryAfter { headers["Retry-After"] = retryAfter }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
