import Foundation
import Darwin
import XCTest
@testable import FigmaWorkbenchCore

final class LocalizationCoverageTests: XCTestCase {
    private var originalEnvironment: String?
    private var originalPreference: Any?

    override func setUp() {
        super.setUp()
        originalEnvironment = ProcessInfo.processInfo.environment["FIGMAN_LANGUAGE"]
        originalPreference = UserDefaults.standard.object(forKey: "figman.language")
        unsetenv("FIGMAN_LANGUAGE")
    }

    override func tearDown() {
        if let originalPreference { UserDefaults.standard.set(originalPreference, forKey: "figman.language") }
        else { UserDefaults.standard.removeObject(forKey: "figman.language") }
        if let originalEnvironment { setenv("FIGMAN_LANGUAGE", originalEnvironment, 1) }
        else { unsetenv("FIGMAN_LANGUAGE") }
        super.tearDown()
    }

    func testEnglishCoreMessagesAndDefaultsDoNotContainChinese() throws {
        let original = L10n.language; L10n.language = .en; defer { L10n.language = original }
        let values = [PRDStoreError.invalidLink.localizedDescription, RequirementStoreError.missingSource.localizedDescription,
                      FigmaOAuthError.network.localizedDescription, FigmaAPIError(kind: .unauthorized).localizedDescription,
                      WorkStatus.inProgress.title, SectionSort.visual.title, AIInstructionTemplate.defaultTemplate,
                      CodexFailureReason.rateLimited.title, PRDPDFState.awaitingAuthorization.title,
                      PRDSourceFilter.feishu.title, FigmaRequestSettings.recommended(seat: .dev, plan: .pro).summary]
        for value in values { XCTAssertFalse(value.unicodeScalars.contains { (0x4E00...0x9FFF).contains(Int($0.value)) }, value) }
    }
    func testChangingLanguageDoesNotTranslateUserContent() {
        let original = L10n.language; defer { L10n.language = original }
        let userTemplate = "用户自定义 {section_name}"
        L10n.language = .en
        XCTAssertEqual(AIInstructionTemplate.render(template: userTemplate, values: ["section_name": "原始设计名称"]), "用户自定义 原始设计名称")
        XCTAssertEqual(AIInstructionTemplate.compose(main: "Task", additional: "用户自定义流程"), "Task\n\n---\n\nAdditional user instructions\n\n用户自定义流程")
    }

    func testDisplayedDatesFollowAppLanguageWithoutChangingTimestamp() {
        let value = Date(timeIntervalSince1970: 1_792_008_000)
        let timestamp = value.timeIntervalSince1970
        L10n.language = .en
        let english = L10n.date(value)
        XCTAssertTrue(english.contains("Oct"), english)
        XCTAssertFalse(english.unicodeScalars.contains { (0x4E00...0x9FFF).contains(Int($0.value)) }, english)
        L10n.language = .zh
        let chinese = L10n.date(value, time: .standard)
        XCTAssertTrue(chinese.contains("年") && chinese.contains("月"), chinese)
        XCTAssertNotEqual(english, chinese)
        XCTAssertEqual(value.timeIntervalSince1970, timestamp)
    }
}
