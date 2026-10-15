import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class PRDBrowsingTests: XCTestCase {
    private var items: [PRDAttachment] { [
        .init(id: "feishu", title: "中文需求", sourceURL: "https://team.feishu.cn/docx/example", sectionID: "section-1", createdAt: Date(timeIntervalSince1970: 1)),
        .init(id: "lark", title: "Global PRD", sourceURL: "https://team.larksuite.com/wiki/example", pdfFilename: "global.pdf", createdAt: Date(timeIntervalSince1970: 2)),
        .init(id: "web", title: "Reference", sourceURL: "https://example.test/docs", sectionID: "section-2", createdAt: Date(timeIntervalSince1970: 3)),
        .init(id: "file", title: "Local notes", localFilename: "notes.txt", sectionID: "section-1", createdAt: Date(timeIntervalSince1970: 4)),
        .init(id: "removed", title: "Removed", sourceURL: "https://team.feishu.cn/docx/removed", removedAt: Date())
    ] }
    private var requirements: [RequirementRecord] { [
        .init(id: "req1", title: "Existing", sourcePRDID: "feishu"),
        .init(id: "removedreq", title: "Removed", sourcePRDID: "file", removedAt: Date())
    ] }

    func testSourceAndPDFComposition() {
        XCTAssertEqual(PRDBrowser.filter(items, requirements: requirements, source: .lark, pdf: .attached).map(\.id), ["lark"])
        XCTAssertEqual(PRDBrowser.filter(items, requirements: requirements, source: .feishu, pdf: .missing).map(\.id), ["feishu"])
        XCTAssertEqual(PRDBrowser.filter(items, requirements: requirements, source: .otherLink).map(\.id), ["web"])
        XCTAssertEqual(PRDBrowser.filter(items, requirements: requirements, source: .localFile).map(\.id), ["file"])
    }

    func testBindingAndRequirementsExcludeRemovedRecords() {
        XCTAssertEqual(PRDBrowser.filter(items, requirements: requirements, binding: .project).map(\.id), ["lark"])
        XCTAssertEqual(PRDBrowser.filter(items, requirements: requirements, binding: .section, requirement: .created).map(\.id), ["feishu"])
        XCTAssertEqual(PRDBrowser.filter(items, requirements: requirements, requirement: .missing, sectionID: "section-1").map(\.id), ["file"])
    }

    func testSearchMatchesNameOrURLAndSortIsStable() {
        XCTAssertEqual(PRDBrowser.filter(items, requirements: [], query: "  GLOBAL ").map(\.id), ["lark"])
        XCTAssertEqual(PRDBrowser.filter(items, requirements: [], query: "example.test").map(\.id), ["web"])
        XCTAssertEqual(PRDBrowser.filter(items, requirements: [], sort: .oldest).map(\.id), ["feishu", "lark", "web", "file"])
        let tied = [PRDAttachment(id: "b", title: "Same", createdAt: Date(timeIntervalSince1970: 1)), PRDAttachment(id: "a", title: "Same", createdAt: Date(timeIntervalSince1970: 1))]
        XCTAssertEqual(PRDBrowser.filter(tied, requirements: [], sort: .name).map(\.id), ["a", "b"])
    }

    func testNoResultDoesNotBroadenScope() {
        let originals = items
        XCTAssertEqual(PRDBrowser.filter(originals, requirements: requirements, source: .lark, sectionID: "section-1"), [])
    }
}
