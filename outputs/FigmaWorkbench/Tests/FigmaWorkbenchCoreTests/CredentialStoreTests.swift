import Foundation
import Security
import XCTest
@testable import FigmaWorkbenchCore

/// These tests build queries and map synthetic status codes only. No real Keychain access.
final class CredentialStoreTests: XCTestCase {
    func testLegacyNonInteractiveReadRestoresPreviousPolicyAfterSuccess() throws {
        let coordinator = KeychainOperationCoordinator()
        var events = [String]()
        let value = try coordinator.perform(allowInteraction: false,
            getInteractionAllowed: { events.append("get"); return (errSecSuccess, true) },
            setInteractionAllowed: { events.append("set:\($0)"); return errSecSuccess },
            operation: { events.append("read"); return "synthetic-result" })
        XCTAssertEqual(value, "synthetic-result")
        XCTAssertEqual(events, ["get", "set:false", "read", "set:true"])
    }

    func testLegacyNonInteractiveReadRestoresPolicyAfterCancellation() {
        let coordinator = KeychainOperationCoordinator()
        var states = [Bool]()
        XCTAssertThrowsError(try coordinator.perform(allowInteraction: false,
            getInteractionAllowed: { (errSecSuccess, true) },
            setInteractionAllowed: { states.append($0); return errSecSuccess },
            operation: { throw CredentialStoreError.cancelled })) {
            XCTAssertEqual($0 as? CredentialStoreError, .cancelled)
        }
        XCTAssertEqual(states, [false, true])
    }

    func testExistingNoInteractionPolicyIsNeverLoosened() throws {
        let coordinator = KeychainOperationCoordinator()
        var operations = 0
        try coordinator.perform(allowInteraction: false,
            getInteractionAllowed: { (errSecSuccess, false) },
            setInteractionAllowed: { _ in XCTFail("Must preserve existing false policy"); return errSecSuccess },
            operation: { operations += 1 })
        try coordinator.perform(allowInteraction: true,
            getInteractionAllowed: { XCTFail("Explicit action must not change process policy"); return (errSecSuccess, false) },
            setInteractionAllowed: { _ in XCTFail("Explicit action must not force interaction on"); return errSecSuccess },
            operation: { operations += 1 })
        XCTAssertEqual(operations, 2)
    }

    func testNonInteractivePolicyFailurePreventsCredentialOperation() {
        let coordinator = KeychainOperationCoordinator()
        XCTAssertThrowsError(try coordinator.perform(allowInteraction: false,
            getInteractionAllowed: { (errSecNotAvailable, true) },
            setInteractionAllowed: { _ in XCTFail("Must not set after failed policy read"); return errSecSuccess },
            operation: { XCTFail("Must not access credentials without verified no-interaction policy") })) {
            XCTAssertEqual($0 as? CredentialStoreError, .keychain(errSecNotAvailable))
        }
        XCTAssertThrowsError(try coordinator.perform(allowInteraction: false,
            getInteractionAllowed: { (errSecSuccess, true) },
            setInteractionAllowed: { _ in errSecInteractionNotAllowed },
            operation: { XCTFail("Must not access credentials after failed policy write") })) {
            XCTAssertEqual($0 as? CredentialStoreError, .interactionRequired)
        }
    }

    func testRestorationFailureIsNotReportedAsSuccessfulCredentialRead() {
        let coordinator = KeychainOperationCoordinator()
        XCTAssertThrowsError(try coordinator.perform(allowInteraction: false,
            getInteractionAllowed: { (errSecSuccess, true) },
            setInteractionAllowed: { allowed in allowed ? errSecNotAvailable : errSecSuccess },
            operation: { "synthetic-result" })) {
            XCTAssertEqual($0 as? CredentialStoreError, .keychain(errSecNotAvailable))
        }
    }

    func testStartupReadDisallowsSystemInteractionAndKeepsExactCredentialScope() {
        let store = KeychainCredentialStore(service: "test.fixture.service", account: "test-fixture-account")
        let request = store.readRequest()
        XCTAssertEqual(request[kSecUseAuthenticationUI as String] as? String, kSecUseAuthenticationUIFail as String)
        XCTAssertEqual(request[kSecClass as String] as? String, kSecClassGenericPassword as String)
        XCTAssertEqual(request[kSecAttrService as String] as? String, "test.fixture.service")
        XCTAssertEqual(request[kSecAttrAccount as String] as? String, "test-fixture-account")
        XCTAssertEqual(request[kSecAttrSynchronizable as String] as? Bool, false)
        XCTAssertEqual(request[kSecMatchLimit as String] as? String, kSecMatchLimitOne as String)
        XCTAssertEqual(request[kSecReturnData as String] as? Bool, true)
        XCTAssertNil(request[kSecValueData as String])
    }

    func testExplicitUnlockAloneAllowsSystemInteraction() {
        let store = KeychainCredentialStore(service: "test.fixture.service", account: "test-fixture-account")
        let explicit = store.readRequest(allowInteraction: true)
        XCTAssertEqual(explicit[kSecUseAuthenticationUI as String] as? String, kSecUseAuthenticationUIAllow as String)
        XCTAssertEqual(store.readRequest()[kSecUseAuthenticationUI as String] as? String, kSecUseAuthenticationUIFail as String)
        XCTAssertEqual(explicit.count, store.readRequest().count)
    }

    func testAuthorizationRequiredAndUserCancellationHaveSpecificErrors() {
        XCTAssertEqual(CredentialStoreError.fromKeychainStatus(errSecInteractionNotAllowed), .interactionRequired)
        XCTAssertEqual(CredentialStoreError.fromKeychainStatus(errSecAuthFailed), .interactionRequired)
        XCTAssertEqual(CredentialStoreError.fromKeychainStatus(errSecUserCanceled), .cancelled)
        XCTAssertEqual(CredentialStoreError.fromKeychainStatus(errSecNotAvailable), .keychain(errSecNotAvailable))
        XCTAssertTrue(CredentialStoreError.interactionRequired.localizedDescription.contains("连接窗口解锁"))
        XCTAssertTrue(CredentialStoreError.cancelled.localizedDescription.contains("保持不变"))
    }

    func testTokenValidationPreservesExistingSafetyRules() throws {
        XCTAssertEqual(try KeychainCredentialStore.validatedToken("  synthetic-fixture\n"), "synthetic-fixture")
        for token in ["", "  ", "fixture\r\nHeader:value", "fixture with space", String(repeating: "x", count: 4097)] {
            XCTAssertThrowsError(try KeychainCredentialStore.validatedToken(token)) {
                XCTAssertEqual($0 as? CredentialStoreError, .invalidToken)
            }
        }
    }
}
