import Foundation

/// A shallow official REST directory. Roots are immediate CANVAS children, of any source type.
/// This contains no request URL, credential, signed image URL, or full manifest body.
public struct FileFocusOutline: Codable, Equatable, Sendable {
    public let fileKey: String
    public let name: String
    public let version: String
    public let pages: [Page]

    public struct Page: Codable, Identifiable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let roots: [Root]
        public init(id: String, name: String, roots: [Root]) { self.id = id; self.name = name; self.roots = roots }
    }
    public struct Root: Codable, Identifiable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let type: String
        public init(id: String, name: String, type: String) { self.id = id; self.name = name; self.type = type }
    }
    public init(fileKey: String, name: String, version: String, pages: [Page]) {
        self.fileKey = fileKey; self.name = name; self.version = version; self.pages = pages
    }

    /// Whole-page choices include every direct root. A single-root choice tracks only that
    /// root's identity/name/type and its parent page, not unrelated siblings or pages.
    public func hasSameDirectory(as other: FileFocusOutline, scope: FileFocusScope = .all) -> Bool {
        guard fileKey == other.fileKey else { return false }
        if scope.isAll { return pages == other.pages }
        guard let current = selectedDirectory(scope), let previous = other.selectedDirectory(scope) else { return false }
        return current == previous
    }

    private struct RootLocation: Equatable {
        let pageID: String
        let pageName: String
        let root: Root
    }
    private struct SelectedDirectory: Equatable {
        var pages: [String: Page] = [:]
        var roots: [String: RootLocation] = [:]
    }
    private func selectedDirectory(_ scope: FileFocusScope) -> SelectedDirectory? {
        var result = SelectedDirectory()
        for page in pages {
            if scope.selectedPageIDs.contains(page.id) {
                guard result.pages.updateValue(page, forKey: page.id) == nil else { return nil }
            }
            for root in page.roots where scope.selectedRootIDs.contains(root.id) {
                let location = RootLocation(pageID: page.id, pageName: page.name, root: root)
                guard result.roots.updateValue(location, forKey: root.id) == nil else { return nil }
            }
        }
        guard result.pages.count == scope.selectedPageIDs.count,
              result.roots.count == scope.selectedRootIDs.count else { return nil }
        return result
    }

    static func parse(_ data: Data, fileKey: String) throws -> FileFocusOutline {
        try Task.checkCancellation()
        guard let file = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = file["version"] as? String, !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let document = file["document"] as? [String: Any], document["type"] as? String == "DOCUMENT",
              let documentID = document["id"] as? String, !documentID.isEmpty,
              let pages = document["children"] as? [[String: Any]] else { throw FigmaFileLoadError.incompleteManifest }
        var seen: Set<String> = [documentID]
        var result: [Page] = []
        for page in pages {
            try Task.checkCancellation()
            guard page["type"] as? String == "CANVAS", let id = page["id"] as? String,
                  !id.isEmpty, seen.insert(id).inserted,
                  let roots = page["children"] as? [[String: Any]] else { throw FigmaFileLoadError.incompleteManifest }
            var children: [Root] = []
            for root in roots {
                try Task.checkCancellation()
                guard let rootID = root["id"] as? String, !rootID.isEmpty, seen.insert(rootID).inserted,
                      let type = root["type"] as? String, !type.isEmpty,
                      !["DOCUMENT", "CANVAS"].contains(type.uppercased()) else { throw FigmaFileLoadError.incompleteManifest }
                children.append(Root(id: rootID, name: root["name"] as? String ?? "未命名来源", type: type.uppercased()))
            }
            result.append(Page(id: id, name: page["name"] as? String ?? "未命名页面", roots: children))
        }
        return FileFocusOutline(fileKey: fileKey, name: file["name"] as? String ?? fileKey, version: version, pages: result)
    }
}
