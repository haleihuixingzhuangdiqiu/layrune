import Foundation
import CryptoKit

public struct WorkspaceState: Codable, Sendable {
    public var schemaVersion: Int
    public var snapshots: [String: FileSnapshot]
    public var progress: [String: ModuleProgress]
    public var changes: [DesignChange]
    /// Complete, versioned observations are comparison references within their declared focus coverage.
    public var lastCompleteSnapshots: [String: FileSnapshot]
    /// Partial observations never replace an already complete source. Their evidence remains available here.
    public var incompleteSnapshots: [String: FileSnapshot]
    /// Optional for older backups. Local ordering shares the progress transaction commit.
    public var sectionOrganization: SectionOrganizationState?

    public init() {
        schemaVersion = 1; snapshots = [:]; progress = [:]; changes = []
        lastCompleteSnapshots = [:]; incompleteSnapshots = [:]
    }

    public var modules: [ModuleRecord] {
        snapshots.keys.sorted().flatMap { snapshots[$0]?.records() ?? [] }
    }

    public var unclassifiedRecords: [ModuleRecord] {
        snapshots.keys.sorted().flatMap { snapshots[$0]?.records(includeUnclassified: true).filter { !$0.isCandidate } ?? [] }
    }

    public mutating func apply(snapshot input: FileSnapshot) throws {
        var snapshot = input
        try Importer.prepare(&snapshot)
        if snapshot.focusScope.isAll {
            snapshot.isCompleteForScope = snapshot.isComplete
        } else {
            snapshot.isComplete = false
            snapshot = try snapshot.restricted(to: snapshot.focusScope)
        }
        // A caller cannot promote metadata-only inventory to complete just by flipping its flag.
        if snapshot.fingerprintFormat != "figma-rest-v1" || snapshot.version?.isEmpty != false {
            snapshot.isComplete = false
            snapshot.isCompleteForScope = false
        }
        let key = snapshot.fileKey
        if !snapshot.isCompleteForScope {
            // A failed observation may not retain data outside the active subscription.
            if let current = snapshots[key], !current.focusScope.isAll {
                snapshot = try snapshot.restricted(to: snapshot.availableFocusScope(for: current.focusScope))
            }
            if snapshots[key]?.isCompleteForScope != true {
                // Preserve the larger previous partial observation when a later read is a narrower subset.
                if let previous = snapshots[key], previous.fingerprintFormat == snapshot.fingerprintFormat,
                   !Set(previous.nodes.map(\.id)).isSubset(of: Set(snapshot.nodes.map(\.id))) {
                    // Keep both snapshots rather than constructing a false coherent tree by merging times.
                    incompleteSnapshots[key] = snapshot
                    return
                }
                snapshots[key] = snapshot
                incompleteSnapshots.removeValue(forKey: key)
            } else {
                incompleteSnapshots[key] = snapshot
            }
            return
        }

        let freshModules = snapshot.records()
        let freshByID = Dictionary(uniqueKeysWithValues: freshModules.map { ($0.nodeID, $0) })
        var previousComparableHashes: [String: String] = [:]
        var changedNodeIDs: Set<String> = []
        if let previous = lastCompleteSnapshots[key], previous.fingerprintFormat == snapshot.fingerprintFormat {
            let oldModules = previous.records()
            let oldByID = Dictionary(uniqueKeysWithValues: oldModules.map { ($0.nodeID, $0) })
            let nodeIDs = Set(snapshot.nodes.map(\.id))
            let oldNodes = Dictionary(uniqueKeysWithValues: previous.nodes.map { ($0.id, $0) })
            let freshNodes = Dictionary(uniqueKeysWithValues: snapshot.nodes.map { ($0.id, $0) })
            let previousCoverageOnFresh = try FocusMembership(scope: previous.focusScope, nodesByID: freshNodes)
            let freshCoverageOnOld = try FocusMembership(scope: snapshot.focusScope, nodesByID: oldNodes)
            var detected: [DesignChange] = []
            previousComparableHashes = [:]
            for module in freshModules {
                guard let freshNode = freshNodes[module.nodeID], previousCoverageOnFresh.contains(freshNode) else { continue }
                if let oldNode = oldNodes[module.nodeID], !freshCoverageOnOld.contains(oldNode) { continue }
                if let old = oldByID[module.nodeID] {
                    previousComparableHashes[module.nodeID] = old.contentHash
                    let relocated = oldNodes[module.nodeID]?.parentID != freshNodes[module.nodeID]?.parentID || old.pageID != module.pageID
                    guard old.contentHash != module.contentHash || relocated else { continue }
                    var reasons: [String] = []
                    if old.name != module.name { reasons.append(L10n.tr("名称从「\(old.name)」变为「\(module.name)」", "Name changed from “\(old.name)” to “\(module.name)”")) }
                    if relocated { reasons.append(L10n.tr("来源位置或所属页面发生变化", "The source location or parent page changed")) }
                    if reasons.isEmpty { reasons.append(L10n.tr("模块或其后代的设计内容发生变化", "The module or its descendants changed")) }
                    detected.append(DesignChange(fileKey: key, nodeID: module.nodeID, moduleName: module.name,
                                                 kind: .modified, date: snapshot.capturedAt, summary: reasons.joined(separator: "；"),
                                                 beforeHash: old.contentHash, afterHash: module.contentHash))
                } else if oldNodes[module.nodeID] != nil {
                    detected.append(DesignChange(fileKey: key, nodeID: module.nodeID, moduleName: module.name,
                                                 kind: .modified, date: snapshot.capturedAt, summary: L10n.tr("既有节点现成为独立模块候选", "An existing node is now an independent module candidate"), afterHash: module.contentHash))
                } else {
                    detected.append(DesignChange(fileKey: key, nodeID: module.nodeID, moduleName: module.name,
                                                 kind: .added, date: snapshot.capturedAt, summary: snapshot.isComplete ? L10n.tr("完整文件快照中新增的模块候选", "A new module candidate in the complete file snapshot") : L10n.tr("已读取关注范围内新增的模块候选", "A new module candidate within the loaded scope"), afterHash: module.contentHash))
                }
            }
            for old in oldModules where freshByID[old.nodeID] == nil {
                guard let oldNode = oldNodes[old.nodeID], freshCoverageOnOld.contains(oldNode) else { continue }
                // A top-level frame moved beneath a section is still present; it was not deleted.
                if nodeIDs.contains(old.nodeID) {
                    detected.append(DesignChange(fileKey: key, nodeID: old.nodeID, moduleName: old.name,
                                                 kind: .modified, date: snapshot.capturedAt,
                                                 summary: L10n.tr("来源仍存在，已移入其他模块；本地进度和备注保留", "The source still exists and moved into another module; local progress and notes are preserved"), beforeHash: old.contentHash))
                } else if snapshot.isComplete {
                    // Only a complete whole-file read can establish actual deletion.
                    // Absence from a selected subtree may instead mean a move outside focus.
                    detected.append(DesignChange(fileKey: key, nodeID: old.nodeID, moduleName: old.name,
                                                 kind: .removed, date: snapshot.capturedAt,
                                                 summary: L10n.tr("与上一完整快照比较，来源节点已不存在；本地进度和备注保留", "The source node is absent compared with the previous complete snapshot; local progress and notes are preserved"), beforeHash: old.contentHash))
                }
            }
            // Stable remote-version event identity deduplicates overlapping loading groups.
            // Returning to an older cached group must not re-notify the same revision or
            // resurrect a review that the developer already acknowledged in another group.
            for index in detected.indices {
                let event = detected[index]
                // Two loading groups can reach the same remote result from different
                // older baselines. Preserve beforeHash as evidence, not event identity.
                let identity = [key, snapshot.version ?? "", event.nodeID, event.kind.rawValue,
                                event.afterHash ?? ""].joined(separator: "\u{0}")
                detected[index].id = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
            }
            let knownIDs = Set(changes.map(\.id))
            let replayed = Set(detected.filter { knownIDs.contains($0.id) }.map(\.nodeID))
            for id in replayed { previousComparableHashes.removeValue(forKey: id) }
            detected.removeAll { knownIDs.contains($0.id) }
            changes.append(contentsOf: detected)
            changedNodeIDs = Set(detected.map(\.nodeID))
        }
        // First complete import establishes a comparison baseline, even after a metadata-only import.
        // It deliberately emits no invented "new" or "changed" events against that partial inventory.
        snapshots[key] = snapshot
        lastCompleteSnapshots[key] = snapshot
        incompleteSnapshots.removeValue(forKey: key)

        for id in Array(progress.keys) where id.hasPrefix(key + ":") {
            guard var item = progress[id] else { continue }
            let nodeID = String(id.dropFirst(key.count + 1))
            for platform in DevPlatform.allCases {
                guard var status = item.platforms[platform.rawValue] else { continue }
                guard status.status != .notStarted else { continue }
                // Compare consecutive complete observations, not the old completion proof.
                // This also covers legacy in-progress/blocked records with no stored hash.
                // First complete imports have neither a comparable hash nor a change event.
                let contentChanged: Bool
                if let previousHash = previousComparableHashes[nodeID], let current = freshByID[nodeID] {
                    contentChanged = previousHash != current.contentHash
                } else { contentChanged = false }
                // Relocation and deletion can leave the content hash unchanged or unavailable.
                // Consuming only this import's events makes acknowledgment durable: replaying
                // the same snapshot cannot resurrect a cleared review flag.
                status.needsReview = status.needsReview || contentChanged || changedNodeIDs.contains(nodeID)
                item.platforms[platform.rawValue] = status
            }
            progress[id] = item
        }
    }

