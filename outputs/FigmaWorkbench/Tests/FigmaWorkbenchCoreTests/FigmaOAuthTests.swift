import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class FigmaOAuthTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let ticket = "synthetic-ticket-fixture-1234567890"

    private func configuration(kind: FigmaOAuthAppKind = .publicApp) throws -> FigmaOAuthConfiguration {
        try FigmaOAuthConfiguration(clientID: "synthetic-client", brokerBaseURL: URL(string: "https://broker.example.test/desktop")!,
                                    figmaRedirectURL: URL(string: "https://broker.example.test/figma/callback")!, appKind: kind)
    }
    private func attempt(configuration: FigmaOAuthConfiguration? = nil) throws -> FigmaOAuthAttempt {
        try FigmaOAuthAttempt(configuration: configuration ?? self.configuration(), now: now,
                              randomBytes: { Data(repeating: 7, count: $0) })
    }
    private func callback(_ attempt: FigmaOAuthAttempt, suffix: String = "") -> URL {
        URL(string: "figman://oauth/callback?ticket=\(ticket)&state=\(attempt.state)\(suffix)")!
    }
    private let response = #"{"access_token":"synthetic-access","refresh_token":"synthetic-refresh","token_type":"Bearer","expires_in":3600}"#

    func testConfigurationRejectsInsecureAmbiguousAndCredentialBearingURLs() throws {
        for text in ["http://broker.example.test", "https://user@broker.example.test", "https://user:pass@broker.example.test",
                     "https://broker.example.test?token=fixture", "https://broker.example.test/#secret", "https://broker.example.test:444",
                     "https://broker.example.test/a%2fb", "https://broker.example.test/a/../b"] {
            XCTAssertThrowsError(try FigmaOAuthConfiguration(clientID: "client", brokerBaseURL: URL(string: text)!,
                                                            figmaRedirectURL: URL(string: "https://broker.example.test/callback")!, appKind: .publicApp))
            XCTAssertThrowsError(try FigmaOAuthConfiguration(clientID: "client", brokerBaseURL: URL(string: "https://broker.example.test")!,
                                                            figmaRedirectURL: URL(string: text)!, appKind: .publicApp))
        }
        XCTAssertThrowsError(try FigmaOAuthConfiguration(clientID: "client secret", brokerBaseURL: URL(string: "https://broker.example.test")!,
                                                        figmaRedirectURL: URL(string: "https://broker.example.test/callback")!, appKind: .publicApp))
    }

    func testConfigurationDecodeRunsValidationAndPublicAppOmitsFolderScope() throws {
        let config = try configuration()
        XCTAssertEqual(try JSONDecoder().decode(FigmaOAuthConfiguration.self, from: JSONEncoder().encode(config)), config)
        XCTAssertFalse(config.scopes.contains("folders:read"))
        XCTAssertTrue(try configuration(kind: .privateApp).scopes.contains("folders:read"))
        let invalid = #"{"clientID":"client","brokerBaseURL":"http://unsafe.test","figmaRedirectURL":"https://safe.test/callback","appKind":"public"}"#
        XCTAssertThrowsError(try JSONDecoder().decode(FigmaOAuthConfiguration.self, from: Data(invalid.utf8)))
    }

    func testPKCEUsesRFC7636S256VectorAndNeverPutsVerifierInAuthorizationURL() throws {
        // RFC 7636 appendix B example: only synthetic published test material.
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        let input = Data(base64Encoded: verifier.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") + "=")!
        let attempt = try FigmaOAuthAttempt(configuration: configuration(), now: now, randomBytes: { _ in input })
        let parts = URLComponents(url: attempt.authorizationURL, resolvingAgainstBaseURL: false)!
        let query = Dictionary(uniqueKeysWithValues: parts.queryItems!.map { ($0.name, $0.value!) })
        XCTAssertEqual(parts.scheme, "https"); XCTAssertEqual(parts.host, "www.figma.com"); XCTAssertEqual(parts.path, "/oauth")
        XCTAssertEqual(query["code_challenge"], "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        XCTAssertEqual(query["code_challenge_method"], "S256")
        XCTAssertEqual(query["response_type"], "code")
        XCTAssertNil(query["code_verifier"]); XCTAssertNil(query["client_secret"])
        XCTAssertEqual(query["redirect_uri"], "https://broker.example.test/figma/callback")
        XCTAssertEqual(attempt.expiresAt.timeIntervalSince(now), 600)
        XCTAssertEqual(attempt.description, "FigmaOAuthAttempt(redacted)")
    }

    func testRandomGenerationFailureStopsAuthorization() throws {
        XCTAssertThrowsError(try FigmaOAuthAttempt(configuration: configuration(), now: now, randomBytes: { _ in Data() })) {
            XCTAssertEqual($0 as? FigmaOAuthError, .randomGenerationFailed)
        }
    }

    func testCallbackAcceptsOnlyExactRouteStateAndUnexpiredAttempt() throws {
        let attempt = try attempt()
        XCTAssertEqual(try attempt.validateCallback(callback(attempt), now: now), ticket)
        for text in ["figman://evil/callback", "figman://oauth/other", "figman://oauth/callback/", "https://oauth/callback",
                     "figman://user@oauth/callback", "figman://oauth:443/callback", "figman://oauth/%63allback"] {
            let url = URL(string: text + "?ticket=\(ticket)&state=\(attempt.state)")!
            XCTAssertThrowsError(try attempt.validateCallback(url, now: now))
        }
        XCTAssertThrowsError(try attempt.validateCallback(callback(attempt, suffix: "#fragment"), now: now))
        XCTAssertThrowsError(try attempt.validateCallback(callback(attempt), now: now.addingTimeInterval(600))) {
            XCTAssertEqual($0 as? FigmaOAuthError, .attemptExpired)
        }
        XCTAssertThrowsError(try attempt.validateCallback(callback(attempt), now: now.addingTimeInterval(-1)))
        let mismatch = URL(string: "figman://oauth/callback?ticket=\(ticket)&state=wrong")!
        XCTAssertThrowsError(try attempt.validateCallback(mismatch, now: now)) { XCTAssertEqual($0 as? FigmaOAuthError, .stateMismatch) }
    }

    func testCallbackRejectsDuplicateParametersErrorsAndTokensInURL() throws {
        let attempt = try attempt()
        for suffix in ["&state=duplicate", "&ticket=duplicate", "&%73tate=duplicate", "&access_token=not-allowed", "&unexpected=value"] {
            XCTAssertThrowsError(try attempt.validateCallback(callback(attempt, suffix: suffix), now: now))
        }
        let denied = URL(string: "figman://oauth/callback?state=\(attempt.state)&error=access_denied&error_description=untrusted-text")!
        XCTAssertThrowsError(try attempt.validateCallback(denied, now: now)) {
            XCTAssertEqual($0 as? FigmaOAuthError, .authorizationDenied)
            XCTAssertFalse($0.localizedDescription.contains("untrusted-text"))
        }
    }

    func testTokensValidateAndRedactDescriptionButAllowExpiredStoredRecordForRefresh() throws {
        let value = try FigmaOAuthTokens(accessToken: "synthetic-access", refreshToken: "synthetic-refresh", expiresAt: Date(timeIntervalSince1970: 1))
        XCTAssertTrue(value.isExpired)
        XCTAssertEqual(try JSONDecoder().decode(FigmaOAuthTokens.self, from: JSONEncoder().encode(value)), value)
        XCTAssertFalse(String(describing: value).contains("synthetic-access"))
        for token in ["", "token with spaces", "synthetic\r\nHeader:value", String(repeating: "x", count: 4097)] {
            XCTAssertThrowsError(try FigmaOAuthTokens(accessToken: token, refreshToken: "synthetic-refresh", expiresAt: now))
            XCTAssertThrowsError(try FigmaOAuthTokens(accessToken: "synthetic-access", refreshToken: token, expiresAt: now))
        }
    }

    func testTokenResponseRequiresBearerPositiveFiniteExpiryAndRefreshForExchange() throws {
        let valid = try FigmaOAuthBrokerClient.decodeTokens(Data(response.utf8), previousRefreshToken: nil, now: now)
        XCTAssertEqual(valid.expiresAt, now.addingTimeInterval(3600))
        for invalid in [
            #"{"access_token":"synthetic","refresh_token":"synthetic","token_type":"Basic","expires_in":3600}"#,
            #"{"access_token":"synthetic","refresh_token":"synthetic","token_type":"bearer","expires_in":0}"#,
            #"{"access_token":"synthetic","refresh_token":"synthetic","token_type":"bearer","expires_in":-1}"#,
            #"{"access_token":"synthetic","refresh_token":"synthetic","token_type":"bearer","expires_in":1e100}"#,
            #"{"access_token":"synthetic","refresh_token":"synthetic","token_type":"bearer","expires_in":true}"#,
            #"{"access_token":"synthetic","token_type":"bearer","expires_in":3600}"#] {
            XCTAssertThrowsError(try FigmaOAuthBrokerClient.decodeTokens(Data(invalid.utf8), previousRefreshToken: nil, now: now))
        }
    }

    func testExchangeSendsSecretsOnlyInBodyToConfiguredHTTPSBrokerAndPreventsReplay() async throws {
        let config = try configuration(), attempt = try attempt()
        let transport = OAuthMockTransport(configuration: config, now: now) { request in
            XCTAssertEqual(request.url?.absoluteString, "https://broker.example.test/desktop/v1/oauth/figma/exchange")
            XCTAssertEqual(request.httpMethod, "POST"); XCTAssertNil(request.url?.query)
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization")); XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: OAuthMockTransport.body(request)) as? [String: String])
            XCTAssertEqual(Set(body.keys), ["ticket", "state", "code_verifier", "redirect_uri"])
            XCTAssertEqual(body["ticket"], self.ticket); XCTAssertEqual(body["state"], attempt.state)
            XCTAssertEqual(body["code_verifier"]?.count, 43)
            XCTAssertEqual(body["redirect_uri"], config.figmaRedirectURL.absoluteString)
            return .json(self.response)
        }
        let result = try await transport.client.exchange(ticket: ticket, attempt: attempt)
        XCTAssertEqual(result.accessToken, "synthetic-access")
        do { _ = try await transport.client.exchange(ticket: ticket, attempt: attempt); XCTFail("Replay must fail") }
        catch { XCTAssertEqual(error as? FigmaOAuthError, .attemptAlreadyUsed) }
        XCTAssertEqual(transport.count, 1)
    }

    func testMismatchedConfigurationOrExpiredAttemptNeverCallsBroker() async throws {
        let config = try configuration()
        let transport = OAuthMockTransport(configuration: config, now: now.addingTimeInterval(600)) { _ in XCTFail("Must not request"); return .json(self.response) }
        do { _ = try await transport.client.exchange(ticket: ticket, attempt: attempt()); XCTFail("Expired attempt must fail") }
        catch { XCTAssertEqual(error as? FigmaOAuthError, .attemptExpired) }
        let mismatch = OAuthMockTransport(configuration: try configuration(kind: .privateApp), now: now) { _ in XCTFail("Must not request"); return .json(self.response) }
        do { _ = try await mismatch.client.exchange(ticket: ticket, attempt: attempt()); XCTFail("Changed config must fail") }
        catch { XCTAssertEqual(error as? FigmaOAuthError, .configurationMismatch) }
        XCTAssertEqual(transport.count, 0); XCTAssertEqual(mismatch.count, 0)
    }

    func testRefreshKeepsOldRefreshWhenBrokerOmitsItAndAcceptsRotation() async throws {
        for replacement in [nil, "synthetic-refresh-rotated"] as [String?] {
            let json = replacement.map { #"{"access_token":"synthetic-new","refresh_token":"\#($0)","token_type":"bearer","expires_in":1800}"# }
                ?? #"{"access_token":"synthetic-new","token_type":"bearer","expires_in":1800}"#
            let transport = OAuthMockTransport(configuration: try configuration(), now: now) { request in
                XCTAssertEqual(request.url?.path, "/desktop/v1/oauth/figma/refresh")
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: OAuthMockTransport.body(request)) as? [String: String])
                XCTAssertEqual(body, ["refresh_token": "synthetic-refresh-old"])
                return .json(json)
            }
            let tokens = try await transport.client.refresh(refreshToken: "synthetic-refresh-old")
            XCTAssertEqual(tokens.refreshToken, replacement ?? "synthetic-refresh-old")
            XCTAssertEqual(tokens.expiresAt, now.addingTimeInterval(1800))
        }
    }

    func testBrokerRejectsRedirectsErrorsNonJSONAndOversizedBodiesWithoutRawText() async throws {
        let cases: [(OAuthMockReply, FigmaOAuthError)] = [
            (.init(status: 302, headers: ["Content-Type": "application/json", "Location": "https://untrusted.test"], data: Data()), .redirectRejected),
            (.init(status: 401, headers: ["Content-Type": "application/json"], data: Data("untrusted-secret-error".utf8)), .unauthorized),
            (.init(status: 429, headers: ["Content-Type": "application/json"], data: Data()), .rateLimited),
            (.init(status: 500, headers: ["Content-Type": "application/json"], data: Data()), .brokerRejected(500)),
            (.init(status: 200, headers: ["Content-Type": "text/html"], data: Data("untrusted-secret-error".utf8)), .invalidTokenResponse),
            (.init(status: 200, headers: ["Content-Type": "application/json"], data: Data(repeating: 65, count: 65_537)), .responseTooLarge),
            (.init(status: 200, headers: ["Content-Type": "application/json", "Content-Length": "1000000"], data: Data()), .responseTooLarge)
        ]
        for (reply, expected) in cases {
            let transport = OAuthMockTransport(configuration: try configuration(), now: now) { _ in reply }
            do { _ = try await transport.client.refresh(refreshToken: "synthetic-refresh"); XCTFail("Invalid broker response must fail") }
            catch {
                XCTAssertEqual(error as? FigmaOAuthError, expected)
                XCTAssertFalse(error.localizedDescription.contains("untrusted-secret-error"))
            }
            XCTAssertEqual(transport.count, 1)
        }
    }

    func testNetworkErrorsAreSanitizedAndCancellationStaysCancellation() async throws {
        let transport = OAuthMockTransport(configuration: try configuration(), now: now) { _ in
            throw NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut, userInfo: [NSLocalizedDescriptionKey: "untrusted-secret-error"])
        }
        do { _ = try await transport.client.refresh(refreshToken: "synthetic-refresh"); XCTFail("Network error must fail") }
        catch { XCTAssertEqual(error as? FigmaOAuthError, .network); XCTAssertFalse(error.localizedDescription.contains("untrusted-secret-error")) }
        let task = Task { try Task.checkCancellation(); return try await transport.client.refresh(refreshToken: "synthetic-refresh") }
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancellation must fail") }
        catch { XCTAssertTrue(error is CancellationError) }
    }

    func testSessionConfigurationNeverSharesCookiesCredentialsOrCache() {
        let configuration = FigmaOAuthBrokerClient.privateSessionConfiguration()
        XCTAssertNil(configuration.httpCookieStorage); XCTAssertNil(configuration.urlCredentialStorage); XCTAssertNil(configuration.urlCache)
        XCTAssertFalse(configuration.httpShouldSetCookies); XCTAssertFalse(configuration.waitsForConnectivity)
    }
}

