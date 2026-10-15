import Foundation
import Darwin

public struct WorkspaceProject: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var createdAt: Date
    public init(id: String = UUID().uuidString.lowercased(), name: String, createdAt: Date = Date()) {
        self.id = id; self.name = name; self.createdAt = createdAt
    }
}

public struct ProjectCatalog: Codable, Equatable, Sendable {
    public var projects: [WorkspaceProject]
    public var selectedProjectID: String
    public init(projects: [WorkspaceProject], selectedProjectID: String) {
        self.projects = projects; self.selectedProjectID = selectedProjectID
    }
}

public enum PreviewCacheAge: String, CaseIterable, Identifiable, Codable, Sendable {
    case all, olderThan7Days, olderThan30Days, olderThan90Days
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .all: return L10n.tr("全部预览缓存", "All preview cache")
        case .olderThan7Days: return L10n.tr("超过 7 天", "Older than 7 days")
        case .olderThan30Days: return L10n.tr("超过 30 天", "Older than 30 days")
        case .olderThan90Days: return L10n.tr("超过 90 天", "Older than 90 days")
        }
    }

    /// Fixed elapsed days, independent of daylight-saving or the user's calendar.
    public func cutoff(now: Date = Date()) -> Date? {
        let days: Int
        switch self {
        case .all: return nil
        case .olderThan7Days: days = 7
        case .olderThan30Days: days = 30
        case .olderThan90Days: days = 90
        }
        return now.addingTimeInterval(-Double(days) * 24 * 60 * 60)
    }

    /// Unknown modification dates never qualify for an age-based cleanup.
    func includes(modificationDate: Date?, now: Date) -> Bool {
        guard let cutoff = cutoff(now: now) else { return true }
        guard let modificationDate, modificationDate.timeIntervalSince1970.isFinite,
              cutoff.timeIntervalSince1970.isFinite else { return false }
        return modificationDate < cutoff
    }
}

public struct PreviewCacheSummary: Codable, Equatable, Sendable {
    public var count: Int
    public var bytes: Int64
    public init(count: Int = 0, bytes: Int64 = 0) { self.count = count; self.bytes = bytes }
}

public enum ProjectStoreError: LocalizedError, Equatable, Sendable {
    case invalidName
    case duplicateName(String)
    case invalidProjectID
    case unknownProject
    case cannotRemoveLastProject
    case damagedCatalog
    case missingProjectData
    case unsafePath
    case failedRollback(String)

    public var errorDescription: String? {
        switch self {
        case .invalidName: return L10n.tr("项目名称不能为空，最多 60 个字符，且不能包含换行或控制字符。", "Enter a project name of up to 60 characters without line breaks or control characters.")
        case .duplicateName(let name): return L10n.tr("已存在名为「\(name)」的项目，请使用其他名称。", "A project named “\(name)” already exists. Choose another name.")
        case .invalidProjectID: return L10n.tr("项目标识无效；没有读取或修改任何项目数据。", "The project ID is invalid. No project data was read or changed.")
        case .unknownProject: return L10n.tr("项目不在当前项目列表中，不能访问此目录。", "This project is not in the current catalog. Its directory cannot be accessed.")
        case .cannotRemoveLastProject: return L10n.tr("至少需要保留一个项目。可以重置当前项目，或先新建项目。", "Keep at least one project. You can reset the current project or create another first.")
        case .damagedCatalog: return L10n.tr("项目索引缺失、损坏或内容不一致，已保留原文件；请先恢复项目索引备份。", "The project catalog is missing, damaged or inconsistent. The original is preserved; restore a catalog backup first.")
        case .missingProjectData: return L10n.tr("项目数据目录缺失，已停止操作，避免用空目录覆盖原有项目。", "The project data directory is missing. The operation stopped to avoid replacing the existing project with an empty directory.")
        case .unsafePath: return L10n.tr("项目路径包含符号链接或不是预期目录，已停止操作以保护原数据。", "The project path contains a symbolic link or is not the expected directory. The operation stopped to protect existing data.")
        case .failedRollback(let path): return L10n.tr("操作未完成，部分目录无法自动复位。原数据仍保留在备份：\(path)", "The operation did not finish and some directories could not be restored automatically. Original data remains in the backup: \(path)")
        }
    }
}

