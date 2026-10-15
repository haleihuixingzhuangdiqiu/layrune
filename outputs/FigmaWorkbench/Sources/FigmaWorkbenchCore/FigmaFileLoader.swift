import Foundation
import CryptoKit

public enum FigmaFileLoadProgress: Sendable {
    case manifest(FigmaRequestProgress)
    /// Index is one-based; a split page keeps the same index and total.
    case page(name: String, index: Int, total: Int, transfer: FigmaRequestProgress)
    /// Counts original jobs, not recursive retries or page indices.
    case activity(revision: Int, completed: Int, total: Int, activeNames: [String])
}

public enum FigmaFileLoadError: Error, LocalizedError, Equatable, Sendable {
    case incompleteManifest
    case versionMismatch
    case missingNode(String)
    case inconsistentPage(String)
    case incompleteTree(String)
    case conflictingMetadata
    case requestBudgetExceeded
    case focusNodeMissing(String)
    case outlineChanged

    public var errorDescription: String? {
        switch self {
        case .incompleteManifest:
            return L10n.tr("Figma 页面目录或设计版本不完整，本次导入未保存；已有设计与开发进度保持不变。", "Figma’s page directory or design version is incomplete. This import was not saved; existing designs and progress are unchanged.")
        case .versionMismatch:
            return L10n.tr("Figma 分批响应的设计版本不一致，本次导入未保存，请重新同步。", "Figma returned inconsistent versions across batches. The import was not saved; sync again.")
        case .missingNode(let id):
            return L10n.tr("Figma 未完整返回节点 \(id)，本次导入未保存；已有设计与开发进度保持不变。", "Figma did not return the complete node \(id). This import was not saved; existing designs and progress are unchanged.")
        case .inconsistentPage(let id):
            return L10n.tr("Figma 页面 \(id) 的节点目录与读取结果不一致，本次导入未保存。", "The node directory and downloaded content for Figma page \(id) differ. The import was not saved.")
        case .incompleteTree(let id):
            return L10n.tr("Figma 节点 \(id) 的层级不完整或重复，本次导入未保存。", "Figma node \(id) has an incomplete or duplicated hierarchy. The import was not saved.")
        case .conflictingMetadata:
            return L10n.tr("Figma 分批响应的组件或样式目录格式无效，本次导入未保存。", "A batch returned an invalid component or style directory. The import was not saved.")
        case .requestBudgetExceeded:
            return L10n.tr("Figma 分批读取已达到本次请求上限，已停止继续请求；已有设计与开发进度保持不变。", "This import reached its batch request limit and stopped. Existing designs and progress are unchanged.")
        case .focusNodeMissing(let id):
            return L10n.tr("已选择的页面或页面直属节点 \(id) 已不在当前目录中。请刷新关注范围后重新选择，本次读取未保存。", "The selected page or page-level node \(id) is no longer in the directory. Refresh the loading scope and select again. This read was not saved.")
        case .outlineChanged:
            return L10n.tr("Figma 页面或页面直属节点目录在选择后发生变化。请重新查看目录并确认关注范围，本次读取未保存。", "The page or page-level directory changed after selection. Review the directory and confirm the loading scope again. This read was not saved.")
        }
    }
}

/// Builds one complete REST file response from a fixed-version page manifest.
/// No partial page is returned to WorkspaceState, so a failed batch cannot imply deletion.
public enum FigmaFileLoader {
    typealias NodeFetcher = (_ ids: [String], _ version: String, _ pageName: String, _ index: Int, _ total: Int) async throws -> Data

    public static func discover(key: String, token: String, api: FigmaAPIClient) async throws -> FileFocusOutline {
        let data = try await api.fetchFileManifest(key: key, token: token)
        return try FileFocusOutline.parse(data, fileKey: key)
    }

