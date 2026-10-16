import Foundation

/// Local organization only. Folder status is independent from its member sections,
/// Figma nodes, requirement progress, and document links.
public struct SectionFolder: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var sectionIDs: [String]
    public var createdAt: Date
    public var updatedAt: Date
    public var removedAt: Date?
    public var status: WorkStatus

    public init(id: String = UUID().uuidString.lowercased(), title: String, sectionIDs: [String] = [],
                createdAt: Date = Date(), updatedAt: Date? = nil, removedAt: Date? = nil,
                status: WorkStatus = .notStarted) {
        self.id = id; self.title = title; self.sectionIDs = sectionIDs
        self.createdAt = createdAt; self.updatedAt = updatedAt ?? createdAt; self.removedAt = removedAt
        self.status = status
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, sectionIDs, createdAt, updatedAt, removedAt, status
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        title = try values.decode(String.self, forKey: .title)
        sectionIDs = try values.decode([String].self, forKey: .sectionIDs)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        updatedAt = try values.decode(Date.self, forKey: .updatedAt)
        removedAt = try values.decodeIfPresent(Date.self, forKey: .removedAt)
        // Only an absent field is legacy. Present null, unknown enum values, or
        // wrong types are damaged data and must not be silently overwritten.
        if values.contains(.status) { status = try values.decode(WorkStatus.self, forKey: .status) }
        else { status = .notStarted }
    }
}

public enum SectionFolderStoreError: LocalizedError, Equatable {
    case invalidTitle, duplicateTitle, invalidSection, missingFolder, damagedIndex, unsafePath, staleUndo
    public var errorDescription: String? {
        switch self {
        case .invalidTitle: return L10n.tr("文件夹名称不能为空，最多 200 个字符，且不能包含控制字符。", "Enter a folder name of 1–200 characters without control characters.")
        case .duplicateTitle: return L10n.tr("当前项目已有同名文件夹，请使用其他名称。", "This project already has a folder with that name.")
        case .invalidSection: return L10n.tr("分区标识无效，请刷新后重试。", "A section identifier is invalid. Refresh and retry.")
        case .missingFolder: return L10n.tr("文件夹已解散或不在当前项目中。", "This folder was dissolved or is not in this project.")
        case .damagedIndex: return L10n.tr("文件夹索引损坏，原文件已保留，请从项目备份恢复。", "The folder index is damaged. Original files are preserved; restore a project backup.")
        case .unsafePath: return L10n.tr("文件夹资料路径异常或包含符号链接，已停止操作。", "The folder metadata path is unsafe or contains symbolic links. The operation stopped.")
        case .staleUndo: return L10n.tr("这些文件夹已发生后续更改，无法安全撤销。现有资料已保留。", "These folders changed after this operation. Undo was stopped to preserve current data.")
        }
    }
}

/// An in-memory, project-bound delta. It cannot replace a saved folder snapshot.
public struct SectionFolderBatchUndo: Sendable {
    fileprivate struct StatusChange: Sendable {
        let id: String
        let before: WorkStatus
        let after: WorkStatus
        let revision: UUID
    }
    fileprivate struct OrderChange: Sendable {
        let movedIDs: Set<String>
        let before: [String]
        let after: [String]
        let revision: UUID
    }
    fileprivate let projectPath: String
    fileprivate let statuses: [StatusChange]
    fileprivate let order: OrderChange?
}

public struct SectionFolderBatchResult: Sendable {
    /// All active folders in persisted order, including folders outside a UI filter.
    public let folders: [SectionFolder]
    /// Nil when the operation did not change any field or position.
    public let undo: SectionFolderBatchUndo?
}

/// Transactions write one index atomically. Unknown/unloaded section IDs are retained verbatim.
public final class SectionFolderStore {
    public let directory: URL
    private let fm = FileManager.default
    private static let lock = NSRecursiveLock()
    // Protected by lock. Undo tokens live in this process, so revisions need not
    // change the on-disk format. Field revisions catch same-process ABA edits
    // without rejecting unrelated later title or membership changes.
    private static var statusRevisions: [String: [String: UUID]] = [:]
    private static var orderRevisions: [String: UUID] = [:]
    private var projectPath: String { directory.resolvingSymlinksInPath().path }
    private var organization: URL { directory.appendingPathComponent("organization", isDirectory: true) }
    private var index: URL { organization.appendingPathComponent("folders.json") }

    public init(directory: URL) { self.directory = directory.standardizedFileURL }

    public func list(includeRemoved: Bool = false) throws -> [SectionFolder] {
        try synchronized {
            try prepare(create: false)
            return try readItems().filter { includeRemoved || $0.removedAt == nil }
        }
    }