/// Local project index and reversible data management. Authentication stays in the app's Keychain.
public final class ProjectStore {
    public let root: URL
    private let requestedRoot: URL
    private let fm: FileManager
    private let lock = NSRecursiveLock()
    private var indexURL: URL { root.appendingPathComponent("projects.json") }
    private var projectsURL: URL { root.appendingPathComponent("projects", isDirectory: true) }
    private var backupsURL: URL { root.appendingPathComponent("backups", isDirectory: true) }
    private let legacyNames = ["workspace.json", "settings.json", "previews", "AIExports", "sources", "workspace-v1-backups", "FigmaDownloads", "requirements", "organization"]

    public init(root: URL) {
        self.requestedRoot = root.standardizedFileURL
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
        self.fm = .default
    }

    public func bootstrap() throws -> ProjectCatalog {
        try synchronized {
            try ensureDirectory(root, create: true)
            if try fileType(indexURL) != nil { return try loadCatalog() }
            try ensureDirectory(projectsURL, create: true)
            try ensureDirectory(backupsURL, create: true)
            let existing = try fm.contentsOfDirectory(at: projectsURL, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent != ".DS_Store" }
            // An absent index with existing project data is a recovery situation, not a new empty install.
            guard existing.isEmpty else { throw ProjectStoreError.damagedCatalog }
            let project = newProject(name: L10n.tr("我的项目", "My project"))
            let destination = projectURL(project.id)
            let catalog = ProjectCatalog(projects: [project], selectedProjectID: project.id)
            let legacy = try legacyNames.compactMap { name -> URL? in
                let url = root.appendingPathComponent(name)
                guard let type = try fileType(url) else { return nil }
                guard type == .typeRegular || type == .typeDirectory else { throw ProjectStoreError.unsafePath }
                return url
            }
            var migrationBackup: URL?
            do {
                try fm.createDirectory(at: destination, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                if !legacy.isEmpty {
                    let backup = try makeBackup(project: project, reason: L10n.tr("首次迁移旧工作台（legacy）。root 下旧文件保留原样；data 中另存迁移前副本。", "Initial legacy workspace migration. Existing files under root are unchanged; data contains a separate pre-migration copy."))
                    migrationBackup = backup
                    let backupData = backup.appendingPathComponent("data", isDirectory: true)
                    try fm.createDirectory(at: backupData, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                    for item in legacy {
                        let copy = backupData.appendingPathComponent(item.lastPathComponent)
                        try fm.copyItem(at: item, to: copy)
                        try fm.copyItem(at: copy, to: destination.appendingPathComponent(item.lastPathComponent))
                    }
                }
                // The index appears only after the destination and the legacy backup are complete.
                try saveCatalog(catalog)
                return catalog
            } catch {
                // These directories are newly created, unpublished copies; every legacy original is untouched.
                try? fm.removeItem(at: destination)
                if let migrationBackup { try? fm.removeItem(at: migrationBackup) }
                throw error
            }
        }
    }

    public func directory(for id: String) throws -> URL {
        try synchronized {
            try validateID(id)
            let catalog = try loadCatalog()
            _ = try project(id: id, in: catalog)
            let url = projectURL(id)
            try ensureDirectory(url, create: false)
            return url
        }
    }

    public func create(name: String) throws -> ProjectCatalog {
        try synchronized {
            var catalog = try loadCatalog()
            let validName = try validatedName(name, in: catalog)
            let project = newProject(name: validName)
            let destination = projectURL(project.id)
            try fm.createDirectory(at: destination, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            catalog.projects.append(project)
            catalog.selectedProjectID = project.id
            do { try saveCatalog(catalog); return catalog }
            catch {
                // No caller has received this unpublished project directory yet.
                try? fm.removeItem(at: destination)
                throw error
            }
        }
    }

    public func rename(id: String, name: String) throws -> ProjectCatalog {
        try synchronized {
            try validateID(id)
            var catalog = try loadCatalog()
            _ = try project(id: id, in: catalog)
            let name = try validatedName(name, in: catalog, excluding: id)
            guard let index = catalog.projects.firstIndex(where: { $0.id == id }) else { throw ProjectStoreError.unknownProject }
            catalog.projects[index].name = name
            try saveCatalog(catalog)
            return catalog
        }
    }

    public func select(id: String) throws -> ProjectCatalog {
        try synchronized {
            try validateID(id)
            var catalog = try loadCatalog()
            _ = try project(id: id, in: catalog)
            catalog.selectedProjectID = id
            try saveCatalog(catalog)
            return catalog
        }
    }

    /// Moves all data to a reversible backup, recreating only this project's empty directory.
    public func reset(id: String) throws -> URL {
        try synchronized {
            try validateID(id)
            let catalog = try loadCatalog()
            let project = try project(id: id, in: catalog)
            let source = projectURL(id)
            let backup = try makeBackup(project: project, reason: L10n.tr("重置项目。项目身份、名称和选择保持不变；data 中保留重置前全部项目数据。", "Project reset. Identity, name and selection are unchanged; data preserves all project data from before the reset."))
            let data = backup.appendingPathComponent("data", isDirectory: true)
            try moveToBackup(source: source, data: data, backup: backup)
            do {
                try fm.createDirectory(at: source, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                return backup
            } catch {
                try rollback(data: data, original: source, backup: backup)
                throw error
            }
        }
    }

    public func remove(id: String) throws -> (catalog: ProjectCatalog, backupURL: URL) {
        try synchronized {
            try validateID(id)
            var catalog = try loadCatalog()
            let project = try project(id: id, in: catalog)
            guard catalog.projects.count > 1 else { throw ProjectStoreError.cannotRemoveLastProject }
            let source = projectURL(id)
            let backup = try makeBackup(project: project, reason: L10n.tr("移除项目。data 中保留移除前全部数据，project.json 保留原项目身份与名称，便于恢复。", "Project removal. data preserves all prior data and project.json preserves the original identity and name for recovery."))
            let data = backup.appendingPathComponent("data", isDirectory: true)
            try moveToBackup(source: source, data: data, backup: backup)
            catalog.projects.removeAll { $0.id == id }
            if catalog.selectedProjectID == id { catalog.selectedProjectID = catalog.projects[0].id }
            do {
                try saveCatalog(catalog)
                return (catalog, backup)
            } catch {
                try rollback(data: data, original: source, backup: backup)
                throw error
            }
        }
    }

    /// Counts regular cached files matching the same rule used by clearPreviews.
    public func cacheSummary(id: String, age: PreviewCacheAge = .all, now: Date = Date()) throws -> PreviewCacheSummary {
        try synchronized {
            try validateID(id)
            try ensureDirectory(root, create: false)
            let catalog = try loadCatalog()
            _ = try project(id: id, in: catalog)
            let previews = projectURL(id).appendingPathComponent("previews", isDirectory: true)
            guard try fileType(previews) != nil else { return PreviewCacheSummary() }
            let files = try matchingPreviewFiles(in: previews, age: age, now: now)
            let bytes = files.reduce(Int64(0)) { total, file in
                let sum = total.addingReportingOverflow(file.bytes)
                return sum.overflow ? Int64.max : sum.partialValue
            }
            return PreviewCacheSummary(count: files.count, bytes: bytes)
        }
    }

    /// Preview-only cleanup never moves workspace.json, settings.json, exports, or authentication.
    /// Omitting age preserves the existing whole-cache behavior. Age-based cleanup retains
    /// unknown dates and the cutoff itself; only strictly older regular files are moved.
    public func clearPreviews(id: String, age: PreviewCacheAge = .all, now: Date = Date()) throws -> URL? {
        try synchronized {
            try validateID(id)
            try ensureDirectory(root, create: false)
            let catalog = try loadCatalog()
            let project = try project(id: id, in: catalog)
            let previews = projectURL(id).appendingPathComponent("previews", isDirectory: true)
            guard try fileType(previews) != nil else { return nil }
            // Preflight the entire cache before any mutation, including whole-cache cleanup.
            // Never follow symbolic links or interact with sockets, devices, or other special files.
            let files = try matchingPreviewFiles(in: previews, age: age, now: now)
            if age != .all {
                guard !files.isEmpty else { return nil }
                return try clearPreviewFiles(files, in: previews, project: project, age: age, now: now)
            }
            let backup = try makeBackup(project: project, reason: L10n.tr("清理设计预览缓存。仅移出 previews 子目录，设计快照、开发进度、设置与导出文件均未更改。", "Design preview cache cleanup. Only previews were moved out; snapshots, progress, settings and exports are unchanged."))
            let data = backup.appendingPathComponent("data", isDirectory: true)
            do {
                try fm.createDirectory(at: data, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                try fm.moveItem(at: previews, to: data.appendingPathComponent("previews", isDirectory: true))
                return backup
            } catch {
                // A failed move leaves its source in place; never delete a destination containing moved data.
                let moved = data.appendingPathComponent("previews", isDirectory: true)
                if (try? fileType(moved)) != nil {
                    try rollback(data: moved, original: previews, backup: backup)
                } else { try? fm.removeItem(at: backup) }
                throw error
            }
        }
    }

    private struct PreviewFile {
        var components: [String]
        var bytes: Int64
    }

    private func matchingPreviewFiles(in previews: URL, age: PreviewCacheAge, now: Date) throws -> [PreviewFile] {
        try ensureDirectory(previews, create: false)
        var pending: [(url: URL, components: [String])] = [(previews, [])]
        var files: [PreviewFile] = []
        while let directory = pending.popLast() {
            try ensureDirectory(directory.url, create: false)
            for child in try fm.contentsOfDirectory(at: directory.url, includingPropertiesForKeys: nil)
                .sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let attributes = try fm.attributesOfItem(atPath: child.path)
                let components = directory.components + [child.lastPathComponent]
                guard let type = attributes[.type] as? FileAttributeType else { throw ProjectStoreError.unsafePath }
                switch type {
                case .typeDirectory:
                    pending.append((child, components))
                case .typeRegular:
                    guard age.includes(modificationDate: attributes[.modificationDate] as? Date, now: now) else { continue }
                    let bytes = max(0, (attributes[.size] as? NSNumber)?.int64Value ?? 0)
                    files.append(PreviewFile(components: components, bytes: bytes))
                default:
                    throw ProjectStoreError.unsafePath
                }
            }
        }
        return files
    }

    private func previewURL(_ directory: URL, components: [String]) -> URL {
        components.reduce(directory) { $0.appendingPathComponent($1) }
    }

    private func validatePreviewParents(_ components: [String], in previews: URL, projectID: String) throws {
        try ensureDirectory(root, create: false)
        try ensureDirectory(projectsURL, create: false)
        try ensureDirectory(projectURL(projectID), create: false)
        var parent = previews
        try ensureDirectory(parent, create: false)
        for component in components.dropLast() {
            parent.appendPathComponent(component)
            try ensureDirectory(parent, create: false)
        }
    }

    private func clearPreviewFiles(_ files: [PreviewFile], in previews: URL, project: WorkspaceProject,
                                   age: PreviewCacheAge, now: Date) throws -> URL? {
        let backup = try makeBackup(project: project, reason: L10n.tr("清理设计预览缓存（\(age.title)）。按文件最后修改时间筛选，仅移出匹配的普通预览文件；新文件、设计快照、开发进度、设置与导出文件均未更改。", "Design preview cache cleanup (\(age.title)). Files were selected by last modification time. Only matching regular preview files were moved; newer files, snapshots, progress, settings and exports are unchanged."))
        let destination = backup.appendingPathComponent("data/previews", isDirectory: true)
        do {
            try fm.createDirectory(at: destination, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            var movedCount = 0
            for file in files {
                try validatePreviewParents(file.components, in: previews, projectID: project.id)
                let source = previewURL(previews, components: file.components)
                guard let type = try fileType(source) else { continue }
                guard type == .typeRegular else { throw ProjectStoreError.unsafePath }
                let attributes = try fm.attributesOfItem(atPath: source.path)
                // A preview may have been regenerated since the summary/preflight was read.
                guard age.includes(modificationDate: attributes[.modificationDate] as? Date, now: now) else { continue }
                let target = previewURL(destination, components: file.components)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try fm.moveItem(at: source, to: target)
                movedCount += 1
            }
            if movedCount == 0 { try fm.removeItem(at: backup); return nil }
            return backup
        } catch {
            // Inspect all planned destinations, including one whose move may have partially failed.
            // If both copies exist or restoring fails, preserve the backup instead of deleting data.
            do {
                for file in files.reversed() {
                    let saved = previewURL(destination, components: file.components)
                    guard let type = try fileType(saved) else { continue }
                    guard type == .typeRegular else { throw ProjectStoreError.unsafePath }
                    try validatePreviewParents(file.components, in: previews, projectID: project.id)
                    let original = previewURL(previews, components: file.components)
                    guard try fileType(original) == nil else { throw ProjectStoreError.failedRollback(backup.path) }
                    try fm.moveItem(at: saved, to: original)
                }
                try fm.removeItem(at: backup)
            } catch { throw ProjectStoreError.failedRollback(backup.path) }
            throw error
        }
    }

    private func synchronized<T>(_ operation: () throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        return try operation()
    }

    private func projectURL(_ id: String) -> URL { projectsURL.appendingPathComponent(id, isDirectory: true) }

    private func newProject(name: String) -> WorkspaceProject {
        // Index dates use ISO-8601 seconds; create at the same precision so reload is lossless.
        WorkspaceProject(name: name, createdAt: Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)))
    }

    private func validateID(_ id: String) throws {
        guard let uuid = UUID(uuidString: id), uuid.uuidString.lowercased() == id.lowercased() else { throw ProjectStoreError.invalidProjectID }
    }

    private func project(id: String, in catalog: ProjectCatalog) throws -> WorkspaceProject {
        try validateID(id)
        guard let project = catalog.projects.first(where: { $0.id == id }) else { throw ProjectStoreError.unknownProject }
        return project
    }

    private func validatedName(_ name: String, in catalog: ProjectCatalog, excluding id: String? = nil) throws -> String {
        let result = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty, result.count <= 60, !result.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw ProjectStoreError.invalidName
        }
        guard !catalog.projects.contains(where: { $0.id != id && namesEqual($0.name, result) }) else { throw ProjectStoreError.duplicateName(result) }
        return result
    }

    private func namesEqual(_ lhs: String, _ rhs: String) -> Bool {
        lhs.compare(rhs, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX")) == .orderedSame
    }

    private func loadCatalog() throws -> ProjectCatalog {
        try ensureDirectory(root, create: false)
        guard try fileType(indexURL) == .typeRegular else {
            if try fileType(indexURL) == .typeSymbolicLink { throw ProjectStoreError.unsafePath }
            throw ProjectStoreError.damagedCatalog
        }
        let catalog: ProjectCatalog
        do {
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
            catalog = try decoder.decode(ProjectCatalog.self, from: Data(contentsOf: indexURL))
        } catch { throw ProjectStoreError.damagedCatalog }
        guard !catalog.projects.isEmpty, Set(catalog.projects.map { $0.id.lowercased() }).count == catalog.projects.count,
              catalog.projects.contains(where: { $0.id == catalog.selectedProjectID }) else { throw ProjectStoreError.damagedCatalog }
        try ensureDirectory(projectsURL, create: false)
        for (offset, project) in catalog.projects.enumerated() {
            do { try validateID(project.id) } catch { throw ProjectStoreError.damagedCatalog }
            let previous = ProjectCatalog(projects: Array(catalog.projects.prefix(offset)), selectedProjectID: "")
            guard (try? validatedName(project.name, in: previous)) == project.name else { throw ProjectStoreError.damagedCatalog }
            try ensureDirectory(projectURL(project.id), create: false)
        }
        return catalog
    }

    private func saveCatalog(_ catalog: ProjectCatalog) throws {
        if let kind = try fileType(indexURL), kind != .typeRegular { throw ProjectStoreError.unsafePath }
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(catalog).write(to: indexURL, options: .atomic)
    }

    private func makeBackup(project: WorkspaceProject, reason: String) throws -> URL {
        try ensureDirectory(backupsURL, create: true)
        let backup = backupsURL.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
        try fm.createDirectory(at: backup, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
            try encoder.encode(project).write(to: backup.appendingPathComponent("project.json"), options: .atomic)
            let text = L10n.tr("\(reason)\n\n项目：\(project.name)\n原项目 ID：\(project.id)\n备份时间：\(ISO8601DateFormatter().string(from: Date()))\n\n恢复提示：先关闭应用，将 data 内的项目文件复制回原项目目录；移除项目还需恢复其项目索引条目。备份不读取或保存 macOS 钥匙串凭据。\n", "\(reason)\n\nProject: \(project.name)\nOriginal project ID: \(project.id)\nBackup time: \(ISO8601DateFormatter().string(from: Date()))\n\nRecovery: Quit the app and copy project files from data into the original project directory. Removed projects also require restoring their catalog entry. This backup does not read or save macOS Keychain credentials.\n")
            try Data(text.utf8).write(to: backup.appendingPathComponent("reason.txt"), options: .atomic)
            return backup
        } catch { try? fm.removeItem(at: backup); throw error }
    }

    private func rollback(data: URL, original: URL, backup: URL) throws {
        do {
            if try fileType(original) != nil {
                try ensureDirectory(original, create: false)
                guard try fm.contentsOfDirectory(atPath: original.path).isEmpty else { throw ProjectStoreError.failedRollback(backup.path) }
                try fm.removeItem(at: original)
            }
            try fm.moveItem(at: data, to: original)
            try? fm.removeItem(at: backup)
        } catch { throw ProjectStoreError.failedRollback(backup.path) }
    }

    private func moveToBackup(source: URL, data: URL, backup: URL) throws {
        do { try fm.moveItem(at: source, to: data) }
        catch {
            if (try? fileType(data)) != nil {
                // A partial filesystem failure can leave both paths. Preserve both rather than guessing.
                guard (try? fileType(source)) == nil else { throw ProjectStoreError.failedRollback(backup.path) }
                try rollback(data: data, original: source, backup: backup)
            } else { try? fm.removeItem(at: backup) }
            throw error
        }
    }

    private func ensureDirectory(_ url: URL, create: Bool) throws {
        if url == root, try fileType(requestedRoot) == .typeSymbolicLink { throw ProjectStoreError.unsafePath }
        if let kind = try fileType(url) {
            guard kind == .typeDirectory else { throw ProjectStoreError.unsafePath }
        } else if create {
            try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } else { throw ProjectStoreError.missingProjectData }
        // Only app-owned container boundaries are tightened. User-selected export folders and
        // descendants (including intentionally read-only cache folders) keep their permissions.
        if url == root || url == projectsURL || url == backupsURL || url.deletingLastPathComponent() == projectsURL {
            try restrictPrivateDirectory(url)
        }
    }

    private func restrictPrivateDirectory(_ url: URL) throws {
        let descriptor = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard descriptor >= 0 else { throw ProjectStoreError.unsafePath }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == getuid(),
              (info.st_mode & S_IFMT) == S_IFDIR else { throw ProjectStoreError.unsafePath }
        // Remove access for other accounts without granting owner access the user removed.
        let restricted = info.st_mode & mode_t(0o700)
        if info.st_mode & mode_t(0o7777) != restricted {
            guard fchmod(descriptor, restricted) == 0 else { throw ProjectStoreError.unsafePath }
        }
    }

    /// lstat-like attributes distinguish a symbolic link, including a dangling link, from its target.
    private func fileType(_ url: URL) throws -> FileAttributeType? {
        do { return try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) { return nil }
    }
}