    public static func load(
        key: String,
        token: String,
        api: FigmaAPIClient,
        maxConcurrentRequests: Int = 4,
        scope: FileFocusScope = .all,
        expectedOutline: FileFocusOutline? = nil,
        cacheDirectory: URL? = nil,
        progress: @escaping @Sendable (FigmaFileLoadProgress) -> Void
    ) async throws -> Data {
        try await load(maxConcurrentRequests: maxConcurrentRequests, scope: scope, fileKey: key, expectedOutline: expectedOutline, cacheDirectory: cacheDirectory, activity: { revision, completed, total, names in
            progress(.activity(revision: revision, completed: completed, total: total, activeNames: names))
        }, fetchManifest: {
            try await api.fetchFileManifest(key: key, token: token) { transfer in
                progress(.manifest(transfer))
            }
        }, fetchNodes: { ids, version, name, index, total in
            try await api.fetchNodes(fileKey: key, nodeIDs: ids, version: version, token: token) { transfer in
                progress(.page(name: name, index: index, total: total, transfer: transfer))
            }
        })
    }

    // Internal transport seam: tests use synthetic JSON and never need a token or live API.
    static func load(
        requestBudget: Int = 512,
        maxConcurrentRequests: Int = 1,
        scope: FileFocusScope = .all,
        fileKey: String = "",
        expectedOutline: FileFocusOutline? = nil,
        cacheDirectory: URL? = nil,
        activity: (@Sendable (Int, Int, Int, [String]) -> Void)? = nil,
        fetchManifest: () async throws -> Data,
        fetchNodes: @escaping NodeFetcher
    ) async throws -> Data {
        try Task.checkCancellation()
        var remainingRequests = requestBudget
        try reserveRequest(remaining: &remainingRequests)
        let manifestData = try await fetchManifest()
        try Task.checkCancellation()
        var file = try object(manifestData)
        guard let version = file["version"] as? String, !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              var document = file["document"] as? [String: Any],
              nodeType(document) == "DOCUMENT", let documentID = nodeID(document),
              let manifestPages = document["children"] as? [[String: Any]] else {
            throw FigmaFileLoadError.incompleteManifest
        }
        for key in ["components", "componentSets", "styles"] where file[key] != nil {
            guard file[key] is [String: Any] else { throw FigmaFileLoadError.incompleteManifest }
        }
        // This reserved field is produced locally; never inherit arbitrary server warning text.
        file["figmanImportWarnings"] = [String]()
        for key in ["figmanFocusScope", "figmanScopeComplete", "wholefileComplete"] { file.removeValue(forKey: key) }
        var manifestIDs: Set<String> = [documentID]
        for page in manifestPages {
            try Task.checkCancellation()
            guard nodeType(page) == "CANVAS", let id = nodeID(page), manifestIDs.insert(id).inserted,
                  let roots = page["children"] as? [[String: Any]] else {
                throw FigmaFileLoadError.incompleteManifest
            }
            for root in roots {
                try Task.checkCancellation()
                guard let id = nodeID(root), nodeType(root) != nil, manifestIDs.insert(id).inserted else {
                    throw FigmaFileLoadError.incompleteManifest
                }
            }
        }

        let pages = try focusedPages(manifestPages, scope: scope)
        if let expectedOutline {
            let actualOutline = try FileFocusOutline.parse(manifestData, fileKey: fileKey)
            guard actualOutline.hasSameDirectory(as: expectedOutline, scope: scope) else { throw FigmaFileLoadError.outlineChanged }
            if actualOutline.version != expectedOutline.version {
                file["figmanImportWarnings"] = [L10n.tr("关注目录保持一致，但设计版本在选择后已更新；本次已固定并完整读取新的设计版本。", "The selected directory is unchanged, but the design version changed after selection. The new version was pinned and fully downloaded.")]
            }
        }
        if !scope.isAll {
            // Populate auxiliary registries only from selected subtree responses, not unrelated manifest entries.
            for key in ["components", "componentSets", "styles"] { file[key] = [String: Any]() }
        }

        var jobs: [Job] = []
        for (offset, skeleton) in pages.enumerated() {
            try Task.checkCancellation()
            let id = skeleton["id"] as! String
            let roots = (skeleton["children"] as! [[String: Any]]).map { Root(id: $0["id"] as! String, type: nodeType($0)!) }
            let name = skeleton["name"] as? String ?? "未命名页面"
            let rootsOnly = !scope.isAll && !scope.selectedPageIDs.contains(id)
            if rootsOnly || roots.count > 24 {
                for start in stride(from: 0, to: roots.count, by: 8) {
                    jobs.append(Job(index: jobs.count, pageIndex: offset, pageID: id, pageName: name, pageTotal: pages.count,
                                    roots: roots, range: start..<min(start + 8, roots.count)))
                }
            } else {
                jobs.append(Job(index: jobs.count, pageIndex: offset, pageID: id, pageName: name, pageTotal: pages.count, roots: roots, range: nil))
            }
        }
        let checkpointStore = cacheDirectory.map { SyncCheckpointStore(downloadDirectory: $0) }
        let checkpoint = SyncCheckpoint(fileKey: fileKey, version: version, total: jobs.count)
        let coordinator = Coordinator(remainingRequests: remainingRequests, total: jobs.count, activity: activity,
                                      checkpointStore: checkpointStore, checkpoint: checkpoint)
        let transport = Transport(fetch: fetchNodes, fileKey: fileKey, cacheDirectory: cacheDirectory)
        let results = try await run(jobs: jobs, version: version, limit: min(8, max(1, maxConcurrentRequests)), transport: transport, coordinator: coordinator)

        // All network jobs are complete. Merge only here, in original page/root order.
        // Workers return immutable Data and never mutate the shared JSON dictionaries.
        var completePages: [[String: Any]] = []
        var allNodeIDs: Set<String> = [documentID]
        var jobCursor = 0
        for (offset, skeleton) in pages.enumerated() {
            try Task.checkCancellation()
            var page = skeleton
            var children: [[String: Any]] = []
            while jobCursor < jobs.count, jobs[jobCursor].pageIndex == offset {
                let job = jobs[jobCursor]
                let result = results[jobCursor]
                if result.isWholePage {
                    page = try requestedNode(from: result.parts[0].data, id: job.pageID, expectedType: "CANVAS", version: version, file: &file)
                } else {
                    let types = Dictionary(uniqueKeysWithValues: job.roots.map { ($0.id, $0.type) })
                    for part in result.parts {
                        let response = try object(part.data)
                        for id in part.ids {
                            children.append(try requestedNode(from: response, id: id, expectedType: types[id]!, version: version, file: &file))
                        }
                    }
                }
                jobCursor += 1
            }
            if !children.isEmpty { page["children"] = children }
            try requireSameRoots(page, skeleton: skeleton)
            try validateTree(page, depth: 1, seen: &allNodeIDs)
            completePages.append(page)
        }
        try Task.checkCancellation()
        document["children"] = completePages
        file["document"] = document
        if !scope.isAll {
            file["figmanFocusScope"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(scope))
            file["figmanScopeComplete"] = true
            file["wholefileComplete"] = false
        }
        let data = try JSONSerialization.data(withJSONObject: file)
        try Task.checkCancellation()
        await coordinator.complete()
        return data
    }