    /// Shrinking attention is a local operation, not a source deletion. Enlarging
    /// it requires a fresh import; this method never fabricates unavailable trees.
    public mutating func restrict(to scope: FileFocusScope, fileKey: String) throws {
        guard let current = snapshots[fileKey] else { throw WorkbenchCoreError.invalidImport(L10n.tr("尚未读取这个设计文件。", "This design file has not been loaded.")) }
        var next = self
        next.snapshots[fileKey] = try current.restricted(to: scope)
        if let previous = lastCompleteSnapshots[fileKey] {
            let intersection = previous.availableFocusScope(for: scope)
            next.lastCompleteSnapshots[fileKey] = try previous.restricted(to: intersection)
        }
        if let incomplete = incompleteSnapshots[fileKey] {
            let intersection = incomplete.availableFocusScope(for: scope)
            if intersection.isEmpty { next.incompleteSnapshots.removeValue(forKey: fileKey) }
            else { next.incompleteSnapshots[fileKey] = try incomplete.restricted(to: intersection) }
        }
        // Progress, notes, tags, change history, and external requirement links use
        // stable IDs and intentionally survive removal from active source material.
        self = next
    }

    public mutating func setStatus(moduleID: String, platform: DevPlatform, status: WorkStatus) {
        guard let module = findModule(moduleID) else { return }
        setStatus(module: module, platform: platform, status: status)
    }

