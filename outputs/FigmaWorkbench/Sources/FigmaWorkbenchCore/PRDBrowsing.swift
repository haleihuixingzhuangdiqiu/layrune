import Foundation

public enum PRDSourceFilter: String, CaseIterable, Identifiable, Sendable {
    case all, feishu, lark, otherLink, localFile
    public var id: String { rawValue }
    public var title: String { switch self { case .all: L10n.tr("全部来源", "All sources"); case .feishu: L10n.tr("飞书链接", "Feishu links"); case .lark: L10n.tr("Lark 链接", "Lark links"); case .otherLink: L10n.tr("其他链接", "Other links"); case .localFile: L10n.tr("本地文件", "Local files") } }
}
public enum PRDPDFFilter: String, CaseIterable, Identifiable, Sendable {
    case all, attached, missing
    public var id: String { rawValue }
    public var title: String { switch self { case .all: L10n.tr("全部 PDF 状态", "All PDF states"); case .attached: L10n.tr("已有 PDF", "PDF attached"); case .missing: L10n.tr("缺少 PDF", "Missing PDF") } }
}
public enum PRDBindingFilter: String, CaseIterable, Identifiable, Sendable {
    case all, project, section
    public var id: String { rawValue }
    public var title: String { switch self { case .all: L10n.tr("全部关联范围", "All scopes"); case .project: L10n.tr("项目通用", "Project-wide"); case .section: L10n.tr("已关联分区", "Linked section") } }
}
public enum PRDRequirementFilter: String, CaseIterable, Identifiable, Sendable {
    case all, created, missing
    public var id: String { rawValue }
    public var title: String { switch self { case .all: L10n.tr("全部需求状态", "All requirement states"); case .created: L10n.tr("已生成需求", "Requirement created"); case .missing: L10n.tr("未生成需求", "No requirement") } }
}
public enum PRDSort: String, CaseIterable, Identifiable, Sendable {
    case newest, oldest, name
    public var id: String { rawValue }
    public var title: String { switch self { case .newest: L10n.tr("最新添加", "Newest first"); case .oldest: L10n.tr("最早添加", "Oldest first"); case .name: L10n.tr("名称", "Name") } }
}

public enum PRDBrowser {
    public static func filter(_ items: [PRDAttachment], requirements: [RequirementRecord], query: String = "",
                              source: PRDSourceFilter = .all, pdf: PRDPDFFilter = .all,
                              binding: PRDBindingFilter = .all, requirement: PRDRequirementFilter = .all,
                              sectionID: String? = nil, sort: PRDSort = .newest) -> [PRDAttachment] {
        let linked = Set(requirements.filter { $0.removedAt == nil }.flatMap(\.sourcePRDIDs))
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.filter { item in
            guard item.removedAt == nil else { return false }
            if !search.isEmpty && !(item.title + " " + (item.sourceURL ?? "")).localizedCaseInsensitiveContains(search) { return false }
            let brand = item.sourceURL.flatMap(URL.init(string:)).flatMap { DocumentServiceBrand.detect(url: $0) }
            switch source {
            case .all: break
            case .feishu: if brand != .feishu { return false }
            case .lark: if brand != .lark { return false }
            case .otherLink: if item.sourceURL == nil || brand != nil { return false }
            case .localFile: if item.localFilename == nil { return false }
            }
            if pdf == .attached && item.pdfFilename == nil || pdf == .missing && item.pdfFilename != nil { return false }
            if binding == .project && !item.isProjectWide || binding == .section && item.isProjectWide { return false }
            if requirement == .created && !linked.contains(item.id) || requirement == .missing && linked.contains(item.id) { return false }
            if let sectionID, !item.sectionIDs.contains(sectionID) { return false }
            return true
        }.sorted { a, b in
            if sort == .name {
                let result = a.title.localizedStandardCompare(b.title)
                if result != .orderedSame { return result == .orderedAscending }
            } else if a.createdAt != b.createdAt { return sort == .newest ? a.createdAt > b.createdAt : a.createdAt < b.createdAt }
            return a.id < b.id
        }
    }
}