private struct OAuthMockReply {
    var status: Int
    var headers: [String: String]
    var data: Data
    static func json(_ body: String) -> Self { .init(status: 200, headers: ["Content-Type": "application/json"], data: Data(body.utf8)) }
}

/// In-memory URLProtocol only: no Figma, broker, network account, or Keychain access.
private final class OAuthMockTransport {
    let client: FigmaOAuthBrokerClient
    private let identifier = UUID().uuidString
    private let lock = NSLock()
    private var calls = 0
    var count: Int { lock.lock(); defer { lock.unlock() }; return calls }
    init(configuration: FigmaOAuthConfiguration, now: Date, handler: @escaping (URLRequest) throws -> OAuthMockReply) {
        let session = URLSessionConfiguration.ephemeral
        session.protocolClasses = [OAuthMockProtocol.self]
        session.httpAdditionalHeaders = ["X-Test-Identifier": identifier]
        client = FigmaOAuthBrokerClient(configuration: configuration, sessionConfiguration: session, now: { now })
        OAuthMockProtocol.register(identifier) { [weak self] request in
            self?.lock.lock(); self?.calls += 1; self?.lock.unlock()
            return try handler(request)
        }
    }
    deinit { OAuthMockProtocol.unregister(identifier) }
    static func body(_ request: URLRequest) throws -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var result = Data(), buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count < 0 { throw URLError(.cannotDecodeRawData) }
            if count == 0 { break }
            result.append(contentsOf: buffer.prefix(count))
        }
        return result
    }
}

private final class OAuthMockProtocol: URLProtocol {
    typealias Handler = (URLRequest) throws -> OAuthMockReply
    private static let lock = NSLock()
    private static var handlers: [String: Handler] = [:]
    static func register(_ id: String, handler: @escaping Handler) { lock.lock(); defer { lock.unlock() }; handlers[id] = handler }
    static func unregister(_ id: String) { lock.lock(); defer { lock.unlock() }; handlers.removeValue(forKey: id) }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); let handler = request.value(forHTTPHeaderField: "X-Test-Identifier").flatMap { Self.handlers[$0] }; Self.lock.unlock()
        do {
            guard let handler else { throw URLError(.unsupportedURL) }
            let reply = try handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: reply.data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