    /// Internal batch path uses an already validated record to avoid rebuilding
    /// the source catalog once per selected section.
    mutating func setStatus(module: ModuleRecord, platform: DevPlatform, status: WorkStatus) {
        let moduleID = module.id
        var item = progress[moduleID] ?? ModuleProgress()
        var current = item.platforms[platform.rawValue] ?? PlatformProgress()
        // Reordering an already-completed card is not completion of a changed design.
        guard current.status != status else { return }
        current.status = status
        if status == .done {
            current.baselineHash = module.contentHash
            current.baselineFingerprintFormat = snapshots[module.fileKey]?.fingerprintFormat
            current.baselineVersion = snapshots[module.fileKey]?.version
            current.reviewedHash = module.contentHash
            current.reviewedFingerprintFormat = snapshots[module.fileKey]?.fingerprintFormat
            current.needsReview = false
        } else if status != .notStarted, current.reviewedHash == nil, !current.needsReview {
            // Record the design the developer started from without inventing completion.
            current.reviewedHash = module.contentHash
            current.reviewedFingerprintFormat = snapshots[module.fileKey]?.fingerprintFormat
        }
        item.platforms[platform.rawValue] = current
        progress[moduleID] = item
    }

    public mutating func acknowledge(moduleID: String, platform: DevPlatform, needsWork: Bool) {
        let module = findModule(moduleID)
        if module == nil {
            // Removed sources keep their progress. An explicit review must be able to clear
            // their warning as well; the next identical complete snapshot is not a new removal.
            guard progress[moduleID] != nil,
                  let removal = changes.last(where: { "\($0.fileKey):\($0.nodeID)" == moduleID }),
                  removal.kind == .removed,
                  snapshots[removal.fileKey]?.isComplete == true,
                  snapshots[removal.fileKey]?.nodes.contains(where: { $0.id == removal.nodeID }) == false else { return }
        }
        var item = progress[moduleID] ?? ModuleProgress()
        var current = item.platforms[platform.rawValue] ?? PlatformProgress()
        current.needsReview = false
        if let module {
            current.reviewedHash = module.contentHash
            current.reviewedFingerprintFormat = snapshots[module.fileKey]?.fingerprintFormat
        }
        if needsWork {
            current.status = .inProgress
            // Keep the completed baseline until the changed work is actually done.
        } else if current.status == .done, let module {
            current.baselineHash = module.contentHash
            current.baselineFingerprintFormat = snapshots[module.fileKey]?.fingerprintFormat
            current.baselineVersion = snapshots[module.fileKey]?.version
        }
        item.platforms[platform.rawValue] = current
        progress[moduleID] = item
    }