    private static func focusedPages(_ pages: [[String: Any]], scope: FileFocusScope) throws -> [[String: Any]] {
        guard !scope.isAll else { return pages }
        let pageIDs = Set(pages.compactMap(nodeID))
        let rootIDs = Set(pages.flatMap { ($0["children"] as? [[String: Any]] ?? []).compactMap(nodeID) })
        if let missing = scope.selectedPageIDs.subtracting(pageIDs).sorted().first ?? scope.selectedRootIDs.subtracting(rootIDs).sorted().first {
            throw FigmaFileLoadError.focusNodeMissing(missing)
        }
        return pages.compactMap { page in
            guard let id = nodeID(page) else { return nil }
            if scope.selectedPageIDs.contains(id) { return page }
            let children = (page["children"] as? [[String: Any]] ?? []).filter { nodeID($0).map(scope.selectedRootIDs.contains) ?? false }
            guard !children.isEmpty else { return nil }
            var skeleton = page
            skeleton["children"] = children
            return skeleton
        }
    }

    private struct Root: Sendable { let id: String; let type: String }
    private struct Job: Sendable {
        let index: Int
        let pageIndex: Int
        let pageID: String
        let pageName: String
        let pageTotal: Int
        let roots: [Root]
        let range: Range<Int>?
    }
    private struct Part: Sendable { let data: Data; let ids: [String] }
    private struct JobResult: Sendable { let index: Int; let isWholePage: Bool; let parts: [Part] }

