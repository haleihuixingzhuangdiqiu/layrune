import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class FigmaAuthenticationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testDescriptionsAndReflectionDoNotExposeCredentials() {
        for auth in [FigmaAuthentication.personalAccessToken("PAT-test-secret"), .oauth(accessToken: "OAuth-test-secret", appKind: .privateApp)] {
            XCTAssertFalse(String(describing: auth).contains("test-secret"))
            XCTAssertFalse(String(reflecting: auth).contains("test-secret"))
            var dumpValue = ""; dump(auth, to: &dumpValue)
            XCTAssertFalse(dumpValue.contains("test-secret"))
        }
    }

    func testPATAndUnexpiredOAuthDoNotRefreshAndClearDoesNotFallback() async throws {
        let date = now, session = FigmaAuthenticationSession(now: { self.now })
        try await session.configurePAT(token: " synthetic-pat ")
        expectPAT(try await session.currentAuthorization(), "synthetic-pat")
        try await session.configureOAuth(tokens: tokens(expiry: date.addingTimeInterval(61)), appKind: .privateApp) { _ in
            XCTFail("Unexpired authorization must not refresh"); throw URLError(.unknown)
        }
        expectOAuth(try await session.currentAuthorization(), "synthetic-access", .privateApp)
        await session.clear()
        do { _ = try await session.currentAuthorization(); XCTFail("Cleared session cannot reuse credentials") }
        catch let error as FigmaAuthenticationError { XCTAssertEqual(error, .notConnected) }
    }

    func testRefreshStartsAtSixtySecondsAndConcurrentWaitersShareOneRefresh() async throws {
        let date = now, gate = AuthenticationGate(), counter = AuthenticationCounter()
        let session = FigmaAuthenticationSession(now: { date })
        let renewed = try tokens(access: "renewed-access", expiry: date.addingTimeInterval(3600))
        try await session.configureOAuth(tokens: tokens(expiry: date.addingTimeInterval(60)), appKind: .publicApp) { previous in
            XCTAssertEqual(previous.refreshToken, "synthetic-refresh")
            await counter.increment(); await gate.arrived(); await gate.waitForRelease()
            return renewed
        }
        let requests = (0..<8).map { _ in Task { try await session.currentAuthorization() } }
        await gate.waitForArrival(); await gate.release()
        for request in requests { expectOAuth(try await request.value, "renewed-access", .publicApp) }
        let count = await counter.value
        XCTAssertEqual(count, 1)
        expectOAuth(try await session.currentAuthorization(), "renewed-access", .publicApp)
    }

    func testRefreshFailureNeverReturnsExpiredAccessAndSanitizesUnexpectedErrors() async throws {
        let date = now, session = FigmaAuthenticationSession(now: { self.now })
        try await session.configureOAuth(tokens: tokens(expiry: date.addingTimeInterval(-1)), appKind: .privateApp) { _ in
            throw NSError(domain: "private-refresh-response", code: 1, userInfo: [NSLocalizedDescriptionKey: "secret-token-response"])
        }
        for _ in 0..<2 {
            do { _ = try await session.currentAuthorization(); XCTFail("Refresh failure must not fall back") }
            catch let error as FigmaAuthenticationError {
                XCTAssertEqual(error, .refreshFailed)
                XCTAssertFalse(error.localizedDescription.contains("secret-token-response"))
            }
        }
    }

    func testExpiredRefreshResponseRejectedWithoutBecomingCurrent() async throws {
        let date = now, session = FigmaAuthenticationSession(now: { self.now })
        let invalid = try tokens(access: "already-expired", expiry: date)
        try await session.configureOAuth(tokens: tokens(expiry: date), appKind: .privateApp) { _ in invalid }
        do { _ = try await session.currentAuthorization(); XCTFail("Expired response must fail") }
        catch let error as FigmaAuthenticationError { XCTAssertEqual(error, .invalidRefreshedAuthorization) }
    }

    func testClearAndModeSwitchCancelWaitersAndIgnoreLateRefresh() async throws {
        let date = now, gate = AuthenticationGate()
        let session = FigmaAuthenticationSession(now: { date })
        let late = try tokens(access: "late-old-access", expiry: date.addingTimeInterval(3600))
        try await session.configureOAuth(tokens: tokens(expiry: date), appKind: .privateApp) { _ in
            await gate.arrived(); await gate.waitForRelease() // Intentionally ignores cancellation.
            return late
        }
        let pending = Task { try await session.currentAuthorization() }
        await gate.waitForArrival()
        await session.clear()
        try await session.configurePAT(token: "replacement-pat")
        do { _ = try await pending.value; XCTFail("Old waiter must be cancelled") }
        catch { XCTAssertTrue(error is CancellationError) }
        await gate.release()
        expectPAT(try await session.currentAuthorization(), "replacement-pat")
        await Task.yield()
        expectPAT(try await session.currentAuthorization(), "replacement-pat")
    }

    func testCallerCancellationReturnsWithoutWaitingForIgnoringRefresh() async throws {
        let date = now, gate = AuthenticationGate()
        let session = FigmaAuthenticationSession(now: { date })
        let late = try tokens(access: "late-access", expiry: date.addingTimeInterval(3600))
        try await session.configureOAuth(tokens: tokens(expiry: date), appKind: .privateApp) { _ in
            await gate.arrived(); await gate.waitForRelease()
            return late
        }
        let pending = Task { try await session.currentAuthorization() }
        await gate.waitForArrival(); pending.cancel()
        do { _ = try await pending.value; XCTFail("Cancelled waiter must finish promptly") }
        catch { XCTAssertTrue(error is CancellationError) }
        try await session.configurePAT(token: "after-cancellation")
        await gate.release()
        expectPAT(try await session.currentAuthorization(), "after-cancellation")
    }

    private func tokens(access: String = "synthetic-access", expiry: Date) throws -> FigmaOAuthTokens {
        try FigmaOAuthTokens(accessToken: access, refreshToken: "synthetic-refresh", expiresAt: expiry)
    }
    private func expectPAT(_ auth: FigmaAuthentication, _ value: String, file: StaticString = #filePath, line: UInt = #line) {
        guard case .personalAccessToken(let token) = auth else { XCTFail("Expected PAT", file: file, line: line); return }
        XCTAssertEqual(token, value, file: file, line: line)
    }
    private func expectOAuth(_ auth: FigmaAuthentication, _ value: String, _ kind: FigmaOAuthAppKind, file: StaticString = #filePath, line: UInt = #line) {
        guard case .oauth(let token, let actualKind) = auth else { XCTFail("Expected OAuth", file: file, line: line); return }
        XCTAssertEqual(token, value, file: file, line: line); XCTAssertEqual(actualKind, kind, file: file, line: line)
    }
}

private actor AuthenticationCounter {
    var value = 0
    func increment() { value += 1 }
}
private actor AuthenticationGate {
    private var arrivedFlag = false, released = false
    private var arrivalWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
    func arrived() { arrivedFlag = true; let all = arrivalWaiters; arrivalWaiters = []; all.forEach { $0.resume() } }
    func waitForArrival() async { if !arrivedFlag { await withCheckedContinuation { arrivalWaiters.append($0) } } }
    func release() { released = true; let all = releaseWaiters; releaseWaiters = []; all.forEach { $0.resume() } }
    func waitForRelease() async { if !released { await withCheckedContinuation { releaseWaiters.append($0) } } }
}
