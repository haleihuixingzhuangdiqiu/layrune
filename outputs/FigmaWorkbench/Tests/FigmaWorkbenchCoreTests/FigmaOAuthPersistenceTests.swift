import XCTest
@testable import FigmaWorkbenchCore

final class FigmaOAuthPersistenceTests: XCTestCase {
    func testEmptyDeploymentStaysUnavailableAndPartialConfigurationFails() throws {
        XCTAssertNil(try FigmaOAuthDeployment.configuration(values: [:]))
        XCTAssertThrowsError(try FigmaOAuthDeployment.configuration(values: ["FigmanOAuthClientID": "public-client"]))
        let config = try FigmaOAuthDeployment.configuration(values: fields())
        XCTAssertEqual(config?.appKind, .publicApp)
        var invalid = fields(); invalid["FigmanOAuthBrokerBaseURL"] = "http://localhost:8000"
        XCTAssertThrowsError(try FigmaOAuthDeployment.configuration(values: invalid))
    }

    func testStoredTokensAreBoundToExactDeploymentAndRoundTripWithoutOrdinaryFiles() throws {
        let original = try XCTUnwrap(FigmaOAuthDeployment.configuration(values: fields()))
        let tokens = try FigmaOAuthTokens(accessToken: "synthetic-access", refreshToken: "synthetic-refresh", expiresAt: Date(timeIntervalSince1970: 2_000_000_000))
        let record = FigmaOAuthCredentialRecord(tokens: tokens, configuration: original)
        let restored = try JSONDecoder().decode(FigmaOAuthCredentialRecord.self, from: JSONEncoder().encode(record))
        XCTAssertEqual(try restored.validated(for: original), tokens)
        for (key, value) in [("FigmanOAuthClientID", "another-client"),
                             ("FigmanOAuthBrokerBaseURL", "https://other.example"),
                             ("FigmanOAuthRedirectURL", "https://auth.example/different"),
                             ("FigmanOAuthAppKind", "private")] {
            var changed = fields(); changed[key] = value
            let config = try XCTUnwrap(FigmaOAuthDeployment.configuration(values: changed))
            XCTAssertThrowsError(try restored.validated(for: config))
        }
    }

    func testMalformedStoredTokensAreRejectedWithoutEchoingSecrets() throws {
        let json = Data(#"{"tokens":{"accessToken":"secret\nheader","refreshToken":"refresh","expiresAt":2000000000},"deploymentBinding":"anything"}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(FigmaOAuthCredentialRecord.self, from: json)) { error in
            XCTAssertFalse(error.localizedDescription.contains("secret"))
        }
    }

    func testFailedDeletionPreservesStoredSessionAndOldRefreshGeneration() async throws {
        let memory = SyntheticOAuthVaultStorage(), oldGeneration = UUID()
        let vault = injectedVault(memory)
        let old = try record("old-access"), refreshed = try record("old-session-refreshed")
        await vault.select(generation: oldGeneration)
        try await vault.save(old, generation: oldGeneration)
        memory.failDeletion()
        do { try await vault.removeAndInvalidate(nextGeneration: UUID()); XCTFail("Injected deletion must fail") }
        catch let error as CredentialStoreError { XCTAssertEqual(error, .cancelled) }
        let preserved = try await vault.read()
        XCTAssertEqual(preserved?.tokens, old.tokens)
        try await vault.save(refreshed, generation: oldGeneration)
        let continued = try await vault.read()
        XCTAssertEqual(continued?.tokens, refreshed.tokens, "Refusing disconnect must not break future refresh persistence")
    }

    func testFailedReplacementPreservesOldGenerationAndRejectsCandidateGeneration() async throws {
        let memory = SyntheticOAuthVaultStorage(), oldGeneration = UUID(), candidateGeneration = UUID()
        let vault = injectedVault(memory), old = try record("old-access"), candidate = try record("candidate-access")
        await vault.select(generation: oldGeneration)
        try await vault.save(old, generation: oldGeneration)
        memory.failWrite()
        do { try await vault.replace(candidate, generation: candidateGeneration); XCTFail("Injected replacement must fail") }
        catch let error as CredentialStoreError { XCTAssertEqual(error, .cancelled) }
        let preserved = try await vault.read()
        XCTAssertEqual(preserved?.tokens, old.tokens)
        try await vault.save(try record("old-refresh-still-valid"), generation: oldGeneration)
        do { try await vault.save(candidate, generation: candidateGeneration); XCTFail("Failed replacement cannot select a new generation") }
        catch { guard case FigmaOAuthPersistenceError.staleOperation = error else { XCTFail("Expected stale operation"); return } }
    }

