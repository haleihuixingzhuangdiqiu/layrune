import XCTest
@testable import FigmaWorkbenchCore

final class AIInstructionTemplateTests: XCTestCase {
    func testReplacesSupportedTokensOnceWithoutRenderingInsertedValues() {
        let rendered = AIInstructionTemplate.render(
            template: "{project_name} / {section_name} / {project_name}",
            values: ["project_name": "名称含 {section_name}", "section_name": "详情页"])
        XCTAssertEqual(rendered, "名称含 {section_name} / 详情页 / 名称含 {section_name}")
    }

    func testUnicodeAndLiteralReplacementCharactersArePreserved() {
        let rendered = AIInstructionTemplate.render(
            template: "👩🏽‍💻 项目：{project_name}\n来源：{figma_url}\n路径：{export_path}",
            values: ["project_name": "设计 café 🧩", "figma_url": "https://example.com/设计?x=$1",
                     "export_path": "/工作区/资料 $HOME\\docs"])
        XCTAssertEqual(rendered, "👩🏽‍💻 项目：设计 café 🧩\n来源：https://example.com/设计?x=$1\n路径：/工作区/资料 $HOME\\docs")
    }

    func testUnknownTokensAndKnownTokensWithoutValuesStayVisible() {
        let rendered = AIInstructionTemplate.render(template: "{unknown} {design_version} {Project} {export_path}",
                                                     values: ["unknown": "不可替换", "export_path": "/导出"])
        XCTAssertEqual(rendered, "{unknown} {design_version} {Project} /导出")
    }

    func testWhitespaceOnlyTemplateUsesDefaultAndRendersAllFiveValues() {
        let values = ["project_name": "项目", "section_name": "分区", "figma_url": "https://example.com/design",
                      "export_path": "/资料", "design_version": "版本证据"]
        let rendered = AIInstructionTemplate.render(template: " \n\t　", values: values)
        XCTAssertEqual(rendered, AIInstructionTemplate.render(template: AIInstructionTemplate.defaultTemplate, values: values))
        for key in AIInstructionTemplate.supportedKeys { XCTAssertFalse(rendered.contains("{" + key + "}")) }
        XCTAssertTrue(rendered.contains("PRD/tasks.json"))
        XCTAssertTrue(rendered.contains("capture-report.json"))
        XCTAssertTrue(rendered.contains("不要求遍历整个目录"))
    }

    func testCustomTemplateFormattingIsNotTrimmed() {
        XCTAssertEqual(AIInstructionTemplate.render(template: "  {section_name}\n\n", values: ["section_name": "分区"]), "  分区\n\n")
    }

    func testAdditionalInstructionsAreAppendedVerbatimWithoutPlaceholderSubstitution() {
        let additional = "  验收：先运行现有回归。\n合并：保留 {section_name} 字面值。\n```sh\necho '$HOME'\n```\n  "
        let composed = AIInstructionTemplate.compose(main: "主说明\n", additional: additional)
        XCTAssertEqual(composed, "主说明\n\n\n---\n\n用户补充要求\n\n" + additional)
        XCTAssertTrue(composed.hasSuffix(additional))
    }

    func testEmptyAdditionalDoesNotAddHeadingAndEmptyMainReturnsAdditionalAsIs() {
        XCTAssertEqual(AIInstructionTemplate.compose(main: "主说明", additional: ""), "主说明")
        XCTAssertEqual(AIInstructionTemplate.compose(main: "主说明\n", additional: " \n\t"), "主说明\n")
        XCTAssertEqual(AIInstructionTemplate.compose(main: " \n", additional: "  额外要求\n"), "  额外要求\n")
    }
}
