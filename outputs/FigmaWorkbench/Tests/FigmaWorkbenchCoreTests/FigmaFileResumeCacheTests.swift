import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class FigmaFileResumeCacheTests: XCTestCase {
    func testFailedLaterPageResumesValidatedEarlierPageAtSameVersion() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var firstCalls: [[String]] = []
        do {
            _ = try await FigmaFileLoader.load(fileKey: "CacheFixture", cacheDirectory: directory,
                fetchManifest: { try self.manifest() }, fetchNodes: { ids, version, _, _, _ in
                    firstCalls.append(ids)
                    if ids == ["2:0"] { throw FigmaAPIError(kind: .network, networkCode: NSURLErrorNotConnectedToInternet) }
                    return try self.response(ids, version: version)
                })
            XCTFail("Failed load must not return an active snapshot")
        } catch let error as FigmaAPIError { XCTAssertEqual(error.networkCode, NSURLErrorNotConnectedToInternet) }
        XCTAssertEqual(firstCalls, [["1:0"], ["2:0"]])
        XCTAssertEqual(try cacheFiles(directory).count, 1)

        var resumedCalls: [[String]] = []
        var manifests = 0
        let data = try await FigmaFileLoader.load(fileKey: "CacheFixture", cacheDirectory: directory,
            fetchManifest: { manifests += 1; return try self.manifest() }, fetchNodes: { ids, version, _, _, _ in
                resumedCalls.append(ids); return try self.response(ids, version: version)
            })
        XCTAssertEqual(manifests, 1, "A cached batch never bypasses the latest manifest/version check")
        XCTAssertEqual(resumedCalls, [["2:0"]])
        XCTAssertEqual(try pageIDs(data), ["1:0", "2:0"])
        XCTAssertEqual(try cacheFiles(directory).count, 2)

        // One request is reserved for the manifest; validated hits use no network budget.
        _ = try await FigmaFileLoader.load(requestBudget: 1, fileKey: "CacheFixture", cacheDirectory: directory,
            fetchManifest: { try self.manifest() }, fetchNodes: { _, _, _, _, _ in
                XCTFail("Both pages must resume without another node request"); return Data()
            })
    }

    func testChangedVersionAndDifferentFileNeverReusePriorBatches() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        for (fileKey, version) in [("CacheFixture", "v1"), ("CacheFixture", "v2"), ("OtherFixture", "v2")] {
            var calls = 0
            _ = try await FigmaFileLoader.load(fileKey: fileKey, cacheDirectory: directory,
                fetchManifest: { try self.manifest(version: version) }, fetchNodes: { ids, pinnedVersion, _, _, _ in
                    calls += 1
                    XCTAssertEqual(pinnedVersion, version)
                    return try self.response(ids, version: pinnedVersion)
                })
            XCTAssertEqual(calls, 2)
        }
        XCTAssertEqual(try cacheFiles(directory).count, 6)
    }

    func testCorruptWrongVersionMissingNodeAndTruncatedTreeCachesReturnToNetwork() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try await loadOnePage(cache: directory)
        var truncatedPage = page(1)
        truncatedPage["children"] = [["id": "1:10", "type": "SECTION"]]
        let corrupt: [Data] = [
            Data("not JSON".utf8),
            try response(["1:0"], version: "another-version"),
            try JSONSerialization.data(withJSONObject: ["version": "v1", "nodes": [:]]),
            try JSONSerialization.data(withJSONObject: ["version": "v1", "nodes": ["1:0": ["document": truncatedPage]]])
        ]
        for data in corrupt {
            for batch in try cacheFiles(directory) { try data.write(to: batch) }
            for shard in try cacheFiles(directory.appendingPathComponent("roots")) { try data.write(to: shard) }
            var calls = 0
            _ = try await loadOnePage(cache: directory) { calls += 1 }
            XCTAssertEqual(calls, 1, "Every cache read must revalidate coverage, version and complete tree")
        }
    }

    func testInvalidSuccessfulResponseIsNeverCached() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            _ = try await FigmaFileLoader.load(fileKey: "CacheFixture", cacheDirectory: directory,
                fetchManifest: { try self.manifest(numbers: [1]) }, fetchNodes: { _, _, _, _, _ in
                    try JSONSerialization.data(withJSONObject: ["version": "v1", "nodes": [:]])
                })
            XCTFail("Missing successful response must be rejected")
        } catch let error as FigmaFileLoadError { XCTAssertEqual(error, .missingNode("1:0")) }
        XCTAssertTrue(try cacheFiles(directory).isEmpty)
    }

    func testCancellationRetainsOnlyPreviouslyCompletedBatch() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            _ = try await FigmaFileLoader.load(fileKey: "CacheFixture", cacheDirectory: directory,
                fetchManifest: { try self.manifest() }, fetchNodes: { ids, version, _, _, _ in
                    if ids == ["2:0"] { throw CancellationError() }
                    return try self.response(ids, version: version)
                })
            XCTFail("Cancellation must propagate")
        } catch is CancellationError { }
        XCTAssertEqual(try cacheFiles(directory).count, 1)
        var requests: [[String]] = []
        _ = try await FigmaFileLoader.load(fileKey: "CacheFixture", cacheDirectory: directory,
            fetchManifest: { try self.manifest() }, fetchNodes: { ids, version, _, _, _ in
                requests.append(ids); return try self.response(ids, version: version)
            })
        XCTAssertEqual(requests, [["2:0"]])
    }

    func testSelectedRootsResumeWithoutUnselectedWrappersOrTopLevelURLs() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let scope = FileFocusScope.selected(pageIDs: [], rootIDs: ["1:10"])
        _ = try await FigmaFileLoader.load(scope: scope, fileKey: "CacheFixture", cacheDirectory: directory,
            fetchManifest: { try self.manifest() }, fetchNodes: { ids, version, _, _, _ in
                XCTAssertEqual(ids, ["1:10"])
                return try JSONSerialization.data(withJSONObject: ["version": version,
                    "thumbnailUrl": "https://example.invalid/temporary-render-do-not-persist",
                    "nodes": ["1:10": ["document": self.section(1)], "unrequested": ["document": self.page(2)]]])
            })
        let file = try XCTUnwrap(cacheFiles(directory).first)
        let cached = try Data(contentsOf: file)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: cached) as? [String: Any])
        XCTAssertNil(object["thumbnailUrl"])
        XCTAssertEqual(Set((object["nodes"] as? [String: Any] ?? [:]).keys), ["1:10"])
        XCTAssertFalse(String(data: cached, encoding: .utf8)!.contains("temporary-render"))
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let result = try await FigmaFileLoader.load(requestBudget: 1, scope: scope, fileKey: "CacheFixture", cacheDirectory: directory,
            fetchManifest: { try self.manifest() }, fetchNodes: { _, _, _, _, _ in XCTFail("Selected batch should resume"); return Data() })
        XCTAssertEqual(try pageIDs(result), ["1:0"])
    }

    func testCacheDirectorySymlinkIsNotFollowed() async throws {
        let base = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let target = base.appendingPathComponent("target", isDirectory: true)
        let link = base.appendingPathComponent("cache", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        _ = try await loadOnePage(cache: link)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)
    }

    private func loadOnePage(cache: URL, onFetch: @escaping () -> Void = {}) async throws -> Data {
        try await FigmaFileLoader.load(fileKey: "CacheFixture", cacheDirectory: cache,
            fetchManifest: { try self.manifest(numbers: [1]) }, fetchNodes: { ids, version, _, _, _ in
                onFetch(); return try self.response(ids, version: version)
            })
    }
    func testConflictPersistsProgressAndResumeValidatesVersion() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            _ = try await FigmaFileLoader.load(fileKey: "ConflictFixture", cacheDirectory: directory,
                fetchManifest: { try self.manifest() }, fetchNodes: { ids, version, _, _, _ in
                    if ids == ["2:0"] { throw FigmaAPIError(kind: .conflict, statusCode: 409) }
                    return try self.response(ids, version: version)
                })
            XCTFail("Conflict must interrupt")
        } catch let error as FigmaAPIError { XCTAssertEqual(error.kind, .conflict) }
        let checkpoint = try XCTUnwrap(SyncCheckpointStore(downloadDirectory: directory).pending().first)
        XCTAssertEqual(checkpoint.completed, 1)
        XCTAssertEqual(checkpoint.errorCode, "409")
        XCTAssertEqual(checkpoint.version, "v1")
        var requests = 0
        _ = try await FigmaFileLoader.load(fileKey: "ConflictFixture", cacheDirectory: directory,
            fetchManifest: { try self.manifest(version: "v2") }, fetchNodes: { ids, version, _, _, _ in
                requests += 1; return try self.response(ids, version: version)
            })
        XCTAssertEqual(requests, 2, "A newer remote version cannot reuse old completed batches")
        XCTAssertTrue(try SyncCheckpointStore(downloadDirectory: directory).pending().isEmpty)
    }

    func testOverlappingGroupUsesCachedRootWithoutDownloadingItAgain() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try await FigmaFileLoader.load(fileKey: "SharedFixture", cacheDirectory: directory,
            fetchManifest: { try self.manifest() }, fetchNodes: { ids, version, _, _, _ in try self.response(ids, version: version) })
        let data = try await FigmaFileLoader.load(scope: .selected(pageIDs: [], rootIDs: ["1:10", "2:10"]),
            fileKey: "SharedFixture", cacheDirectory: directory, fetchManifest: { try self.manifest() },
            fetchNodes: { _, _, _, _, _ in XCTFail("Existing page-direct roots should be reused across groups"); return Data() })
        XCTAssertEqual(try pageIDs(data), ["1:0", "2:0"])
    }

    func testExpandingRootsToSmallWholePageDownloadsOnlyMissingRoots() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try await FigmaFileLoader.load(scope: .selected(pageIDs: [], rootIDs: ["1:10"]),
            fileKey: "ExpansionFixture", cacheDirectory: directory, fetchManifest: { try self.twoRootManifest() },
            fetchNodes: { ids, version, _, _, _ in try self.response(ids, version: version) })
        var requested: [[String]] = []
        let result = try await FigmaFileLoader.load(scope: .selected(pageIDs: ["1:0"], rootIDs: []),
            fileKey: "ExpansionFixture", cacheDirectory: directory, fetchManifest: { try self.twoRootManifest() },
            fetchNodes: { ids, version, _, _, _ in
                requested.append(ids)
                return try self.response(ids, version: version)
            })
        XCTAssertEqual(requested, [["2:10"]], "The previously read root must not be downloaded again")
        XCTAssertEqual(try pageIDs(result), ["1:0"])
        _ = try await FigmaFileLoader.load(requestBudget: 1, scope: .selected(pageIDs: ["1:0"], rootIDs: []),
            fileKey: "ExpansionFixture", cacheDirectory: directory, fetchManifest: { try self.twoRootManifest() },
            fetchNodes: { _, _, _, _, _ in XCTFail("A complete set of same-version roots requires no node requests"); return Data() })
    }

    func testExpansionNeverReusesRootsFromAnOlderVersion() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try await FigmaFileLoader.load(scope: .selected(pageIDs: [], rootIDs: ["1:10"]),
            fileKey: "ExpansionFixture", cacheDirectory: directory, fetchManifest: { try self.twoRootManifest() },
            fetchNodes: { ids, version, _, _, _ in try self.response(ids, version: version) })
        var requested: [[String]] = []
        _ = try await FigmaFileLoader.load(scope: .selected(pageIDs: ["1:0"], rootIDs: []),
            fileKey: "ExpansionFixture", cacheDirectory: directory, fetchManifest: { try self.twoRootManifest(version: "v2") },
            fetchNodes: { ids, version, _, _, _ in
                requested.append(ids); XCTAssertEqual(version, "v2")
                var page = self.page(1); page["children"] = [self.section(1), self.section(2)]
                return try JSONSerialization.data(withJSONObject: ["version": version, "nodes": ["1:0": ["document": page]]])
            })
        XCTAssertEqual(requested, [["1:0"]])
    }

    private func twoRootManifest(version: String = "v1") throws -> Data {
        var page = page(1)
        page["children"] = [1, 2].map { number -> [String: Any] in
            var root = section(number); root.removeValue(forKey: "children"); return root
        }
        return try JSONSerialization.data(withJSONObject: ["name": "Expansion fixture", "version": version,
            "document": ["id": "0:0", "type": "DOCUMENT", "children": [page]]])
    }

    private func temporaryDirectory() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("figman-resume-test-\(UUID().uuidString)", isDirectory: true) }
    private func cacheFiles(_ directory: URL) throws -> [URL] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
    }
    private func section(_ number: Int) -> [String: Any] {
        ["id": "\(number):10", "type": "SECTION", "name": "Section \(number)", "children": [
            ["id": "\(number):11", "type": "FRAME", "name": "Screen \(number)", "children": []] as [String: Any]]]
    }
    private func page(_ number: Int) -> [String: Any] {
        ["id": "\(number):0", "type": "CANVAS", "name": "Page \(number)", "children": [section(number)]]
    }
    private func manifest(version: String = "v1", numbers: [Int] = [1, 2]) throws -> Data {
        let pages = numbers.map { number -> [String: Any] in
            var result = page(number)
            var root = section(number); root.removeValue(forKey: "children")
            result["children"] = [root]
            return result
        }
        return try JSONSerialization.data(withJSONObject: ["name": "Cache fixture", "version": version,
            "document": ["id": "0:0", "type": "DOCUMENT", "children": pages]])
    }
    private func response(_ ids: [String], version: String) throws -> Data {
        let nodes = Dictionary(uniqueKeysWithValues: ids.map { id in
            let number = id.hasPrefix("1:") ? 1 : 2
            return (id, ["document": id.hasSuffix(":0") ? page(number) : section(number)])
        })
        return try JSONSerialization.data(withJSONObject: ["version": version, "nodes": nodes])
    }
    private func pageIDs(_ data: Data) throws -> [String] {
        let file = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let document = try XCTUnwrap(file["document"] as? [String: Any])
        let pages = try XCTUnwrap(document["children"] as? [[String: Any]])
        return pages.compactMap { $0["id"] as? String }
    }
}
