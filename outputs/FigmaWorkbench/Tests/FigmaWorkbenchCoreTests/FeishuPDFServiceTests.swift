import Foundation
import XCTest
@testable import FigmaWorkbenchCore

/// Deliberately exercises only rejected inputs: no status, authorization or valid-source export calls.
final class FeishuPDFServiceTests: XCTestCase {
    private func assertRejected(_ inputs: [String], as expected: FeishuPDFError,
                                file: StaticString = #filePath, line: UInt = #line) async throws {
        let service = FeishuPDFService()
        let untouchedRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("figman-invalid-feishu-" + UUID().uuidString, isDirectory: true)
        let output = untouchedRoot.appendingPathComponent("output", isDirectory: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: untouchedRoot.path), file: file, line: line)
        // The directory is never created by this test. Even a nested output path must remain absent.
        for input in inputs {
            let url = try XCTUnwrap(URL(string: input), file: file, line: line)
            do {
                _ = try await service.exportPDF(sourceURL: url, directory: output)
                XCTFail("An invalid source was accepted", file: file, line: line)
            } catch {
                XCTAssertEqual(error as? FeishuPDFError, expected, file: file, line: line)
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: untouchedRoot.path), file: file, line: line)
        }
    }

    func testRejectsLookalikeAndExternalHostsWithoutWriting() async throws {
        try await assertRejected([
            "https://feishu.cn.attacker.test/docx/example",
            "https://larksuite.com.attacker.test/wiki/example",
            "https://notfeishu.cn/docx/example",
            "https://notlarksuite.com/slides/example",
            "https://127.0.0.1/docx/example",
            "https://localhost/docx/example"
        ], as: .invalidURL)
    }

    func testRejectsNonHTTPSUserInfoAndNonstandardPortsWithoutWriting() async throws {
        try await assertRejected([
            "http://tenant.feishu.cn/docx/example",
            "ftp://tenant.larksuite.com/docx/example",
            "file:///tmp/docx/example",
            "javascript:alert(1)",
            "https://user:placeholder@tenant.feishu.cn/docx/example",
            "https://user@tenant.feishu.cn/docx/example",
            "https://tenant.feishu.cn@attacker.test/docx/example",
            "https://tenant.larksuite.com:444/docx/example"
        ], as: .invalidURL)
    }

    func testRejectsDocumentTypesWithoutOfficialPDFSupportWithoutWriting() async throws {
        try await assertRejected([
            "https://tenant.feishu.cn/sheets/example",
            "https://tenant.feishu.cn/base/example",
            "https://tenant.feishu.cn/bitable/example",
            "https://tenant.larksuite.com/file/example",
            "https://tenant.feishu.cn/drive/folder/example",
            "https://tenant.feishu.cn/mindnotes/example",
            "https://tenant.feishu.cn/page/example"
        ], as: .unsupportedDocument)
    }

    func testRejectsMissingExtraAndUnsafeSourceIdentifiersWithoutWriting() async throws {
        try await assertRejected([
            "https://tenant.feishu.cn/",
            "https://tenant.feishu.cn/docx",
            "https://tenant.feishu.cn/docx/",
            "https://tenant.feishu.cn/docx/example/extra",
            "https://tenant.feishu.cn/docx/%2E%2E",
            "https://tenant.feishu.cn/docx/example%0Ainjected",
            "https://tenant.feishu.cn/docx/example%20injected",
            "https://tenant.feishu.cn/docx/" + String(repeating: "x", count: 513)
        ], as: .unsupportedDocument)
    }

    func testRejectedInputIsNotEchoedInUserFacingError() async throws {
        let marker = "PRIVATE_INPUT_MUST_NOT_BE_ECHOED"
        let url = try XCTUnwrap(URL(string: "https://attacker.test/docx/" + marker))
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            _ = try await FeishuPDFService().exportPDF(sourceURL: url, directory: output)
            XCTFail("An untrusted host was accepted")
        } catch {
            XCTAssertEqual(error as? FeishuPDFError, .invalidURL)
            XCTAssertFalse(error.localizedDescription.contains(marker))
            XCTAssertFalse(error.localizedDescription.contains("attacker.test"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }
}

final class DocumentRoutingTests: XCTestCase {
    func testFirstConfigurationUsesExplicitNewNamedProfileWithoutSwitchingDefault() {
        XCTAssertEqual(FeishuPDFService.configurationArguments(brand: .lark, profile: "Figman-Lark-fixture"),
                       ["config", "init", "--new", "--name", "Figman-Lark-fixture", "--brand", "lark", "--lang", "zh_cn"])
    }

    func testConfigurationURLRequiresOptInCompleteLineAndMatchingBrand() {
        var ordinaryLogin = DocumentAuthorizationParser(brand: .lark)
        let url = "https://accounts.larksuite.com/authorize?test=fixture"
        XCTAssertNil(ordinaryLogin.consume(Data((url + "\n").utf8), isError: true))
        var setup = DocumentAuthorizationParser(brand: .lark, allowsConfigurationURL: true)
        XCTAssertNil(setup.consume(Data("  https://accounts.feishu.cn/authorize?test=fixture\n".utf8), isError: true))
        XCTAssertNil(setup.consume(Data(("  " + url).utf8), isError: true))
        XCTAssertEqual(setup.consume(Data("\n".utf8), isError: true)?.absoluteString, url)
    }

    func testConfigurationSubprocessStreamsStderrURLBeforeExit() async throws {
        let authorization = expectation(description: "configuration URL before child exit")
        let command = #"printf '  %s\n' 'https://accounts.larksuite.com/authorize?test=fixture' >&2; exec /bin/sleep 5"#
        let task = Task {
            try await FeishuPDFService.run(URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", command], timeout: 10,
                                          authorizationBrand: .lark, configuration: true) { _ in authorization.fulfill() }
        }
        await fulfillment(of: [authorization], timeout: 2)
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled child reported success") }
        catch { XCTAssertEqual(error as? FeishuPDFError, .cancelled) }
    }

    func testBrandDetectionRejectsLookalikesAndCredentials() throws {
        XCTAssertEqual(DocumentServiceBrand.detect(url: try XCTUnwrap(URL(string: "https://team.larksuite.com/wiki/Doc_12?x=1"))), .lark)
        XCTAssertEqual(DocumentServiceBrand.detect(url: try XCTUnwrap(URL(string: "https://team.feishu.cn/docx/Doc_12"))), .feishu)
        for value in ["https://larksuite.com.bad.test/wiki/doc", "https://user:secret@team.larksuite.com/docx/doc", "http://team.larksuite.com/docx/doc"] {
            XCTAssertNil(DocumentServiceBrand.detect(url: try XCTUnwrap(URL(string: value))))
        }
    }

    func testValidLarkWikiSourceRemovesTrackingOnly() throws {
        let value = try FeishuPDFService.validSourceURL(XCTUnwrap(URL(string: "https://team.larksuite.com/wiki/Doc_12?from=test#anchor")))
        XCTAssertEqual(value.absoluteString, "https://team.larksuite.com/wiki/Doc_12")
    }

    func testRoutingUsesExplicitMatchingProfileAndNeverOtherBrand() throws {
        let data = Data(#"[{"name":"china","brand":"feishu","active":true},{"name":"global","brand":"lark","active":false}]"#.utf8)
        XCTAssertEqual(try FeishuPDFService.profileName(from: data, brand: .lark), "global")
        XCTAssertEqual(try FeishuPDFService.profileName(from: data, brand: .feishu), "china")
        let onlyChina = Data(#"[{"name":"china","brand":"feishu","active":true}]"#.utf8)
        XCTAssertThrowsError(try FeishuPDFService.profileName(from: onlyChina, brand: .lark)) { XCTAssertEqual($0 as? FeishuPDFError, .brandConfigurationRequired(.lark)) }
    }

    func testAmbiguousProfilesFailClosedUnlessEffectiveIsSpecified() throws {
        let ambiguous = Data(#"[{"name":"one","brand":"lark"},{"name":"two","brand":"lark"}]"#.utf8)
        XCTAssertThrowsError(try FeishuPDFService.profileName(from: ambiguous, brand: .lark)) { XCTAssertEqual($0 as? FeishuPDFError, .ambiguousProfiles(.lark)) }
        let explicit = Data(#"[{"name":"one","brand":"lark","active":true},{"name":"two","brand":"lark","effective":true}]"#.utf8)
        XCTAssertEqual(try FeishuPDFService.profileName(from: explicit, brand: .lark), "two")
    }

    func testAuthorizationParsesChunkedNestedNoNewlineAndOnlyOnce() throws {
        var parser = DocumentAuthorizationParser(brand: .lark)
        XCTAssertNil(parser.consume(Data(#"{"data":{"event":"device_authorization","verification_uri_complete":"https://accounts.lark"#.utf8), isError: false))
        let url = parser.consume(Data(#"suite.com/authorize?test=fixture"}}"#.utf8), isError: false)
        XCTAssertEqual(url?.absoluteString, "https://accounts.larksuite.com/authorize?test=fixture")
        XCTAssertNil(parser.consume(Data(#"{"event":"device_authorization","verification_uri_complete":"https://accounts.larksuite.com/authorize"}"#.utf8), isError: false))
    }

    func testAuthorizationRejectsDifferentBrandAndRecoversAfterOversizedLine() {
        var parser = DocumentAuthorizationParser(brand: .lark)
        XCTAssertNil(parser.consume(Data(#"{"event":"device_authorization","verification_uri_complete":"https://accounts.feishu.cn/authorize"}"#.utf8) + Data([10]), isError: false))
        XCTAssertNil(parser.consume(Data(repeating: 65, count: 70_000), isError: false))
        let valid = Data(#"{"event":"device_authorization","verification_url":"https://accounts.larksuite.com/authorize?test=fixture"}"#.utf8)
        XCTAssertNil(parser.consume(valid, isError: false))
        XCTAssertNotNil(parser.consume(Data([10]) + valid + Data([10]), isError: false))
    }

    func testAuthorizationAcceptsSeparateStderrJSONWithoutMixingStreams() {
        var parser = DocumentAuthorizationParser(brand: .feishu)
        XCTAssertNil(parser.consume(Data("diagnostic without newline".utf8), isError: false))
        let event = Data(#"{"event":"device_authorization","verification_uri_complete":"https://accounts.feishu.cn/authorize?test=fixture"}"#.utf8)
        XCTAssertNotNil(parser.consume(event, isError: true))
    }

    func testSubprocessDeliversAuthorizationBeforeChildExitsAndCanCancel() async throws {
        let authorization = expectation(description: "streamed URL before child exit")
        // Synthetic output only: no real CLI, network, accounts, device codes or credentials.
        let command = #"printf '%s' '{"event":"device_authorization","verification_uri_complete":"https://accounts.larksuite.com/authorize?test=fixture"}'; exec /bin/sleep 5"#
        let task = Task {
            try await FeishuPDFService.run(URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", command], timeout: 10,
                                          authorizationBrand: .lark) { _ in authorization.fulfill() }
        }
        await fulfillment(of: [authorization], timeout: 2)
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled child reported success") }
        catch { XCTAssertEqual(error as? FeishuPDFError, .cancelled) }
    }
}