    @discardableResult
    public func create(title: String, sectionIDs: [String] = []) throws -> SectionFolder {
        try synchronized {
            let title = try validTitle(title), ids = try validSections(sectionIDs)
            try prepare(create: false)
            var items = try readItems()
            try ensureUniqueTitle(title, in: items)
            let now = currentDate()
            let folder = SectionFolder(title: title, sectionIDs: ids, createdAt: now)
            let moving = Set(ids)
            for position in items.indices where items[position].removedAt == nil {
                let kept = items[position].sectionIDs.filter { !moving.contains($0) }
                if kept != items[position].sectionIDs {
                    items[position].sectionIDs = kept
                    items[position].updatedAt = max(now, items[position].updatedAt)
                }
            }
            items.append(folder)
            try save(items)
            return folder
        }
    }

    @discardableResult
    public func rename(id: String, title: String) throws -> SectionFolder {
        try synchronized {
            let title = try validTitle(title)
            try prepare(create: false)
            var items = try readItems()
            guard let position = items.firstIndex(where: { $0.id == id && $0.removedAt == nil }) else {
                throw SectionFolderStoreError.missingFolder
            }
            try ensureUniqueTitle(title, in: items, excluding: id)
            if items[position].title != title {
                items[position].title = title; items[position].updatedAt = max(currentDate(), items[position].updatedAt)
                try save(items)
            }
            return items[position]
        }
    }

    /// Changes only this folder's independent progress. Member section and
    /// requirement statuses are intentionally outside this index transaction.
    @discardableResult
    public func setStatus(id: String, status: WorkStatus) throws -> SectionFolder {
        try synchronized {
            try prepare(create: false)
            var items = try readItems()
            guard let position = items.firstIndex(where: { $0.id == id && $0.removedAt == nil }) else {
                throw SectionFolderStoreError.missingFolder
            }
            if items[position].status != status {
                items[position].status = status
                items[position].updatedAt = max(currentDate(), items[position].updatedAt)
                try save(items)
                Self.statusRevisions[projectPath, default: [:]][id] = UUID()
            }
            return items[position]
        }
    }

    /// Validates the entire selection before writing. Only changed statuses are
    /// included in undo; unchanged selected folders are not owned by this edit.
    @discardableResult
    public func setStatus(ids: [String], status: WorkStatus) throws -> SectionFolderBatchResult {
        try synchronized {
            try prepare(create: false)
            var items = try readItems()
            let selected = try activeSelection(ids, in: items)
            var changes: [SectionFolderBatchUndo.StatusChange] = []
            let now = currentDate()
            for position in items.indices where selected.contains(items[position].id) && items[position].status != status {
                changes.append(.init(id: items[position].id, before: items[position].status, after: status, revision: UUID()))
                items[position].status = status
                items[position].updatedAt = max(now, items[position].updatedAt)
            }
            guard !changes.isEmpty else { return batchResult(items) }
            try save(items)
            let scope = projectPath
            for change in changes { Self.statusRevisions[scope, default: [:]][change.id] = change.revision }
            let undo = SectionFolderBatchUndo(projectPath: scope, statuses: changes, order: nil)
            return batchResult(items, undo: undo)
        }
    }

    /// Moves the selected active folders as a stable block in their saved order.
    /// Unselected and dissolved records retain their relative order and fields.
    /// A nil anchor moves to the end; dropping onto the selected block is a no-op.
    @discardableResult
    public func reorder(ids: [String], beforeID: String?) throws -> SectionFolderBatchResult {
        try synchronized {
            try prepare(create: false)
            let items = try readItems()
            let selected = try activeSelection(ids, in: items)
            if let beforeID { _ = try activeSelection([beforeID], in: items) }
            guard !selected.isEmpty, beforeID.map({ !selected.contains($0) }) ?? true else {
                return batchResult(items)
            }
            let moving = items.filter { selected.contains($0.id) }
            var reordered = items.filter { !selected.contains($0.id) }
            let destination = beforeID.flatMap { anchor in reordered.firstIndex { $0.id == anchor } } ?? reordered.endIndex
            reordered.insert(contentsOf: moving, at: destination)
            let before = items.map(\.id), after = reordered.map(\.id)
            guard before != after else { return batchResult(items) }
            try save(reordered)
            let revision = UUID(), scope = projectPath
            Self.orderRevisions[scope] = revision
            let undo = SectionFolderBatchUndo(projectPath: scope, statuses: [],
                order: .init(movedIDs: selected, before: before, after: after, revision: revision))
            return batchResult(reordered, undo: undo)
        }
    }