    func testSuccessfulReplacementRejectsStaleRefreshBeforeWritingStorage() async throws {
        let memory = SyntheticOAuthVaultStorage(), oldGeneration = UUID(), newGeneration = UUID()
        let vault = injectedVault(memory), old = try record("old-access"), replacement = try record("replacement-access")
        await vault.select(generation: oldGeneration)
        try await vault.save(old, generation: oldGeneration)
        try await vault.replace(replacement, generation: newGeneration)
        let callsBeforeStaleWrite = memory.writeModes.count
        do { try await vault.save(old, generation: oldGeneration); XCTFail("Old refresh cannot overwrite replacement") }
        catch { guard case FigmaOAuthPersistenceError.staleOperation = error else { XCTFail("Expected stale operation"); return } }
        XCTAssertEqual(memory.writeModes.count, callsBeforeStaleWrite)
        let saved = try await vault.read()
        XCTAssertEqual(saved?.tokens, replacement.tokens)
        XCTAssertEqual(memory.writeModes, [false, true], "Refresh is noninteractive; explicit replacement may request confirmation")
        try await vault.save(try record("replacement-refreshed"), generation: newGeneration)
    }

    func testSuccessfulRemovalInvalidatesOldRefreshAndDoesNotRecreateCredentials() async throws {
        let memory = SyntheticOAuthVaultStorage(), oldGeneration = UUID()
        let vault = injectedVault(memory), old = try record("old-access")
        await vault.select(generation: oldGeneration)
        try await vault.save(old, generation: oldGeneration)
        try await vault.removeAndInvalidate(nextGeneration: UUID())
        let count = memory.writeModes.count
        do { try await vault.save(old, generation: oldGeneration); XCTFail("Old refresh cannot restore disconnected credentials") }
        catch { guard case FigmaOAuthPersistenceError.staleOperation = error else { XCTFail("Expected stale operation"); return } }
        let absent = try await vault.read()
        XCTAssertNil(absent)
        XCTAssertEqual(memory.writeModes.count, count)
    }

    func testDefaultReadsAndRefreshWritesAreNoninteractiveAndCancelledWriteDoesNothing() async throws {
        let memory = SyntheticOAuthVaultStorage(), generation = UUID()
        let vault = injectedVault(memory), fixture = try record("synthetic-access")
        await vault.select(generation: generation)
        try await vault.save(fixture, generation: generation)
        _ = try await vault.read()
        _ = try await vault.read(allowInteraction: true)
        XCTAssertEqual(memory.readModes, [false, true])
        XCTAssertEqual(memory.writeModes, [false])
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await vault.save(fixture, generation: generation)
        }
        do { try await task.value; XCTFail("Cancelled refresh must not save") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(memory.writeModes, [false])
    }

    private func record(_ accessToken: String) throws -> FigmaOAuthCredentialRecord {
        let configuration = try XCTUnwrap(FigmaOAuthDeployment.configuration(values: fields()))
        let tokens = try FigmaOAuthTokens(accessToken: accessToken, refreshToken: "synthetic-refresh", expiresAt: Date(timeIntervalSince1970: 2_000_000_000))
        return FigmaOAuthCredentialRecord(tokens: tokens, configuration: configuration)
    }
    private func injectedVault(_ memory: SyntheticOAuthVaultStorage) -> FigmaOAuthCredentialVault {
        FigmaOAuthCredentialVault(read: { try memory.read($0) }, save: { try memory.save($0, $1) }, delete: { try memory.delete() })
    }

    private func fields() -> [String: Any] {
        ["FigmanOAuthClientID": "public-client", "FigmanOAuthBrokerBaseURL": "https://auth.example",
         "FigmanOAuthRedirectURL": "https://auth.example/oauth/figma/callback", "FigmanOAuthAppKind": "public"]
    }
}

/// In-memory failure injection only: these tests never instantiate a Keychain-backed vault.
private final class SyntheticOAuthVaultStorage: @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    private var failNextWrite = false, failNextDeletion = false
    private var reads: [Bool] = [], writes: [Bool] = []
    var readModes: [Bool] { lock.lock(); defer { lock.unlock() }; return reads }
    var writeModes: [Bool] { lock.lock(); defer { lock.unlock() }; return writes }
    func failWrite() { lock.lock(); defer { lock.unlock() }; failNextWrite = true }
    func failDeletion() { lock.lock(); defer { lock.unlock() }; failNextDeletion = true }
    func read(_ allowInteraction: Bool) throws -> Data? {
        lock.lock(); defer { lock.unlock() }; reads.append(allowInteraction); return data
    }
    func save(_ bytes: Data, _ allowInteraction: Bool) throws {
        lock.lock(); defer { lock.unlock() }; writes.append(allowInteraction)
        if failNextWrite { failNextWrite = false; throw CredentialStoreError.cancelled }
        data = bytes
    }
    func delete() throws {
        lock.lock(); defer { lock.unlock() }
        if failNextDeletion { failNextDeletion = false; throw CredentialStoreError.cancelled }
        data = nil
    }
}
