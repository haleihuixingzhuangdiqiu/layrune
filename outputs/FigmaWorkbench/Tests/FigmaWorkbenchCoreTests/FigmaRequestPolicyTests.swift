import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class FigmaRequestPolicyTests: XCTestCase {
    private let token = "synthetic-policy-test-token"

    func testTier1ContentAndRenderingShareSpacingButMetadataDoesNotConsumeIt() async throws {
        let clock = PolicyTestClock()
        let policy = FigmaRequestPolicy(minimumTier1Interval: 6, now: { clock.now }) { clock.advance($0) }
        try await policy.acquire(category: .fileContent)
        try await policy.acquire(category: .metadata)
        XCTAssertEqual(clock.delays, [])
        // The first transfer need not have finished before the next one can start.
        try await policy.acquire(category: .imageRendering)
        try await policy.acquire(category: .fileContent)
        XCTAssertEqual(clock.delays, [6, 6])
        let diagnostic = await policy.snapshot()
        XCTAssertEqual(diagnostic.counts["fileContent"]?.started, 2)
        XCTAssertEqual(diagnostic.counts["imageRendering"]?.started, 1)
        XCTAssertEqual(diagnostic.counts["metadata"]?.started, 1)
        XCTAssertEqual(FigmaRequestCategory.classify(path: "/v1/files/Example/nodes"), .fileContent)
        XCTAssertEqual(FigmaRequestCategory.classify(path: "/v1/files/Example/meta"), .metadata)
        XCTAssertEqual(FigmaRequestCategory.classify(path: "/v1/images/Example"), .imageRendering)
    }

    func testDirectoryAndMetadataEndpointsUseTheirDocumentedTiers() {
        for path in ["/v2/teams/1/folders", "/v2/folders/1/folders", "/v2/folders/1/files", "/v1/teams/1/projects", "/v1/projects/1/files"] {
            XCTAssertEqual(FigmaRequestCategory.classify(path: path), .directory, path)
            XCTAssertEqual(FigmaRequestCategory.classify(path: path).tier, 2, path)
        }
        for path in ["/v1/files/File/meta", "/v2/folders/1/meta", "/v1/projects/1/meta"] {
            XCTAssertEqual(FigmaRequestCategory.classify(path: path), .metadata, path)
            XCTAssertEqual(FigmaRequestCategory.classify(path: path).tier, 3, path)
        }
        XCTAssertEqual(FigmaRequestCategory.classify(path: "/v1/me").tier, 3)
        XCTAssertEqual(FigmaRequestCategory.classify(path: "/v2/not-folders/1/files"), .other)
    }

    func testCustomTierGatesAreIndependentAndIdentitySharesMetadataBudget() async throws {
        let clock = PolicyTestClock()
        let policy = FigmaRequestPolicy(minimumTier1Interval: 0, now: { clock.now }) { clock.advance($0) }
        await policy.updateSettings(FigmaRequestSettings(tier1Interval: 12, tier2Interval: 4, tier3Interval: 2))
        try await policy.acquire(category: .fileContent)
        try await policy.acquire(category: .directory)
        try await policy.acquire(category: .metadata)
        XCTAssertEqual(clock.delays, [], "Different tiers may start together")
        try await policy.acquire(category: .identity)
        try await policy.acquire(category: .directory)
        try await policy.acquire(category: .imageRendering)
        XCTAssertEqual(clock.delays, [2, 2, 8])
    }

    func testChangingProfileCannotShortenReservedWaitAndSlowerSettingAppliesImmediately() async throws {
        let clock = PolicyTestClock()
        let policy = FigmaRequestPolicy(minimumTier1Interval: 6, now: { clock.now }) { clock.advance($0) }
        try await policy.acquire(category: .fileContent)
        await policy.updateSettings(FigmaRequestSettings(tier1Interval: 0.1))
        try await policy.acquire(category: .fileContent)
        XCTAssertEqual(clock.delays, [6], "A faster selection must preserve the previous reservation")
        await policy.updateSettings(FigmaRequestSettings(tier1Interval: 30))
        try await policy.acquire(category: .imageRendering)
        XCTAssertEqual(clock.delays, [6, 30], "A slower selection extends the next interval from the last start")
    }

    func testConfiguringFasterClientProfileDoesNotRemoveServerCooldown() async throws {
        let clock = PolicyTestClock()
        let policy = FigmaRequestPolicy(minimumTier1Interval: 0, now: { clock.now }) { clock.advance($0) }
        let client = PolicyTestTransport(policy: policy) { _ in XCTFail("A profile change cannot bypass cooldown"); return .json("{}") }
        let limited = await policy.recordRateLimit(retryAfter: "120", rateLimitType: "low", planTier: "starter", category: .fileContent)
        await client.client.configureRequestSettings(.recommended(seat: .full, plan: .enterprise))
        do { _ = try await client.client.fetchMetadata(key: "Synthetic", token: token); XCTFail("Must remain blocked") }
        catch let error as FigmaAPIError { XCTAssertEqual(error.retryAt, limited.retryAt) }
        XCTAssertEqual(client.requests.count, 0)
        let diagnostic = await policy.snapshot()
        XCTAssertEqual(diagnostic.cooldown?.retryAt, limited.retryAt)
    }

    func testCancellationWhileQueuedDoesNotSendOrConsumeTier1Request() async throws {
        let queued = expectation(description: "request waits at rate gate")
        let clock = PolicyTestClock()
        let suspended = PolicyTestSuspension()
        let policy = FigmaRequestPolicy(minimumTier1Interval: 6, now: { clock.now }) { _ in
            queued.fulfill()
            // A cancellable continuation, not an actual scheduling delay.
            try await suspended.wait()
        }
        let transport = PolicyTestTransport(policy: policy) { _ in .json(#"{"images":{"1:1":null}}"#) }
        _ = try await transport.client.imageURLs(fileKey: "Synthetic", nodeIDs: ["1:1"], token: token)
        let pending = Task { try await transport.client.imageURLs(fileKey: "Synthetic", nodeIDs: ["1:1"], token: token) }
        await fulfillment(of: [queued], timeout: 2)
        pending.cancel()
        do { _ = try await pending.value; XCTFail("Cancelled queued work cannot send") }
        catch is CancellationError {}
        XCTAssertEqual(transport.requests.count, 1)
        let diagnostic = await policy.snapshot()
        XCTAssertEqual(diagnostic.counts["imageRendering"]?.started, 1)
    }

    func testMetadataUsesOfficialEnvelopeAndMissingVersionCannotMasqueradeAsCurrent() async throws {
        let transport = PolicyTestTransport { request in
            XCTAssertEqual(request.url?.path, "/v1/files/Synthetic/meta")
            XCTAssertNil(request.url?.query)
            return .json(#"{"file":{"name":"Synthetic file","version":"42","last_touched_at":"2026-10-14T00:00:00Z","folder_name":"Folder","editorType":"figma","creator":{"id":"private-user"},"url":"https://example.invalid/private"}}"#)
        }
        let value = try await transport.client.fetchMetadata(key: "Synthetic", token: token)
        XCTAssertEqual(value.name, "Synthetic file")
        XCTAssertEqual(value.version, "42")
        XCTAssertEqual(value.lastTouchedAt, "2026-10-14T00:00:00Z")
        XCTAssertEqual(value.folderName, "Folder")
        let missing = PolicyTestTransport { _ in .json(#"{"file":{"name":"No version"}}"#) }
        let withoutVersion = try await missing.client.fetchMetadata(key: "Synthetic", token: token)
        XCTAssertNil(withoutVersion.version)
        for reply in [PolicyTestReply.json(#"{"name":"Wrong envelope","version":"42"}"#), .json("{}", status: 403)] {
            let failing = PolicyTestTransport { _ in reply }
            do { _ = try await failing.client.fetchMetadata(key: "Synthetic", token: token); XCTFail("Must fail") }
            catch let error as FigmaAPIError { XCTAssertEqual(error.kind, reply.status == 403 ? .forbidden : .invalidResponse) }
            XCTAssertEqual(failing.requests.count, 1, "No automatic scope expansion or retry")
        }
    }

    func testPersisted429BlocksNewClientAndDifferentTokenWithoutPrivateData() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let policy = FigmaRequestPolicy(minimumTier1Interval: 0)
        let transport = PolicyTestTransport(policy: policy) { _ in
            .json(#"{"err":"PRIVATE_BODY_MARKER"}"#, status: 429, headers: [
                "Retry-After": "120", "X-Figma-Rate-Limit-Type": "high", "X-Figma-Plan-Tier": "pro",
                "X-Figma-Upgrade-Link": "https://example.invalid/PRIVATE_UPGRADE_MARKER"
            ])
        }
        try await transport.client.configurePolicy(directory: directory)
        var firstRetry: Date?
        do { _ = try await transport.client.fetchMetadata(key: "PRIVATE_FILE_MARKER", token: token); XCTFail("Must fail") }
        catch let error as FigmaAPIError {
            XCTAssertEqual(error.kind, .rateLimited); XCTAssertEqual(error.rateLimitType, .high)
            XCTAssertEqual(error.planTier, .pro); XCTAssertEqual(error.category, .metadata)
            firstRetry = try XCTUnwrap(error.retryAt)
            XCTAssertTrue(error.localizedDescription.contains("最早可于"))
        }
        let saved = try String(contentsOf: directory.appendingPathComponent("requests.json"), encoding: .utf8)
        for marker in [token, "PRIVATE_FILE_MARKER", "PRIVATE_BODY_MARKER", "PRIVATE_UPGRADE_MARKER", "api.figma.com", "X-Figma-Token"] {
            XCTAssertFalse(saved.contains(marker), "Diagnostics must contain only whitelisted values")
        }
        let reopened = PolicyTestTransport(policy: FigmaRequestPolicy(minimumTier1Interval: 0)) { _ in
            XCTFail("Persistent cooldown must prevent transport use")
            return .json(#"{"file":{"name":"Unexpected"}}"#)
        }
        try await reopened.client.configurePolicy(directory: directory)
        do { _ = try await reopened.client.fetchMetadata(key: "OtherFile", token: "a-different-synthetic-token"); XCTFail("Must remain blocked") }
        catch let error as FigmaAPIError {
            XCTAssertEqual(error.kind, .rateLimited)
            XCTAssertEqual(try XCTUnwrap(error.retryAt), try XCTUnwrap(firstRetry), "Restart must not move the recovery time earlier")
        }
        XCTAssertEqual(reopened.requests.count, 0)
        let diagnostic = await reopened.client.requestDiagnostics()
        XCTAssertEqual(diagnostic.counts["metadata"]?.started, 1)
        XCTAssertEqual(diagnostic.counts["metadata"]?.rateLimited, 1)
        XCTAssertEqual(diagnostic.counts["metadata"]?.blockedByCooldown, 1)
        XCTAssertFalse(diagnostic.persistenceFailed)
    }

    func testLaterShort429CannotShortenCooldownAndUnknownHeaderValuesAreDiscarded() async throws {
        let clock = PolicyTestClock()
        let policy = FigmaRequestPolicy(minimumTier1Interval: 0, now: { clock.now }) { clock.advance($0) }
        let first = await policy.recordRateLimit(retryAfter: "300", rateLimitType: "low", planTier: "starter", category: .fileContent)
        clock.advance(10)
        let second = await policy.recordRateLimit(retryAfter: "20", rateLimitType: "PRIVATE_RATE_HEADER", planTier: "PRIVATE_PLAN_HEADER", category: .imageRendering)
        XCTAssertEqual(second.retryAt, first.retryAt)
        XCTAssertEqual(second.rateLimitType, .low)
        let diagnostic = await policy.snapshot()
        XCTAssertNil(diagnostic.lastRateLimit?.rateLimitType)
        XCTAssertNil(diagnostic.lastRateLimit?.planTier)
        XCTAssertEqual(diagnostic.lastRateLimit?.category, .imageRendering)
        do { try await policy.acquire(category: .metadata); XCTFail("Cooldown covers other endpoint categories") }
        catch let error as FigmaAPIError { XCTAssertEqual(error.retryAt, first.retryAt) }
        clock.advance(291)
        try await policy.acquire(category: .metadata)
        let invalidHeader = FigmaRequestPolicy.retryDelay("PRIVATE_RETRY_HEADER", now: clock.now)
        XCTAssertEqual(invalidHeader.delay, 60); XCTAssertNil(invalidHeader.safeHeader)
    }

    func testCorruptPolicyFailsWithoutReplacingItAndTestClientDoesNotPersistByDefault() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("requests.json")
        let invalid = Data("not a policy".utf8)
        try invalid.write(to: file)
        let policy = FigmaRequestPolicy(minimumTier1Interval: 0)
        do { try await policy.configure(directory: directory); XCTFail("Corruption cannot reset cooldown") }
        catch is FigmaRequestPolicyError {}
        XCTAssertEqual(try Data(contentsOf: file), invalid)
        do { try await policy.acquire(category: .metadata); XCTFail("A failed policy load must not bypass a possibly persisted cooldown") }
        catch is FigmaRequestPolicyError {}
        let transport = PolicyTestTransport { _ in .json(#"{"images":{"1:1":null}}"#) }
        for _ in 0..<3 { _ = try await transport.client.imageURLs(fileKey: "Synthetic", nodeIDs: ["1:1"], token: token) }
        XCTAssertEqual(transport.requests.count, 3)
        XCTAssertEqual(try Data(contentsOf: file), invalid)
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("figman-policy-\(UUID().uuidString)", isDirectory: true)
    }
}

private actor PolicyTestSuspension {
    private var continuation: CheckedContinuation<Void, Error>?
    private var cancelled = false
    func wait() async throws {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { (pending: CheckedContinuation<Void, Error>) in
                if cancelled { pending.resume(throwing: CancellationError()) }
                else { continuation = pending }
            }
        } onCancel: { Task { await self.cancel() } }
    }
    private func cancel() {
        cancelled = true
        let pending = continuation; continuation = nil
        pending?.resume(throwing: CancellationError())
    }
}

private final class PolicyTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date(timeIntervalSince1970: 1_900_000_000)
    private var waits: [TimeInterval] = []
    var now: Date { lock.lock(); defer { lock.unlock() }; return value }
    var delays: [TimeInterval] { lock.lock(); defer { lock.unlock() }; return waits }
    func advance(_ seconds: TimeInterval) { lock.lock(); defer { lock.unlock() }; waits.append(seconds); value.addTimeInterval(seconds) }
}

private struct PolicyTestReply {
    let data: Data
    let status: Int
    let headers: [String: String]
    static func json(_ text: String, status: Int = 200, headers: [String: String] = [:]) -> Self {
        Self(data: Data(text.utf8), status: status, headers: headers)
    }
}

private final class PolicyTestTransport: @unchecked Sendable {
    let client: FigmaAPIClient
    private let session: URLSession
    private let id = UUID().uuidString
    private let recorder: PolicyTestRecorder
    var requests: [URLRequest] { recorder.requests }
    init(policy: FigmaRequestPolicy? = nil, handler: @escaping (URLRequest) -> PolicyTestReply) {
        let recorder = PolicyTestRecorder(); self.recorder = recorder
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PolicyTestURLProtocol.self]
        configuration.httpAdditionalHeaders = ["X-Policy-Test": id]
        configuration.urlCache = nil
        session = URLSession(configuration: configuration)
        if let policy { client = FigmaAPIClient(session: session, policy: policy) }
        else { client = FigmaAPIClient(session: session) }
        PolicyTestURLProtocol.register(id) { request in recorder.record(request); return handler(request) }
    }
    deinit { session.invalidateAndCancel(); PolicyTestURLProtocol.unregister(id) }
}

private final class PolicyTestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [URLRequest] = []
    var requests: [URLRequest] { lock.lock(); defer { lock.unlock() }; return items }
    func record(_ request: URLRequest) { lock.lock(); defer { lock.unlock() }; items.append(request) }
}

private final class PolicyTestURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var handlers: [String: (URLRequest) -> PolicyTestReply] = [:]
    static func register(_ id: String, handler: @escaping (URLRequest) -> PolicyTestReply) { lock.lock(); defer { lock.unlock() }; handlers[id] = handler }
    static func unregister(_ id: String) { lock.lock(); defer { lock.unlock() }; handlers.removeValue(forKey: id) }
    private static func handler(_ request: URLRequest) -> ((URLRequest) -> PolicyTestReply)? {
        lock.lock(); defer { lock.unlock() }
        return request.value(forHTTPHeaderField: "X-Policy-Test").flatMap { handlers[$0] }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let handler = Self.handler(request), let url = request.url else { client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)); return }
        let reply = handler(request)
        let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