    public mutating func setNotes(moduleID: String, notes: String) {
        var item = progress[moduleID] ?? ModuleProgress(); item.notes = notes; progress[moduleID] = item
    }

    public mutating func toggleStar(moduleID: String) {
        var item = progress[moduleID] ?? ModuleProgress(); item.starred.toggle(); progress[moduleID] = item
    }

    private func findModule(_ id: String) -> ModuleRecord? {
        // File keys cannot contain ':', whereas Figma node IDs normally do.
        guard let split = id.firstIndex(of: ":") else { return nil }
        let key = String(id[..<split])
        return snapshots[key]?.records(includeUnclassified: true).first { $0.id == id }
    }
}

/// Disk v2 keeps mutable development records small. Source payloads are immutable
/// and shared by displayed/comparison references only after full value equality.
/// WorkspaceState's own Codable representation remains a self-contained backup.
public final class WorkspaceStore {
    public let directory: URL
    public var fileURL: URL { directory.appendingPathComponent("workspace.json") }
    public private(set) var lastMigrationBackupURL: URL?
    private let manager = FileManager.default
    private let lock = NSRecursiveLock()
    private var cachedSources: [String: FileSnapshot] = [:]
    private var loadedSchema: Int?
    private var sourceDirectory: URL { directory.appendingPathComponent("sources", isDirectory: true) }

    public init(directory: URL) { self.directory = directory.standardizedFileURL }

    private struct Version: Decodable { var schemaVersion: Int }
    private struct DiskIndex: Codable {
        var schemaVersion = 2
        var snapshots: [String: String]
        var progress: [String: ModuleProgress]
        var changes: [DesignChange]
        var lastCompleteSnapshots: [String: String]
        var incompleteSnapshots: [String: String]
        var sectionOrganization: SectionOrganizationState?
        var references: Set<String> {
            Set(snapshots.values).union(lastCompleteSnapshots.values).union(incompleteSnapshots.values)
        }
    }