    /// The actor is reentrant while awaiting the network; it does not serialize downloads.
    /// It keeps the internal test transport closure out of concurrent task captures.
    private actor Transport {
        let fetch: NodeFetcher
        let cache: NodeResponseCache?
        init(fetch: @escaping NodeFetcher, fileKey: String, cacheDirectory: URL?) {
            self.fetch = fetch
            self.cache = cacheDirectory.flatMap { fileKey.isEmpty ? nil : NodeResponseCache(directory: $0, fileKey: fileKey) }
        }
        func request(ids: [String], version: String, name: String, index: Int, total: Int) async throws -> Data {
            try await fetch(ids, version, name, index, total)
        }
        func cached(expected: [Root], version: String, pageRoots: [Root]? = nil) throws -> Data? {
            try Task.checkCancellation()
            guard let cache else { return nil }
            do {
                guard let data = try cache.read(expected: expected, version: version, pageRoots: pageRoots) else { return nil }
                try FigmaFileLoader.validateResponse(data, expected: expected, version: version, pageRoots: pageRoots)
                return data
            } catch is CancellationError { throw CancellationError() }
            catch { return nil } // A corrupt/inaccessible cache never replaces a fresh official response.
        }
        func hasRootCacheCandidate(_ roots: [Root], version: String) throws -> Bool {
            try Task.checkCancellation()
            do { return try cache?.hasRootCacheCandidate(roots, version: version) ?? false }
            catch is CancellationError { throw CancellationError() }
            catch { return false }
        }
        /// Call only immediately after validateResponse succeeds. Caching is optional;
        /// disk failure must not discard a valid design or expose the response in diagnostics.
        func storeValidated(_ data: Data, expected: [Root], version: String, pageRoots: [Root]? = nil) throws {
            try Task.checkCancellation()
            guard let cache else { return }
            do { try cache.write(data, expected: expected, version: version, pageRoots: pageRoots) }
            catch is CancellationError { throw CancellationError() }
            catch { /* A future attempt can fetch this batch again. */ }
        }
    }

    /// Contains only validated /nodes JSON, never credentials, headers, image exports,
    /// or an active WorkspaceState. The cache identity pins full depth and exact version.
    private struct NodeResponseCache {
        let directory: URL
        let fileKey: String

        private func location(expected: [Root], version: String, pageRoots: [Root]?) throws -> URL {
            var spec: [String: Any] = [
                "format": "figman-nodes-full-v1", "fileKey": fileKey, "version": version,
                "nodes": expected.sorted { $0.id < $1.id }.map { ["id": $0.id, "type": $0.type] }
            ]
            if let pageRoots { spec["pageRoots"] = pageRoots.map { ["id": $0.id, "type": $0.type] } }
            else { spec["pageRoots"] = NSNull() }
            let encoded = try JSONSerialization.data(withJSONObject: spec, options: .sortedKeys)
            let key = SHA256.hash(data: encoded).map { String(format: "%02x", $0) }.joined()
            return directory.appendingPathComponent(key).appendingPathExtension("json")
        }

