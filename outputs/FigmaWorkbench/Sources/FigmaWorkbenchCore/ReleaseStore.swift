import Foundation

public struct ReleaseRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var detail: String
    public var createdAt: Date
    public var updatedAt: Date
    public var archivedAt: Date?

    public init(id: String = UUID().uuidString.lowercased(), title: String, detail: String = "",
                createdAt: Date = Date(), updatedAt: Date? = nil, archivedAt: Date? = nil) {
        self.id = id; self.title = title; self.detail = detail
        self.createdAt = createdAt; self.updatedAt = updatedAt ?? createdAt; self.archivedAt = archivedAt
    }
}

/// Versions and their requirement memberships share one atomic index and one transaction lock.
/// Archiving a version never deletes its requirements or changes their independent statuses.
public final class ReleaseStore {
    private let store: RequirementStore
    public init(directory: URL) { store = RequirementStore(directory: directory) }

    public func list(includeArchived: Bool = false) throws -> [ReleaseRecord] {
        try store.listVersions(includeArchived: includeArchived)
    }

    @discardableResult
    public func create(title: String, detail: String = "") throws -> ReleaseRecord {
        try store.createVersion(title: title, detail: detail)
    }

    @discardableResult
    public func rename(id: String, title: String, detail: String? = nil) throws -> ReleaseRecord {
        try store.renameVersion(id: id, title: title, detail: detail)
    }

    @discardableResult
    public func archive(id: String) throws -> ReleaseRecord { try store.setVersionArchived(id: id, archived: true) }

    @discardableResult
    public func restore(id: String) throws -> ReleaseRecord { try store.setVersionArchived(id: id, archived: false) }
}