    private func decoder() -> JSONDecoder {
        let result = JSONDecoder(); result.dateDecodingStrategy = .iso8601; return result
    }
    private func encoder() -> JSONEncoder {
        let result = JSONEncoder(); result.dateEncodingStrategy = .iso8601
        result.outputFormatting = [.sortedKeys]; return result
    }

    public func load() throws -> WorkspaceState {
        lock.lock(); defer { lock.unlock() }
        guard manager.fileExists(atPath: fileURL.path) else {
            cachedSources = [:]; loadedSchema = nil; return WorkspaceState()
        }
        do {
            try Task.checkCancellation()
            try requireRegularFile(fileURL)
            let data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
            let format = try decoder().decode(Version.self, from: data).schemaVersion
            var state: WorkspaceState
            var loadedSources: [String: FileSnapshot] = [:]
            switch format {
            case 1:
                state = try decoder().decode(WorkspaceState.self, from: data)
                try validate(&state)
            case 2:
                let index = try decoder().decode(DiskIndex.self, from: data)
                func read(_ map: [String: String]) throws -> [String: FileSnapshot] {
                    var snapshots: [String: FileSnapshot] = [:]
                    for (key, reference) in map {
                        try Task.checkCancellation()
                        let snapshot: FileSnapshot
                        if let cached = loadedSources[reference] { snapshot = cached }
                        else {
                            let url = try sourceURL(reference)
                            try requireRegularFile(url)
                            var decoded = try decoder().decode(FileSnapshot.self, from: Data(contentsOf: url, options: .mappedIfSafe))
                            try validateSnapshot(&decoded)
                            loadedSources[reference] = decoded
                            snapshot = decoded
                        }
                        guard snapshot.fileKey == key else { throw invalid(L10n.tr("文件身份记录不一致", "File identity records do not match")) }
                        snapshots[key] = snapshot
                    }
                    return snapshots
                }
                state = WorkspaceState()
                state.snapshots = try read(index.snapshots)
                state.lastCompleteSnapshots = try read(index.lastCompleteSnapshots)
                state.incompleteSnapshots = try read(index.incompleteSnapshots)
                state.progress = index.progress; state.changes = index.changes
                state.sectionOrganization = index.sectionOrganization
                try validateRoles(state)
            default:
                throw invalid(L10n.tr("不支持的存储版本 \(format)", "Unsupported storage version \(format)"))
            }
            try Task.checkCancellation()
            cachedSources = loadedSources; loadedSchema = format
            return state
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as WorkbenchCoreError {
            throw error
        } catch {
            throw invalid(L10n.tr("存储文件损坏或当前无法读取；原文件已保留", "The storage file is damaged or unreadable; the original was preserved"))
        }
    }

    public func save(_ state: WorkspaceState) throws { try save(state, beforeCommit: nil) }

    // A deterministic transaction boundary for cancellation/atomicity tests.
    func save(_ state: WorkspaceState, beforeCommit: (() -> Void)?) throws {
        lock.lock(); defer { lock.unlock() }
        guard state.schemaVersion == 1 else { throw invalid(L10n.tr("不支持的自包含工作台版本", "Unsupported self-contained workspace version")) }
        try Task.checkCancellation()
        try ensureDirectory(directory)
        var previousIndex: DiskIndex?
        var existingFormat: Int?
        if manager.fileExists(atPath: fileURL.path) {
            try requireRegularFile(fileURL)
            if loadedSchema == 1 {
                existingFormat = 1
            } else {
                let data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
                existingFormat = try decoder().decode(Version.self, from: data).schemaVersion
                if existingFormat == 2 { previousIndex = try decoder().decode(DiskIndex.self, from: data) }
            }
            guard existingFormat == 1 || existingFormat == 2 else { throw invalid(L10n.tr("不支持的存储版本", "Unsupported storage version")) }
        }
        let oldReferences = previousIndex?.references ?? []
        // Validate all disk-controlled references before any new writes or cleanup.
        for reference in oldReferences { _ = try sourceURL(reference) }
        try ensureDirectory(sourceDirectory)
        var written: [URL] = []
        var nextSources: [String: FileSnapshot] = [:]
        do {
            func reference(for snapshot: FileSnapshot) throws -> String {
                try Task.checkCancellation()
                if let match = nextSources.first(where: { $0.value.fileKey == snapshot.fileKey && $0.value == snapshot }) {
                    return match.key
                }
                let candidates = Set([previousIndex?.snapshots[snapshot.fileKey],
                                      previousIndex?.lastCompleteSnapshots[snapshot.fileKey],
                                      previousIndex?.incompleteSnapshots[snapshot.fileKey]].compactMap { $0 })
                for candidate in candidates {
                    try Task.checkCancellation()
                    let url = try sourceURL(candidate)
                    try requireRegularFile(url)
                    if cachedSources[candidate] == nil {
                        var existing = try decoder().decode(FileSnapshot.self, from: Data(contentsOf: url, options: .mappedIfSafe))
                        try validateSnapshot(&existing)
                        cachedSources[candidate] = existing
                    }
                    if cachedSources[candidate] == snapshot {
                        nextSources[candidate] = snapshot
                        return candidate
                    }
                }
                let name = UUID().uuidString.lowercased() + ".json"
                let reference = "sources/" + name
                let url = try sourceURL(reference)
                guard !manager.fileExists(atPath: url.path) else { throw invalid(L10n.tr("新来源文件已存在，保存已停止", "The new source file already exists; saving stopped")) }
                let data = try encoder().encode(snapshot)
                try Task.checkCancellation()
                try data.write(to: url, options: .atomic)
                written.append(url)
                try Task.checkCancellation()
                nextSources[reference] = snapshot
                return reference
            }
            func references(_ snapshots: [String: FileSnapshot]) throws -> [String: String] {
                var result: [String: String] = [:]
                for (key, snapshot) in snapshots {
                    try Task.checkCancellation()
                    guard key == snapshot.fileKey else { throw invalid(L10n.tr("文件身份记录不一致", "File identity records do not match")) }
                    result[key] = try reference(for: snapshot)
                }
                return result
            }
            let index = DiskIndex(snapshots: try references(state.snapshots), progress: state.progress, changes: state.changes,
                                  lastCompleteSnapshots: try references(state.lastCompleteSnapshots),
                                  incompleteSnapshots: try references(state.incompleteSnapshots),
                                  sectionOrganization: state.sectionOrganization)
            let data = try encoder().encode(index)
            try Task.checkCancellation()
            if existingFormat == 1 {
                let backups = directory.appendingPathComponent("workspace-v1-backups", isDirectory: true)
                try ensureDirectory(backups)
                let backup = backups.appendingPathComponent("workspace-v1-" + UUID().uuidString.lowercased() + ".json")
                // Keep the exact legacy bytes; a failed conversion never removes them.
                try manager.copyItem(at: fileURL, to: backup)
                lastMigrationBackupURL = backup
            }
            beforeCommit?()
            try Task.checkCancellation()
            // Single commit point. All referenced payloads already exist; a crash
            // before replacement leaves the old index fully usable.
            try data.write(to: fileURL, options: .atomic)
            cachedSources = nextSources; loadedSchema = 2
            // Cleanup follows publication and is deliberately best-effort. Only
            // previously referenced, now obsolete immutable sources are eligible.
            for reference in oldReferences.subtracting(index.references) {
                if let url = try? sourceURL(reference), (try? requireRegularFile(url)) != nil {
                    try? manager.removeItem(at: url)
                }
            }
        } catch {
            for url in written { try? manager.removeItem(at: url) }
            throw error
        }
    }

    private func validate(_ state: inout WorkspaceState) throws {
        guard state.schemaVersion == 1 else { throw invalid(L10n.tr("不支持的自包含工作台版本", "Unsupported self-contained workspace version")) }
        func prepared(_ values: [String: FileSnapshot]) throws -> [String: FileSnapshot] {
            var result: [String: FileSnapshot] = [:]
            for (key, var snapshot) in values {
                try Task.checkCancellation()
                guard key == snapshot.fileKey else { throw invalid(L10n.tr("文件身份记录不一致", "File identity records do not match")) }
                try validateSnapshot(&snapshot)
                result[key] = snapshot
            }
            return result
        }
        state.snapshots = try prepared(state.snapshots)
        state.lastCompleteSnapshots = try prepared(state.lastCompleteSnapshots)
        state.incompleteSnapshots = try prepared(state.incompleteSnapshots)
        try validateRoles(state)
    }

    private func validateSnapshot(_ snapshot: inout FileSnapshot) throws {
        if snapshot.focusScope.isAll {
            guard snapshot.isCompleteForScope == snapshot.isComplete else { throw invalid(L10n.tr("全文件覆盖标记不一致", "Whole-file coverage flags do not match")) }
        } else {
            guard !snapshot.isComplete else { throw invalid(L10n.tr("关注范围不能声明全文件完整", "A selected scope cannot claim whole-file completeness")) }
        }
        try Importer.prepare(&snapshot)
        if !snapshot.focusScope.isAll {
            let clipped = try snapshot.restricted(to: snapshot.focusScope)
            guard Set(clipped.nodes.map(\.id)) == Set(snapshot.nodes.map(\.id)) else { throw invalid(L10n.tr("来源含关注范围之外的节点", "The source contains nodes outside the selected scope")) }
        }
    }

    private func validateRoles(_ state: WorkspaceState) throws {
        for snapshot in state.lastCompleteSnapshots.values {
            guard snapshot.isCompleteForScope, snapshot.version?.isEmpty == false,
                  snapshot.fingerprintFormat == "figma-rest-v1" else { throw invalid(L10n.tr("完整范围快照索引无效", "Invalid complete-scope snapshot index")) }
        }
        for snapshot in state.incompleteSnapshots.values {
            guard !snapshot.isCompleteForScope else { throw invalid(L10n.tr("部分读取索引无效", "Invalid partial-read index")) }
        }
    }

    private func sourceURL(_ reference: String) throws -> URL {
        let components = reference.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count == 2, components[0] == "sources", components[1].hasSuffix(".json"),
              UUID(uuidString: String(components[1].dropLast(5))) != nil else { throw invalid(L10n.tr("来源文件引用无效", "Invalid source-file reference")) }
        if manager.fileExists(atPath: sourceDirectory.path) {
            let type = try manager.attributesOfItem(atPath: sourceDirectory.path)[.type] as? FileAttributeType
            guard type == .typeDirectory else { throw invalid(L10n.tr("来源目录不是普通目录", "The source directory is not a regular directory")) }
        }
        return directory.appendingPathComponent(reference)
    }

    private func requireRegularFile(_ url: URL) throws {
        let type = try manager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
        guard type == .typeRegular else { throw invalid(L10n.tr("来源路径不是普通文件", "The source path is not a regular file")) }
    }

    private func ensureDirectory(_ url: URL) throws {
        if manager.fileExists(atPath: url.path) {
            let type = try manager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
            guard type == .typeDirectory else { throw invalid(L10n.tr("保存目录不是普通目录", "The save directory is not a regular directory")) }
        } else { try manager.createDirectory(at: url, withIntermediateDirectories: true) }
    }

    private func invalid(_ message: String) -> WorkbenchCoreError { .invalidWorkspace(message) }
}