        private func prepareDirectory(create: Bool) throws -> Bool {
            guard directory.isFileURL else { return false }
            let fm = FileManager.default
            if !fm.fileExists(atPath: directory.path) {
                guard create else { return false }
                try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            let attributes = try fm.attributesOfItem(atPath: directory.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory else { return false }
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            return true
        }

        func read(expected: [Root], version: String, pageRoots: [Root]?) throws -> Data? {
            guard try prepareDirectory(create: false) else { return nil }
            let url = try location(expected: expected, version: version, pageRoots: pageRoots)
            guard FileManager.default.fileExists(atPath: url.path) else {
                guard pageRoots == nil, !expected.contains(where: { $0.type == "CANVAS" }) else { return nil }
                let shards = NodeResponseCache(directory: directory.appendingPathComponent("roots"), fileKey: fileKey)
                guard directory.lastPathComponent != "roots" else { return nil }
                var combined: [String: Any] = [:]
                for root in expected {
                    guard let data = try shards.read(expected: [root], version: version, pageRoots: nil),
                          let node = (try FigmaFileLoader.object(data)["nodes"] as? [String: Any])?[root.id] else { return nil }
                    combined[root.id] = node
                }
                return try JSONSerialization.data(withJSONObject: ["version": version, "nodes": combined])
            }
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else { return nil }
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            let data = try Data(contentsOf: url)
            try Task.checkCancellation()
            return data
        }

        /// Routing hint only. Every candidate still passes the normal response/version/tree
        /// validation in loadBatch before it can contribute to a completed observation.
        func hasRootCacheCandidate(_ roots: [Root], version: String) throws -> Bool {
            guard try prepareDirectory(create: false) else { return false }
            let shards = NodeResponseCache(directory: directory.appendingPathComponent("roots"), fileKey: fileKey)
            guard try shards.prepareDirectory(create: false) else { return false }
            for root in roots {
                try Task.checkCancellation()
                let url = try shards.location(expected: [root], version: version, pageRoots: nil)
                if (try? FileManager.default.attributesOfItem(atPath: url.path)[.type]) as? FileAttributeType == .typeRegular { return true }
            }
            return false
        }

        func write(_ data: Data, expected: [Root], version: String, pageRoots: [Root]?) throws {
            guard try prepareDirectory(create: true) else { return }
            let source = try FigmaFileLoader.object(data)
            guard let nodes = source["nodes"] as? [String: Any] else { return }
            // Retain only requested source wrappers. Unused top-level response metadata
            // (including thumbnail URLs) does not belong in a resumable design cache.
            let selected = Dictionary(uniqueKeysWithValues: expected.compactMap { root in nodes[root.id].map { (root.id, $0) } })
            let body = try JSONSerialization.data(withJSONObject: ["version": version, "nodes": selected])
            try Task.checkCancellation()
            let target = try location(expected: expected, version: version, pageRoots: pageRoots)
            try body.write(to: target, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            if directory.lastPathComponent != "roots" {
                let shards = NodeResponseCache(directory: directory.appendingPathComponent("roots"), fileKey: fileKey)
                for root in expected {
                    guard let wrapper = nodes[root.id] as? [String: Any], let document = wrapper["document"] as? [String: Any] else { continue }
                    let children = root.type == "CANVAS" ? (document["children"] as? [[String: Any]] ?? []) : [document]
                    for child in children {
                        guard let id = FigmaFileLoader.nodeID(child), let type = FigmaFileLoader.nodeType(child) else { continue }
                        var part = wrapper; part["document"] = child
                        let data = try JSONSerialization.data(withJSONObject: ["version": version, "nodes": [id: part]])
                        try shards.write(data, expected: [Root(id: id, type: type)], version: version, pageRoots: nil)
                    }
                }
            }
        }
    }

    private actor Coordinator {
        var remainingRequests: Int
        let total: Int
        let activity: (@Sendable (Int, Int, Int, [String]) -> Void)?
        var revision = 0
        var completed = 0
        var active: [Int: String] = [:]
        var failure: Error?
        let checkpointStore: SyncCheckpointStore?
        var checkpoint: SyncCheckpoint

        init(remainingRequests: Int, total: Int, activity: (@Sendable (Int, Int, Int, [String]) -> Void)?, checkpointStore: SyncCheckpointStore?, checkpoint: SyncCheckpoint) {
            self.remainingRequests = remainingRequests; self.total = total; self.activity = activity
            self.checkpointStore = checkpointStore; self.checkpoint = checkpoint
        }
        func complete() { checkpoint.status = "complete"; checkpoint.completed = total; checkpoint.updatedAt = Date(); try? checkpointStore?.save(checkpoint) }
        func publish() {
            revision += 1
            activity?(revision, completed, total, active.keys.sorted().compactMap { active[$0] })
            checkpoint.completed = completed; checkpoint.updatedAt = Date()
            try? checkpointStore?.save(checkpoint)
        }
        func reserve(job: Int, name: String) throws {
            try Task.checkCancellation()
            if let failure { throw failure }
            guard remainingRequests > 0 else {
                let error = FigmaFileLoadError.requestBudgetExceeded
                stop(error)
                throw error
            }
            remainingRequests -= 1
            active[job] = name
            publish()
        }
        func finish(_ index: Int) {
            guard failure == nil else { return }
            active.removeValue(forKey: index)
            completed += 1
            publish()
        }
        func stop(_ error: Error) {
            if failure == nil {
                failure = error; checkpoint.status = "interrupted"
                if let api = error as? FigmaAPIError { checkpoint.errorCode = api.statusCode.map(String.init) ?? api.kind.rawValue }
                else if error is CancellationError { checkpoint.errorCode = "cancelled" }
                else { checkpoint.errorCode = "validation" }
            }
            active.removeAll()
            publish()
        }
        func canSchedule() -> Bool { failure == nil }
        func firstFailure() -> Error? { failure }
    }

    private static func run(jobs: [Job], version: String, limit: Int, transport: Transport, coordinator: Coordinator) async throws -> [JobResult] {
        await coordinator.publish()
        return try await withThrowingTaskGroup(of: JobResult.self) { group in
            var next = 0
            var results = [JobResult?](repeating: nil, count: jobs.count)
            func add(_ job: Job) {
                group.addTask {
                    do {
                        return try await perform(job: job, version: version, transport: transport, coordinator: coordinator)
                    } catch {
                        await coordinator.stop(error)
                        throw error
                    }
                }
            }
            for _ in 0..<min(limit, jobs.count) { add(jobs[next]); next += 1 }
            do {
                while let result = try await group.next() {
                    results[result.index] = result
                    await coordinator.finish(result.index)
                    try Task.checkCancellation()
                    if next < jobs.count, await coordinator.canSchedule() {
                        add(jobs[next]); next += 1
                    }
                }
                if let failure = await coordinator.firstFailure() { throw failure }
                return try results.map {
                    guard let result = $0 else { throw FigmaFileLoadError.incompleteManifest }
                    return result
                }
            } catch {
                await coordinator.stop(error)
                group.cancelAll()
                throw (await coordinator.firstFailure()) ?? error
            }
        }
    }

    private static func perform(job: Job, version: String, transport: Transport, coordinator: Coordinator) async throws -> JobResult {
        if let range = job.range {
            let parts = try await loadBatch(job: job, range: range, version: version, transport: transport, coordinator: coordinator)
            return JobResult(index: job.index, isWholePage: false, parts: parts)
        }
        let expected = [Root(id: job.pageID, type: "CANVAS")]
        if let data = try await transport.cached(expected: expected, version: version, pageRoots: job.roots) {
            return JobResult(index: job.index, isWholePage: true, parts: [Part(data: data, ids: [job.pageID])])
        }
        // Expanding selected roots to a small whole page should fetch only missing roots.
        // A page cache still wins above; a same-version shard is just a routing hint here.
        if try await transport.hasRootCacheCandidate(job.roots, version: version) {
            var parts: [Part] = []
            for start in stride(from: 0, to: job.roots.count, by: 8) {
                parts += try await loadBatch(job: job, range: start..<min(start + 8, job.roots.count), version: version, transport: transport, coordinator: coordinator)
            }
            return JobResult(index: job.index, isWholePage: false, parts: parts)
        }
        let data: Data?
        do {
            try await coordinator.reserve(job: job.index, name: job.pageName)
            data = try await transport.request(ids: [job.pageID], version: version, name: job.pageName, index: job.pageIndex + 1, total: job.pageTotal)
        } catch {
            try Task.checkCancellation()
            guard permitsPageSplit(error), !job.roots.isEmpty else { throw error }
            data = nil
        }
        if let data {
            try validateResponse(data, expected: expected, version: version, pageRoots: job.roots)
            try await transport.storeValidated(data, expected: expected, version: version, pageRoots: job.roots)
            return JobResult(index: job.index, isWholePage: true, parts: [Part(data: data, ids: [job.pageID])])
        }
        var parts: [Part] = []
        for start in stride(from: 0, to: job.roots.count, by: 8) {
            parts.append(contentsOf: try await loadBatch(job: job, range: start..<min(start + 8, job.roots.count), version: version, transport: transport, coordinator: coordinator))
        }
        return JobResult(index: job.index, isWholePage: false, parts: parts)
    }

    private static func validateResponse(_ data: Data, expected: [Root], version: String, pageRoots: [Root]? = nil) throws {
        let response = try object(data)
        var metadata: [String: Any] = [:]
        var seen = Set<String>()
        for root in expected {
            let node = try requestedNode(from: response, id: root.id, expectedType: root.type, version: version, file: &metadata)
            if let pageRoots {
                guard let children = node["children"] as? [[String: Any]], children.count == pageRoots.count else {
                    throw FigmaFileLoadError.inconsistentPage(root.id)
                }
                for (child, expectedChild) in zip(children, pageRoots) {
                    guard nodeID(child) == expectedChild.id, nodeType(child) == expectedChild.type else {
                        throw FigmaFileLoadError.inconsistentPage(root.id)
                    }
                }
            }
            try validateTree(node, depth: pageRoots == nil ? 2 : 1, seen: &seen)
        }
    }

    private static func reserveRequest(remaining: inout Int) throws {
        try Task.checkCancellation()
        guard remaining > 0 else { throw FigmaFileLoadError.requestBudgetExceeded }
        remaining -= 1
    }

    /// Subdivision stays within one worker; no nested task group can multiply concurrency.
    private static func loadBatch(job: Job, range: Range<Int>, version: String, transport: Transport, coordinator: Coordinator) async throws -> [Part] {
        let label = range.count == 1 ? "\(range.lowerBound + 1)" : "\(range.lowerBound + 1)–\(range.upperBound)"
        let name = L10n.tr("\(job.pageName) · 子项 \(label)/\(job.roots.count)", "\(job.pageName) · item \(label)/\(job.roots.count)")
        let ids = range.map { job.roots[$0].id }
        let expected = range.map { job.roots[$0] }
        if let data = try await transport.cached(expected: expected, version: version) { return [Part(data: data, ids: ids)] }
        if range.count > 1 {
            var cached: [Int: Data] = [:]
            for index in range {
                if let data = try await transport.cached(expected: [job.roots[index]], version: version) { cached[index] = data }
            }
            if !cached.isEmpty {
                var parts: [Part] = [], index = range.lowerBound
                while index < range.upperBound {
                    if let data = cached[index] { parts.append(Part(data: data, ids: [job.roots[index].id])); index += 1 }
                    else {
                        let start = index
                        while index < range.upperBound && cached[index] == nil { index += 1 }
                        parts += try await loadBatch(job: job, range: start..<index, version: version, transport: transport, coordinator: coordinator)
                    }
                }
                return parts
            }
        }
        try await coordinator.reserve(job: job.index, name: name)
        let data: Data
        do {
            data = try await transport.request(ids: ids, version: version, name: name, index: job.pageIndex + 1, total: job.pageTotal)
        } catch {
            try Task.checkCancellation()
            guard range.count > 1, permitsPageSplit(error) else { throw error }
            let middle = range.lowerBound + range.count / 2
            let first = try await loadBatch(job: job, range: range.lowerBound..<middle, version: version, transport: transport, coordinator: coordinator)
            let second = try await loadBatch(job: job, range: middle..<range.upperBound, version: version, transport: transport, coordinator: coordinator)
            return first + second
        }
        try validateResponse(data, expected: expected, version: version)
        try await transport.storeValidated(data, expected: expected, version: version)
        return [Part(data: data, ids: ids)]
    }

    private static func object(_ data: Data) throws -> [String: Any] {
        try Task.checkCancellation()
        guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw FigmaFileLoadError.incompleteManifest
        }
        try Task.checkCancellation()
        return value
    }

    private static func nodeID(_ node: [String: Any]) -> String? {
        guard let id = node["id"] as? String, !id.isEmpty else { return nil }
        return id
    }

    private static func nodeType(_ node: [String: Any]) -> String? {
        guard let type = node["type"] as? String, !type.isEmpty else { return nil }
        return type.uppercased()
    }

    private static func requestedNode(from data: Data, id: String, expectedType: String, version: String, file: inout [String: Any]) throws -> [String: Any] {
        let response = try object(data)
        return try requestedNode(from: response, id: id, expectedType: expectedType, version: version, file: &file)
    }

    private static func requestedNode(from response: [String: Any], id: String, expectedType: String, version: String, file: inout [String: Any]) throws -> [String: Any] {
        guard response["version"] as? String == version else { throw FigmaFileLoadError.versionMismatch }
        guard let nodes = response["nodes"] as? [String: Any],
              let wrapper = nodes[id] as? [String: Any],
              let document = wrapper["document"] as? [String: Any],
              nodeID(document) == id, nodeType(document) == expectedType else {
            throw FigmaFileLoadError.missingNode(id)
        }
        // These auxiliary registries can differ by query scope even at a fixed version.
        // They do not establish node coverage. Preserve the manifest/first value and report
        // one generic warning per registry without exposing entry names, IDs or raw values.
        for key in ["components", "componentSets", "styles"] {
            guard let supplied = wrapper[key] else { continue }
            guard let values = supplied as? [String: Any] else { throw FigmaFileLoadError.conflictingMetadata }
            var merged = file[key] as? [String: Any] ?? [:]
            for (entryID, value) in values {
                try Task.checkCancellation()
                if let previous = merged[entryID], !NSDictionary(dictionary: ["value": previous]).isEqual(to: ["value": value]) {
                    let title = ["components": L10n.tr("组件", "Components"), "componentSets": L10n.tr("组件集", "Component sets"), "styles": L10n.tr("样式", "Styles")][key]!
                    let warning = L10n.tr("分批读取的\(title)辅助目录存在差异，已保留页面目录或首次读取值；设计节点树仍按同一版本完整校验。", "The supplemental \(title) directory differs between batches. The page directory or first value was retained; the design node tree was fully validated against one version.")
                    var warnings = file["figmanImportWarnings"] as? [String] ?? []
                    if !warnings.contains(warning) { warnings.append(warning) }
                    file["figmanImportWarnings"] = warnings
                    continue
                }
                merged[entryID] = value
            }
            file[key] = merged
        }
        return document
    }

    private static func requireSameRoots(_ page: [String: Any], skeleton: [String: Any]) throws {
        let id = nodeID(skeleton) ?? "unknown"
        guard let actual = page["children"] as? [[String: Any]], let expected = skeleton["children"] as? [[String: Any]],
              actual.count == expected.count else { throw FigmaFileLoadError.inconsistentPage(id) }
        for (actualRoot, expectedRoot) in zip(actual, expected) {
            try Task.checkCancellation()
            guard nodeID(actualRoot) == nodeID(expectedRoot), nodeType(actualRoot) == nodeType(expectedRoot) else {
                throw FigmaFileLoadError.inconsistentPage(id)
            }
        }
    }

    private static let containerTypes: Set<String> = ["DOCUMENT", "CANVAS", "SECTION", "FRAME", "GROUP", "COMPONENT", "COMPONENT_SET", "INSTANCE", "BOOLEAN_OPERATION"]

    private static func validateTree(_ node: [String: Any], depth: Int, seen: inout Set<String>) throws {
        try Task.checkCancellation()
        guard let id = nodeID(node), let type = nodeType(node), depth < 512, seen.count < 1_000_000,
              seen.insert(id).inserted else { throw FigmaFileLoadError.incompleteTree(nodeID(node) ?? "unknown") }
        if let rawChildren = node["children"] {
            guard let children = rawChildren as? [[String: Any]] else { throw FigmaFileLoadError.incompleteTree(id) }
            for child in children {
                guard nodeType(child) != "DOCUMENT", nodeType(child) != "CANVAS" else { throw FigmaFileLoadError.incompleteTree(id) }
                try validateTree(child, depth: depth + 1, seen: &seen)
            }
        } else if containerTypes.contains(type) {
            throw FigmaFileLoadError.incompleteTree(id)
        }
    }

    private static func permitsPageSplit(_ error: Error) -> Bool {
        guard let apiError = error as? FigmaAPIError else { return false }
        switch apiError.kind {
        case .network:
            return apiError.networkCode == NSURLErrorTimedOut || apiError.networkCode == NSURLErrorNetworkConnectionLost
        case .http:
            return [413, 500, 502, 503, 504].contains(apiError.statusCode ?? 0)
        default:
            return false
        }
    }
}
