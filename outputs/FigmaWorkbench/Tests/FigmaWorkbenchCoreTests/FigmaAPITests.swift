import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class FigmaAPITests: XCTestCase {
    private let fakeToken = "unit-test-placeholder-token"

    func testParsesWholeFileAndBranchRatherThanNodeFilter() throws {
        XCTAssertEqual(try FigmaLocation.parse("https://www.figma.com/design/Abc123/Title?node-id=1-2"), .file("Abc123"))
        XCTAssertEqual(try FigmaLocation.parse("https://figma.com/file/Abc123/Title"), .file("Abc123"))
        XCTAssertEqual(try FigmaLocation.parse("https://www.figma.com/design/MainKey/branch/BranchKey/Title?node-id=2-4"), .file("BranchKey"))
    }

    func testParsesHistoricalProjectAndNewFolderLinks() throws {
        XCTAssertEqual(try FigmaLocation.parse("https://www.figma.com/project/123/Name"), .folder("123"))
        XCTAssertEqual(try FigmaLocation.parse("https://www.figma.com/files/project/123"), .folder("123"))
        XCTAssertEqual(try FigmaLocation.parse("https://www.figma.com/files/account/team/456/project/123"), .folder("123"))
        XCTAssertEqual(try FigmaLocation.parse("https://www.figma.com/files/account/team/456/folder/123"), .folder("123"))
        XCTAssertEqual(try FigmaLocation.parse("https://www.figma.com/files/account/team/456"), .team("456"))
    }

    func testRejectsLookalikeHostsUserInfoAndUntrustedSchemes() {
        for url in [
            "https://figma.com.attacker.test/design/Abc/Name",
            "https://figma.com@attacker.test/design/Abc/Name",
            "https://attacker@figma.com/design/Abc/Name",
            "http://www.figma.com/design/Abc/Name",
            "file:///design/Abc/Name",
            "https://www.figma.com:444/design/Abc/Name",
            "https://www.figma.com/design",
            "https://www.figma.com/design/Abc/branch"
        ] {
            XCTAssertThrowsError(try FigmaLocation.parse(url))
        }
    }

    func testValidatesUsingMeWithoutSendingCredentialInURL() async throws {
        let transport = MockFigmaTransport { request in
            XCTAssertEqual(request.url?.host, "api.figma.com")
            XCTAssertEqual(request.url?.path, "/v1/me")
            XCTAssertNil(request.url?.query)
            XCTAssertNil(request.httpBody)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Figma-Token"), "unit-test-placeholder-token")
            return .json(#"{"id":"1234567890123456789","handle":"Test User"}"#)
        }
        let user = try await transport.client.validateToken(fakeToken)
        XCTAssertEqual(user.id, "1234567890123456789")
        XCTAssertEqual(user.handle, "Test User")
    }

    func testFetchesEntireFileWithNoDepthOrIds() async throws {
        let payload = #"{"name":"Test","document":{"id":"0:0","type":"DOCUMENT","children":[]}}"#
        let transport = MockFigmaTransport { request in
            XCTAssertEqual(request.url?.path, "/v1/files/FileKey")
            XCTAssertNil(request.url?.query)
            return .json(payload)
        }
        let data = try await transport.client.fetchFile(key: "FileKey", token: fakeToken)
        XCTAssertEqual(String(data: data, encoding: .utf8), payload)
    }

    func testFileDownloadReportsWaitingAndActualFinalBytes() async throws {
        let payload = #"{"name":"Test","document":{"id":"0:0","type":"DOCUMENT","children":[]}}"#
        let recorder = FigmaProgressRecorder()
        let transport = MockFigmaTransport { _ in
            .json(payload, headers: ["Content-Length": String(payload.utf8.count)])
        }
        let data = try await transport.client.fetchFile(key: "FileKey", token: fakeToken) { recorder.append($0) }
        XCTAssertEqual(data, Data(payload.utf8))
        XCTAssertEqual(recorder.events.first, .waitingForResponse)
        XCTAssertEqual(recorder.events.last, .downloading(bytes: Int64(data.count), total: Int64(data.count)))
        XCTAssertEqual(transport.requestCount, 1)
    }

    func testManifestRequestsDepthTwoAndVersionedNodesHaveNoDepthLimit() async throws {
        let transport = MockFigmaTransport { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems ?? []
            switch request.url!.path {
            case "/v1/files/FileKey":
                XCTAssertEqual(query, [URLQueryItem(name: "depth", value: "2")])
            case "/v1/files/FileKey/nodes":
                XCTAssertEqual(query.first { $0.name == "ids" }?.value, "1:2,1:3")
                XCTAssertEqual(query.first { $0.name == "version" }?.value, "123456789")
                XCTAssertNil(query.first { $0.name == "depth" })
            default: XCTFail("Unexpected route")
            }
            return .json("{}")
        }
        _ = try await transport.client.fetchFileManifest(key: "FileKey", token: fakeToken)
        _ = try await transport.client.fetchNodes(fileKey: "FileKey", nodeIDs: ["1:2", "1:3"], version: "123456789", token: fakeToken)
        XCTAssertEqual(transport.requestCount, 2)
    }

    func testInvalidNodeBatchOrVersionFailsBeforeNetworkOrProgress() async throws {
        let recorder = FigmaProgressRecorder()
        let transport = MockFigmaTransport { _ in XCTFail("Invalid input must not reach transport"); return .json("{}") }
        for (ids, version) in [([], "123"), (["1:2,1:3"], "123"), (["1:2"], ""),
                               (["1:2"], "123&ids=other"), (Array(repeating: "1:2", count: 51), "123")] {
            do {
                _ = try await transport.client.fetchNodes(fileKey: "FileKey", nodeIDs: ids, version: version,
                                                         token: fakeToken) { recorder.append($0) }
                XCTFail("Invalid subtree input must fail")
            } catch let error as FigmaAPIError { XCTAssertEqual(error.kind, .invalidIdentifier) }
        }
        XCTAssertEqual(transport.requestCount, 0)
        XCTAssertTrue(recorder.events.isEmpty)
    }

    func testDownloadCooldownDoesNotEmitSecondWaitingOrSendAnotherRequest() async throws {
        let recorder = FigmaProgressRecorder()
        let transport = MockFigmaTransport { _ in .json("{}", status: 429, headers: ["Retry-After": "120"]) }
        for _ in 0..<2 {
            do {
                _ = try await transport.client.fetchFile(key: "FileKey", token: fakeToken) { recorder.append($0) }
                XCTFail("Rate limit must fail")
            } catch let error as FigmaAPIError { XCTAssertEqual(error.kind, .rateLimited) }
        }
        XCTAssertEqual(transport.requestCount, 1)
        XCTAssertEqual(recorder.events, [.waitingForResponse])
    }

    func testDownloadNetworkErrorAndCancellationStayDistinctAndSanitized() async throws {
        for code in [NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost, NSURLErrorNotConnectedToInternet, NSURLErrorCancelled] {
            let transport = MockFigmaTransport { _ in
                throw NSError(domain: NSURLErrorDomain, code: code,
                              userInfo: [NSLocalizedDescriptionKey: "secret-token-and-private-source-url"])
            }
            do {
                _ = try await transport.client.fetchFile(key: "FileKey", token: fakeToken)
                XCTFail("Transport failure must fail")
            } catch {
                if code == NSURLErrorCancelled {
                    XCTAssertTrue(error is CancellationError)
                } else {
                    let failure = try XCTUnwrap(error as? FigmaAPIError)
                    XCTAssertEqual(failure.kind, .network)
                    XCTAssertEqual(failure.networkCode, code)
                    XCTAssertTrue(failure.localizedDescription.contains(String(code)))
                    XCTAssertFalse(failure.localizedDescription.contains("secret-token-and-private-source-url"))
                }
            }
        }
    }

    func testNetworkDescriptionsExplainSafeCodesWithoutRawServerDetails() {
        let samples = [(NSURLErrorTimedOut, "超时"), (NSURLErrorNetworkConnectionLost, "连接中断"),
                       (NSURLErrorNotConnectedToInternet, "互联网"), (NSURLErrorCannotFindHost, "解析"),
                       (NSURLErrorCannotConnectToHost, "无法连接"), (NSURLErrorSecureConnectionFailed, "证书"),
                       (-12345, "网络请求")]
        for (code, phrase) in samples {
            let description = FigmaAPIError(kind: .network, networkCode: code).localizedDescription
            XCTAssertTrue(description.contains(phrase))
            XCTAssertTrue(description.contains(String(code)))
        }
    }

    func testRecursesEveryFolderAndFollowsExplicitContinuation() async throws {
        let routes: [String: String] = [
            "/v2/folders/root/files": #"{"name":"Root","files":[{"key":"A","name":"A"}],"pagination":{"next_page":"?after=2"}}"#,
            "/v2/folders/root/files?after=2": #"{"name":"Root","files":[{"key":"B","name":"B"}]}"#,
            "/v2/folders/root/folders": #"{"name":"Root","folders":[{"id":"left"}],"next_page":"?after=2"}"#,
            "/v2/folders/root/folders?after=2": #"{"name":"Root","folders":[{"id":"right"}]}"#,
            "/v2/folders/left/files": #"{"name":"Left","files":[{"key":"A","name":"A"},{"key":"C","name":"C"}]}"#,
            "/v2/folders/left/folders": #"{"name":"Left","folders":[]}"#,
            "/v2/folders/right/files": #"{"name":"Right","files":[{"key":"D","name":"D"}]}"#,
            "/v2/folders/right/folders": #"{"name":"Right","folders":[]}"#
        ]
        let transport = MockFigmaTransport { request in
            let route = request.url!.path + (request.url!.query.map { "?" + $0 } ?? "")
            guard let payload = routes[route] else { throw URLError(.badURL) }
            return .json(payload)
        }
        let result = try await transport.client.files(in: .folder("root"), token: fakeToken)
        XCTAssertEqual(result.map(\.key), ["A", "B", "C", "D"])
        XCTAssertEqual(transport.requestCount, routes.count)
    }

    func testTeamStartsAtV2TopLevelFoldersAndIncludesNestedFiles() async throws {
        let routes = [
            "/v2/teams/123/folders": #"{"name":"Team","folders":[{"id":"456"}]}"#,
            "/v2/folders/456/files": #"{"name":"Folder","files":[{"key":"A","name":"One"}]}"#,
            "/v2/folders/456/folders": #"{"name":"Folder","folders":[]}"#
        ]
        let transport = MockFigmaTransport { request in
            guard let payload = routes[request.url!.path] else { throw URLError(.badURL) }
            return .json(payload)
        }
        let result = try await transport.client.files(in: .team("123"), token: fakeToken)
        XCTAssertEqual(result, [FigmaFileReference(key: "A", name: "One")])
        XCTAssertEqual(transport.requestCount, 3)
    }

    func testChildFolderFailureFailsWholeListingRatherThanReturningPartialSuccess() async throws {
        let transport = MockFigmaTransport { request in
            switch request.url!.path {
            case "/v2/folders/root/files": return .json(#"{"files":[{"key":"A","name":"One"}]}"#)
            case "/v2/folders/root/folders": return .json(#"{"folders":[{"id":"private"}]}"#)
            default: return .json(#"{"err":"Permission denied"}"#, status: 403)
            }
        }
        do {
            _ = try await transport.client.files(in: .folder("root"), token: fakeToken)
            XCTFail("A forbidden descendant must not look like a complete folder import")
        } catch let error as FigmaAPIError {
            XCTAssertEqual(error.kind, .forbidden)
        }
    }

    func testRejectsContinuationThatCouldLeakCredentials() async throws {
        for next in ["https://attacker.test/v2/folders/root/files", "http://api.figma.com/v2/folders/root/files", "https://api.figma.com/v1/me"] {
            let object: [String: Any] = ["files": [], "next_page": next]
            let data = try JSONSerialization.data(withJSONObject: object)
            let transport = MockFigmaTransport { _ in .init(data: data) }
            do {
                _ = try await transport.client.files(in: .folder("root"), token: fakeToken)
                XCTFail("Unsafe continuation must fail")
            } catch let error as FigmaAPIError {
                XCTAssertEqual(error.kind, .unsafePagination)
                XCTAssertEqual(transport.requestCount, 1)
            }
        }
    }

    func testRejectsRepeatedPaginationAndUndocumentedIncompleteCursor() async throws {
        for (payload, expected) in [
            (#"{"files":[],"next_page":"https://api.figma.com/v2/folders/root/files"}"#, FigmaAPIError.Kind.paginationLoop),
            (#"{"files":[],"has_more":true}"#, .incompleteListing),
            (#"{"files":[],"pagination":{"next_cursor":"unknown"}}"#, .incompleteListing),
            (#"{"name":"MissingFilesArray"}"#, .invalidResponse)
        ] {
            let transport = MockFigmaTransport { _ in .json(payload) }
            do {
                _ = try await transport.client.files(in: .folder("root"), token: fakeToken)
                XCTFail("Incomplete list must fail")
            } catch let error as FigmaAPIError {
                XCTAssertEqual(error.kind, expected)
            }
        }
    }

    func testHTTPFailuresPreserveStatusAndRetryAfterWithoutResponseBody() async throws {
        for (status, kind) in [(401, FigmaAPIError.Kind.unauthorized), (403, .forbidden), (429, .rateLimited), (500, .http)] {
            let transport = MockFigmaTransport { _ in
                .json(#"{"err":"Sensitive server echo should not be displayed"}"#, status: status, headers: ["Retry-After": "120"])
            }
            do {
                _ = try await transport.client.validateToken(fakeToken)
                XCTFail("HTTP failure must throw")
            } catch let error as FigmaAPIError {
                XCTAssertEqual(error.kind, kind)
                XCTAssertEqual(error.statusCode, status)
                XCTAssertEqual(error.retryAfter, "120")
                XCTAssertEqual(try XCTUnwrap(error.retryAfterSeconds), 120, accuracy: 1)
                XCTAssertFalse(error.localizedDescription.contains("Sensitive server echo"))
                XCTAssertEqual(transport.requestCount, 1, "No aggressive automatic retry")
            }
        }
    }

    func testImageURLUsesRealExportEndpointAndNullIsExplicit() async throws {
        let transport = MockFigmaTransport { request in
            XCTAssertEqual(request.url?.path, "/v1/images/FileKey")
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            XCTAssertEqual(query.first { $0.name == "ids" }?.value, "1:2")
            XCTAssertEqual(query.first { $0.name == "format" }?.value, "png")
            XCTAssertEqual(query.first { $0.name == "scale" }?.value, "0.25")
            return .json(#"{"images":{"1:2":"https://cdn.example.test/render.png"}}"#)
        }
        let url = try await transport.client.imageURL(fileKey: "FileKey", nodeID: "1:2", token: fakeToken)
        XCTAssertEqual(url?.absoluteString, "https://cdn.example.test/render.png")
        let empty = MockFigmaTransport { _ in .json(#"{"images":{"1:2":null}}"#) }
        let absentImage = try await empty.client.imageURL(fileKey: "FileKey", nodeID: "1:2", token: fakeToken)
        XCTAssertNil(absentImage)
    }

    func testBatchImagesUseOneRequestAndKeepOtherPreviewsWhenOneIsNull() async throws {
        let transport = MockFigmaTransport { request in
            XCTAssertEqual(request.url?.host, "api.figma.com")
            XCTAssertEqual(request.url?.path, "/v1/images/FileKey")
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            XCTAssertEqual(query.first { $0.name == "ids" }?.value, "1:2,1:3,1:4")
            XCTAssertEqual(query.first { $0.name == "format" }?.value, "png")
            XCTAssertEqual(query.first { $0.name == "scale" }?.value, "1.5")
            return .json(#"{"images":{"1:2":"https://cdn.example.test/first.png","1:3":null,"1:4":"https://cdn.example.test/last.png"}}"#)
        }
        let result = try await transport.client.imageURLs(fileKey: "FileKey", nodeIDs: ["1:2", "1:3", "1:4"], scale: 1.5, token: fakeToken)
        XCTAssertEqual(transport.requestCount, 1, "多个可见页面必须合并为一次导出请求")
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result["1:2"]?.absoluteString, "https://cdn.example.test/first.png")
        XCTAssertNil(result["1:3"])
        XCTAssertEqual(result["1:4"]?.absoluteString, "https://cdn.example.test/last.png")
    }

    func testBatchImagesMissingRequestedKeyFailsInsteadOfSilentlyDroppingIt() async throws {
        let transport = MockFigmaTransport { _ in
            .json(#"{"images":{"1:2":"https://cdn.example.test/first.png"}}"#)
        }
        do {
            _ = try await transport.client.imageURLs(fileKey: "FileKey", nodeIDs: ["1:2", "1:3"], token: fakeToken)
            XCTFail("未返回请求节点的键不能当作正常 null 预览")
        } catch let error as FigmaAPIError {
            XCTAssertEqual(error.kind, .invalidResponse)
        }
        XCTAssertEqual(transport.requestCount, 1)
    }

    func testBatchImagesRejectCommaIDsAndInvalidScalesBeforeNetworkUse() async throws {
        let transport = MockFigmaTransport { _ in
            XCTFail("无效批量导出参数不应发送网络请求")
            return .json("{}")
        }
        let invalidInputs: [([String], Double)] = [
            (["1:2,1:3"], 0.25), (["1:2", "1:3,1:4"], 0.25),
            (["1:2"], 0), (["1:2"], 0.009), (["1:2"], -1),
            (["1:2"], 4.01), (["1:2"], .infinity), (["1:2"], .nan)
        ]
        for (ids, scale) in invalidInputs {
            do {
                _ = try await transport.client.imageURLs(fileKey: "FileKey", nodeIDs: ids, scale: scale, token: fakeToken)
                XCTFail("逗号分隔的单个 ID 或越界 scale 必须拒绝")
            } catch let error as FigmaAPIError {
                XCTAssertEqual(error.kind, .invalidIdentifier)
            }
        }
        XCTAssertEqual(transport.requestCount, 0)
    }

    func testInvalidCredentialCannotBecomeHeaderInjection() async throws {
        let transport = MockFigmaTransport { _ in
            XCTFail("Invalid credential must be rejected before network use")
            return .json("{}")
        }
        for token in ["", "   ", "fake\r\nInjected: value", "token with spaces"] {
            do {
                _ = try await transport.client.validateToken(token)
                XCTFail("Invalid credential must fail")
            } catch let error as CredentialStoreError {
                XCTAssertEqual(error, .invalidToken)
            }
        }
        XCTAssertEqual(transport.requestCount, 0)
    }

    func testRateLimitCooldownStopsSubsequentRequestsWithoutNetworkUse() async throws {
        for headers in [["Retry-After": "120"], [:]] {
            let transport = MockFigmaTransport { _ in .json("{}", status: 429, headers: headers) }
            for _ in 0..<2 {
                do {
                    _ = try await transport.client.validateToken(fakeToken)
                    XCTFail("Rate limit must throw")
                } catch let error as FigmaAPIError {
                    XCTAssertEqual(error.kind, .rateLimited)
                    XCTAssertNotNil(error.retryAt)
                    XCTAssertGreaterThan(try XCTUnwrap(error.retryAfterSeconds), headers.isEmpty ? 58 : 118)
                }
            }
            XCTAssertEqual(transport.requestCount, 1, "Manual retries must respect the same actor cooldown")
        }
    }

    func testTransportErrorsAreSanitized() async throws {
        let transport = MockFigmaTransport { _ in
            throw NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet,
                          userInfo: [NSLocalizedDescriptionKey: "private request detail"])
        }
        do {
            _ = try await transport.client.validateToken(fakeToken)
            XCTFail("Network failure must throw")
        } catch let error as FigmaAPIError {
            XCTAssertEqual(error.kind, .network)
            XCTAssertEqual(error.networkCode, NSURLErrorNotConnectedToInternet)
            XCTAssertFalse(error.localizedDescription.contains("private request detail"))
        }
    }
}

private final class FigmaProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [FigmaRequestProgress] = []
    var events: [FigmaRequestProgress] { lock.lock(); defer { lock.unlock() }; return recorded }
    func append(_ event: FigmaRequestProgress) { lock.lock(); defer { lock.unlock() }; recorded.append(event) }
}

private struct MockFigmaReply {
    var data: Data
    var status: Int = 200
    var headers: [String: String] = [:]
    static func json(_ string: String, status: Int = 200, headers: [String: String] = [:]) -> Self {
        Self(data: Data(string.utf8), status: status, headers: headers)
    }
}

/// Only an in-memory URLProtocol is used: no private API calls or Keychain reads.
private final class MockFigmaTransport {
    let client: FigmaAPIClient
    private let session: URLSession
    private let identifier = UUID().uuidString
    private let counter: RequestCounter
    var requestCount: Int { counter.value }

    init(policy: FigmaRequestPolicy? = nil, handler: @escaping (URLRequest) throws -> MockFigmaReply) {
        let counter = RequestCounter()
        self.counter = counter
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockFigmaURLProtocol.self]
        configuration.httpAdditionalHeaders = ["X-Test-Identifier": identifier]
        configuration.urlCache = nil
        session = URLSession(configuration: configuration)
        client = FigmaAPIClient(session: session, policy: policy ?? FigmaRequestPolicy(minimumTier1Interval: 0))
        MockFigmaURLProtocol.register(identifier) { request in
            counter.increment()
            return try handler(request)
        }
    }

    deinit {
        session.invalidateAndCancel()
        MockFigmaURLProtocol.unregister(identifier)
    }
}

private final class RequestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    func increment() { lock.lock(); defer { lock.unlock() }; count += 1 }
}

private final class MockFigmaURLProtocol: URLProtocol {
    typealias Handler = (URLRequest) throws -> MockFigmaReply
    private static let lock = NSLock()
    private static var handlers: [String: Handler] = [:]

    static func register(_ id: String, handler: @escaping Handler) {
        lock.lock(); defer { lock.unlock() }; handlers[id] = handler
    }
    static func unregister(_ id: String) {
        lock.lock(); defer { lock.unlock() }; handlers.removeValue(forKey: id)
    }
    private static func handler(for request: URLRequest) -> Handler? {
        lock.lock(); defer { lock.unlock() }
        return request.value(forHTTPHeaderField: "X-Test-Identifier").flatMap { handlers[$0] }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            guard let handler = Self.handler(for: request) else { throw URLError(.unsupportedURL) }
            let reply = try handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: reply.data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    override func stopLoading() {}
}

extension FigmaAPITests {
    func testOAuthCandidateUsesBearerAndPATValidationBypassesConfiguredSession() async throws {
        let transport = MockFigmaTransport { request in
            if request.url?.path == "/v1/me" {
                if request.value(forHTTPHeaderField: "Authorization") != nil {
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer oauth-candidate")
                    XCTAssertNil(request.value(forHTTPHeaderField: "X-Figma-Token"))
                } else { XCTAssertEqual(request.value(forHTTPHeaderField: "X-Figma-Token"), "pat-candidate") }
                return .json(#"{"id":"user","handle":"Synthetic"}"#)
            }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer original-session-access")
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Figma-Token"))
            return .json(#"{"file":{"name":"Synthetic","version":"1"}}"#)
        }
        let session = FigmaAuthenticationSession()
        try await session.configureOAuth(tokens: FigmaOAuthTokens(accessToken: "original-session-access", refreshToken: "refresh-placeholder", expiresAt: Date().addingTimeInterval(3600)), appKind: .privateApp) { _ in
            XCTFail("Initial validation must not refresh active credentials"); throw URLError(.unknown)
        }
        await transport.client.configureAuthenticationSession(session)
        _ = try await transport.client.validateAuthentication(.oauth(accessToken: "oauth-candidate", appKind: .publicApp))
        _ = try await transport.client.validateToken("pat-candidate")
        _ = try await transport.client.fetchMetadata(key: "SyntheticFile", token: "ignored-pat")
        XCTAssertEqual(transport.requestCount, 3)
    }

    func testProviderRefreshIsUsedByEachRequestAndOldStringTokenIsIgnored() async throws {
        let clock = OAuthHeaderTestClock(), count = RequestCounter()
        let session = FigmaAuthenticationSession(now: { clock.now })
        try await session.configureOAuth(tokens: FigmaOAuthTokens(accessToken: "initial-access", refreshToken: "refresh-placeholder", expiresAt: clock.now.addingTimeInterval(61)), appKind: .privateApp) { _ in
            count.increment()
            return try FigmaOAuthTokens(accessToken: "refreshed-access", refreshToken: "rotated-placeholder", expiresAt: clock.now.addingTimeInterval(3600))
        }
        let transport = MockFigmaTransport { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), count.value == 0 ? "Bearer initial-access" : "Bearer refreshed-access")
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Figma-Token"))
            return .json(#"{"file":{"name":"Synthetic","version":"1"}}"#)
        }
        await transport.client.configureAuthenticationSession(session)
        _ = try await transport.client.fetchMetadata(key: "SyntheticFile", token: "")
        clock.advance(2)
        _ = try await transport.client.fetchMetadata(key: "SyntheticFile", token: "not-a-token\n")
        XCTAssertEqual(count.value, 1)
        XCTAssertEqual(transport.requestCount, 2)
        await session.clear()
        do { _ = try await transport.client.fetchMetadata(key: "SyntheticFile", token: "old-pat"); XCTFail("A cleared provider cannot fall back to the old string token") }
        catch let error as FigmaAuthenticationError { XCTAssertEqual(error, .notConnected) }
        XCTAssertEqual(transport.requestCount, 2)
    }

    func testPublicOAuthDirectoryBlockedBeforeRefreshOrTransport() async throws {
        let session = FigmaAuthenticationSession()
        try await session.configureOAuth(tokens: FigmaOAuthTokens(accessToken: "expired-placeholder", refreshToken: "refresh-placeholder", expiresAt: Date().addingTimeInterval(-1)), appKind: .publicApp) { _ in
            XCTFail("Unsupported directory access must not even trigger refresh"); throw URLError(.unknown)
        }
        let transport = MockFigmaTransport { _ in XCTFail("Public OAuth folder/team must fail locally"); return .json("{}") }
        await transport.client.configureAuthenticationSession(session)
        for location in [FigmaLocation.folder("123"), .team("456")] {
            do { _ = try await transport.client.files(in: location, token: ""); XCTFail("Directory must be refused") }
            catch let error as FigmaAPIError {
                XCTAssertEqual(error.kind, .publicOAuthDirectoryUnsupported)
                XCTAssertTrue(error.localizedDescription.contains("单个文件链接"))
            }
        }
        let files = try await transport.client.files(in: .file("SyntheticFile"), token: "")
        XCTAssertEqual(files.map(\.key), ["SyntheticFile"])
        XCTAssertEqual(transport.requestCount, 0)
    }

    func testPrivateOAuthDirectoryUsesBearerAndDoesNotFallbackToProjectsEndpoints() async throws {
        let session = FigmaAuthenticationSession()
        try await session.configureOAuth(tokens: FigmaOAuthTokens(accessToken: "private-access", refreshToken: "refresh-placeholder", expiresAt: Date().addingTimeInterval(3600)), appKind: .privateApp) { _ in
            XCTFail("Unexpired private session must not refresh"); throw URLError(.unknown)
        }
        let transport = MockFigmaTransport { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer private-access")
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Figma-Token"))
            switch request.url!.path {
            case "/v2/teams/team/folders": return .json(#"{"folders":[{"id":"folder"}]}"#)
            case "/v2/folders/folder/files": return .json(#"{"files":[{"key":"File","name":"File"}]}"#)
            case "/v2/folders/folder/folders": return .json(#"{"folders":[]}"#)
            default: XCTFail("Unexpected or legacy route"); return .json("{}")
            }
        }
        await transport.client.configureAuthenticationSession(session)
        let files = try await transport.client.files(in: .team("team"), token: "")
        XCTAssertEqual(files.map(\.key), ["File"])
        XCTAssertEqual(transport.requestCount, 3)
    }

    func testTokenExpiringWhileRateQueuedRefreshesBeforeRequestDispatch() async throws {
        let clock = OAuthHeaderTestClock(), count = RequestCounter()
        let policy = FigmaRequestPolicy(minimumTier1Interval: 100, now: { clock.now }, sleep: { delay in clock.advance(delay) })
        let session = FigmaAuthenticationSession(now: { clock.now })
        try await session.configureOAuth(tokens: FigmaOAuthTokens(accessToken: "before-wait", refreshToken: "refresh-placeholder", expiresAt: clock.now.addingTimeInterval(120)), appKind: .privateApp) { _ in
            count.increment()
            return try FigmaOAuthTokens(accessToken: "after-wait", refreshToken: "refresh-placeholder", expiresAt: clock.now.addingTimeInterval(3600))
        }
        let transport = MockFigmaTransport(policy: policy) { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), count.value == 0 ? "Bearer before-wait" : "Bearer after-wait")
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Figma-Token"))
            return .json(#"{"images":{"1:2":null}}"#)
        }
        await transport.client.configureAuthenticationSession(session)
        _ = try await transport.client.imageURL(fileKey: "File", nodeID: "1:2", token: "")
        _ = try await transport.client.imageURL(fileKey: "File", nodeID: "1:2", token: "")
        XCTAssertEqual(count.value, 1)
        XCTAssertEqual(transport.requestCount, 2)
    }
}

private final class OAuthHeaderTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date { lock.lock(); defer { lock.unlock() }; return value }
    func advance(_ interval: TimeInterval) { lock.lock(); defer { lock.unlock() }; value = value.addingTimeInterval(interval) }
}