    /// Restores only this operation's status fields or sequence. Later unrelated
    /// metadata survives; project mismatch, removed targets, or conflicting
    /// edits reject the entire undo before any write.
    @discardableResult
    public func undo(_ token: SectionFolderBatchUndo) throws -> [SectionFolder] {
        try synchronized {
            try prepare(create: false)
            let scope = projectPath
            guard token.projectPath == scope else { throw SectionFolderStoreError.staleUndo }
            var items = try readItems()
            let positions = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($0.element.id, $0.offset) })
            for change in token.statuses {
                guard let position = positions[change.id], items[position].removedAt == nil,
                      items[position].status == change.after,
                      Self.statusRevisions[scope]?[change.id] == change.revision else {
                    throw SectionFolderStoreError.staleUndo
                }
            }
            if let order = token.order {
                guard items.map(\.id) == order.after,
                      Self.orderRevisions[scope] == order.revision,
                      order.movedIDs.allSatisfy({ id in positions[id].map { items[$0].removedAt == nil } ?? false }) else {
                    throw SectionFolderStoreError.staleUndo
                }
            }
            let now = currentDate()
            for change in token.statuses {
                guard let position = positions[change.id] else { throw SectionFolderStoreError.staleUndo }
                items[position].status = change.before
                items[position].updatedAt = max(now, items[position].updatedAt)
            }
            if let order = token.order {
                let latest = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
                items = try order.before.map { id in
                    guard let item = latest[id] else { throw SectionFolderStoreError.staleUndo }
                    return item
                }
            }
            try save(items)
            for change in token.statuses { Self.statusRevisions[scope, default: [:]][change.id] = UUID() }
            if token.order != nil { Self.orderRevisions[scope] = UUID() }
            return items.filter { $0.removedAt == nil }
        }
    }

    private func activeSelection(_ ids: [String], in items: [SectionFolder]) throws -> Set<String> {
        let selected = Set(ids)
        let active = Set(items.lazy.filter { $0.removedAt == nil }.map(\.id))
        guard selected.isSubset(of: active) else { throw SectionFolderStoreError.missingFolder }
        return selected
    }

    private func batchResult(_ items: [SectionFolder], undo: SectionFolderBatchUndo? = nil) -> SectionFolderBatchResult {
        SectionFolderBatchResult(folders: items.filter { $0.removedAt == nil }, undo: undo)
    }

    /// Returns all active folders. Existing target members stay first; new members follow input order.
    @discardableResult
    public func assign(sectionIDs: [String], to folderID: String?) throws -> [SectionFolder] {
        try synchronized {
            let ids = try validSections(sectionIDs)
            try prepare(create: false)
            var items = try readItems()
            if let folderID, !items.contains(where: { $0.id == folderID && $0.removedAt == nil }) {
                throw SectionFolderStoreError.missingFolder
            }
            let moving = Set(ids), now = currentDate()
            var changed = false
            for position in items.indices where items[position].removedAt == nil {
                let updated: [String]
                if items[position].id == folderID {
                    let existing = Set(items[position].sectionIDs)
                    updated = items[position].sectionIDs + ids.filter { !existing.contains($0) }
                } else { updated = items[position].sectionIDs.filter { !moving.contains($0) } }
                if updated != items[position].sectionIDs {
                    items[position].sectionIDs = updated
                    items[position].updatedAt = max(now, items[position].updatedAt); changed = true
                }
            }
            if changed { try save(items) }
            return items.filter { $0.removedAt == nil }
        }
    }

    /// Replaces the target's complete membership snapshot in one transaction.
    /// Callers must include unloaded members they intend to retain; this store never prunes by cache state.
    @discardableResult
    public func setMembers(id: String, sectionIDs: [String]) throws -> [SectionFolder] {
        try synchronized {
            let ids = try validSections(sectionIDs)
            try prepare(create: false)
            var items = try readItems()
            guard items.contains(where: { $0.id == id && $0.removedAt == nil }) else {
                throw SectionFolderStoreError.missingFolder
            }
            let moving = Set(ids), now = currentDate()
            var changed = false
            for position in items.indices where items[position].removedAt == nil {
                let updated = items[position].id == id ? ids : items[position].sectionIDs.filter { !moving.contains($0) }
                if updated != items[position].sectionIDs {
                    items[position].sectionIDs = updated
                    items[position].updatedAt = max(now, items[position].updatedAt); changed = true
                }
            }
            if changed { try save(items) }
            return items.filter { $0.removedAt == nil }
        }
    }

    /// Dissolves membership without removing designs, progress, PRDs or requirements.
    public func remove(id: String) throws {
        try synchronized {
            try prepare(create: false)
            var items = try readItems()
            guard let position = items.firstIndex(where: { $0.id == id && $0.removedAt == nil }) else {
                throw SectionFolderStoreError.missingFolder
            }
            let now = max(currentDate(), items[position].updatedAt)
            items[position].removedAt = now; items[position].updatedAt = now
            try save(items)
        }
    }

    private func readItems() throws -> [SectionFolder] {
        guard try fileType(index) != nil else { return [] }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        guard let items = try? decoder.decode([SectionFolder].self, from: Data(contentsOf: index)) else {
            throw SectionFolderStoreError.damagedIndex
        }
        try validateItems(items)
        return items
    }

    private func validateItems(_ items: [SectionFolder]) throws {
        var ids = Set<String>(), memberships = Set<String>(), titles = Set<String>()
        for item in items {
            guard UUID(uuidString: item.id) != nil, ids.insert(item.id.lowercased()).inserted,
                  let title = try? validTitle(item.title), title == item.title,
                  let sections = try? validSections(item.sectionIDs), sections == item.sectionIDs,
                  item.updatedAt >= item.createdAt,
                  item.removedAt.map({ $0 >= item.createdAt && $0 <= item.updatedAt }) ?? true else {
                throw SectionFolderStoreError.damagedIndex
            }
            if item.removedAt == nil {
                guard titles.insert(title.folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))).inserted else {
                    throw SectionFolderStoreError.damagedIndex
                }
                for sectionID in item.sectionIDs where !memberships.insert(sectionID).inserted {
                    throw SectionFolderStoreError.damagedIndex
                }
            }
        }
    }

    private func save(_ items: [SectionFolder]) throws {
        try validateItems(items)
        try prepare(create: true)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(items).write(to: index, options: .atomic)
    }

    private func ensureUniqueTitle(_ title: String, in items: [SectionFolder], excluding id: String? = nil) throws {
        guard !items.contains(where: { $0.removedAt == nil && $0.id != id && $0.title.caseInsensitiveCompare(title) == .orderedSame }) else {
            throw SectionFolderStoreError.duplicateTitle
        }
    }

    private func validTitle(_ value: String) throws -> String {
        let title = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 200, title.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw SectionFolderStoreError.invalidTitle
        }
        return title
    }

    private func validSections(_ values: [String]) throws -> [String] {
        guard values.count <= 10_000 else { throw SectionFolderStoreError.invalidSection }
        var seen = Set<String>()
        return try values.filter { value in
            guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, value.count <= 500,
                  value.rangeOfCharacter(from: .controlCharacters) == nil else { throw SectionFolderStoreError.invalidSection }
            return seen.insert(value).inserted
        }
    }

    private func currentDate() -> Date { Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)) }

    private func prepare(create: Bool) throws {
        try checkedDirectory(directory, create: false)
        try checkedDirectory(organization, create: create, allowMissing: true)
        if let type = try fileType(index), type != .typeRegular { throw SectionFolderStoreError.unsafePath }
    }

    private func checkedDirectory(_ url: URL, create: Bool, allowMissing: Bool = false) throws {
        try rejectSymlinkComponents(url)
        if let type = try fileType(url) {
            guard type == .typeDirectory else { throw SectionFolderStoreError.unsafePath }
        } else if create { try fm.createDirectory(at: url, withIntermediateDirectories: false) }
        else if !allowMissing { throw SectionFolderStoreError.unsafePath }
    }

    private func fileType(_ url: URL) throws -> FileAttributeType? {
        do { return try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType }
        catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile { return nil }
    }

    private func rejectSymlinkComponents(_ url: URL) throws {
        guard url.isFileURL else { throw SectionFolderStoreError.unsafePath }
        var path = url.standardizedFileURL.path
        for (alias, real) in [("/tmp", "/private/tmp"), ("/var", "/private/var"), ("/etc", "/private/etc")] {
            let target = try? fm.destinationOfSymbolicLink(atPath: alias)
            if (path == alias || path.hasPrefix(alias + "/")), target == real || target == String(real.dropFirst()) {
                path = real + String(path.dropFirst(alias.count)); break
            }
        }
        var current = URL(fileURLWithPath: "/", isDirectory: true)
        for component in URL(fileURLWithPath: path).pathComponents.dropFirst() {
            current.appendPathComponent(component)
            if try fileType(current) == .typeSymbolicLink { throw SectionFolderStoreError.unsafePath }
        }
    }

    private func synchronized<T>(_ operation: () throws -> T) rethrows -> T {
        Self.lock.lock(); defer { Self.lock.unlock() }
        return try operation()
    }
}
