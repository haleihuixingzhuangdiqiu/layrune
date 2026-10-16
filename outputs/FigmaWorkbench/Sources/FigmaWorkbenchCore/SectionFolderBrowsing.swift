import Foundation

/// Local folder membership is explicit, while browsing containment also follows
/// source-section ancestry. Inherited containment never changes stored members,
/// PRD associations, requirements, or development progress.
public enum SectionFolderBrowsing {
    /// Maps loaded sections to their nearest explicitly filed self or ancestor.
    /// Parent links may refer to unloaded sections; those links remain useful.
    /// Damaged ancestry cycles terminate, and removed folders never own sections.
    public static func ownership(folders: [SectionFolder], parentByID: [String: String],
                                 moduleIDs: Set<String>) -> [String: String] {
        var explicit: [String: String] = [:]
        for folder in folders where folder.removedAt == nil {
            for id in folder.sectionIDs where explicit[id] == nil { explicit[id] = folder.id }
        }

        var owners = explicit
        var resolved = Set(explicit.keys)
        for start in moduleIDs where !resolved.contains(start) {
            var path: [String] = [], visited: Set<String> = []
            var current: String? = start
            var owner: String?
            while let id = current {
                if resolved.contains(id) { owner = owners[id]; break }
                guard visited.insert(id).inserted else { break }
                path.append(id)
                current = parentByID[id]
            }
            for id in path {
                resolved.insert(id)
                if let owner { owners[id] = owner }
            }
        }
        return owners.filter { moduleIDs.contains($0.key) }
    }

    /// Keeps candidate ordering and removes duplicates defensively. Inherited
    /// descendants of filed parents cannot leak into the unfiled list.
    public static func unfiledIDs(_ ids: [String], ownership: [String: String]) -> [String] {
        unique(ids).filter { ownership[$0] == nil }
    }

    /// Default folder browsing shows its explicit members. A focused search or
    /// filter can include their descendants, but never descendants filed elsewhere.
    public static func members(_ ids: [String], folder: SectionFolder,
                               ownership: [String: String], includeDescendants: Bool) -> [String] {
        guard folder.removedAt == nil else { return [] }
        let direct = Set(folder.sectionIDs)
        return unique(ids).filter {
            ownership[$0] == folder.id && (includeDescendants || direct.contains($0))
        }
    }

    /// `matchingSectionIDs` must already satisfy the caller's search, status,
    /// source visibility, local hidden state, PRD, and other criteria. Folding
    /// these matches into cards must not broaden the original filter.
    public static func overview(folders: [SectionFolder], matchingSectionIDs: [String],
                                ownership: [String: String], hasActiveCriteria: Bool) -> SectionFolderOverview {
        let active = folders.filter { $0.removedAt == nil }
        let activeIDs = Set(active.map(\.id))
        let matches = unique(matchingSectionIDs)
        var counts: [String: Int] = [:]
        for id in matches {
            if let owner = ownership[id], activeIDs.contains(owner) { counts[owner, default: 0] += 1 }
        }
        return SectionFolderOverview(
            folders: active.filter { !hasActiveCriteria || counts[$0.id, default: 0] > 0 },
            unfiledIDs: unfiledIDs(matches, ownership: ownership), matchCounts: counts)
    }

    private static func unique(_ ids: [String]) -> [String] {
        var seen: Set<String> = []
        return ids.filter { seen.insert($0).inserted }
    }
}

public struct SectionFolderOverview: Sendable {
    public let folders: [SectionFolder]
    public let unfiledIDs: [String]
    public let matchCounts: [String: Int]
    /// An overview containing only folder cards is not an empty design library.
    public var hasContent: Bool { !folders.isEmpty || !unfiledIDs.isEmpty }
}
