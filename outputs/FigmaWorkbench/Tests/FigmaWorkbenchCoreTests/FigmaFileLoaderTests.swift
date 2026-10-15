import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class FigmaFileLoaderTests: XCTestCase {
    func testFixedVersionPagesPreserveOrderHiddenLooseNodesAndImportHashes() async throws {
        let pages = Self.pages()
        var calls: [String] = []
        let data = try await FigmaFileLoader.load(fetchManifest: {
            try Self.manifest(pages)
        }, fetchNodes: { ids, version, name, index, total in
            XCTAssertEqual(version, "revisionA")
            XCTAssertEqual(total, 2)
            XCTAssertEqual(ids.count, 1)
            XCTAssertEqual(name, pages[index - 1]["name"] as? String)
            XCTAssertEqual(ids[0], pages[index - 1]["id"] as? String)
            calls.append(ids[0])
            return try Self.response(pages[index - 1], registries: ["components": ["component-ref": ["key": "component-key", "name": "Shared component"]]])
        })
        XCTAssertEqual(calls, ["page-a", "page-b"])
        let source = URL(string: "https://www.figma.com/design/SyntheticFile/")!
        let actual = try Importer.importData(data, sourceURL: source)
        let expected = try Importer.importData(Self.fullFile(pages), sourceURL: source)
        XCTAssertTrue(actual.isComplete)
        XCTAssertEqual(actual.version, "revisionA")
        XCTAssertEqual(actual.nodes.map(\.id), expected.nodes.map(\.id))
        XCTAssertEqual(actual.nodes.map(\.subtreeHash), expected.nodes.map(\.subtreeHash), "Splitting must preserve hierarchy, relative coordinates and all content hashes")
        XCTAssertEqual(actual.nodes.first { $0.id == "hidden-frame" }?.properties["visible"], "false")
        XCTAssertEqual(actual.nodes.first { $0.id == "loose-text" }?.properties["characters"], "Loose material outside sections")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNotNil((object["components"] as? [String: Any])?["component-ref"])
        XCTAssertEqual(object["customFileProperty"] as? String, "preserved")
    }

    func testPageFallbackFetchesEveryRootIncludingLeafAndKeepsOriginalOrder() async throws {
        let page = Self.pages()[0]
        let roots = page["children"] as! [[String: Any]]
        let failures: [FigmaAPIError] = [
            .init(kind: .network, networkCode: NSURLErrorTimedOut),
            .init(kind: .network, networkCode: NSURLErrorNetworkConnectionLost)
        ] + [413, 500, 502, 503, 504].map { .init(kind: .http, statusCode: $0) }
        for failure in failures {
            var calls: [String] = []
            let data = try await FigmaFileLoader.load(fetchManifest: {
                try Self.manifest([page])
            }, fetchNodes: { ids, version, _, index, total in
                XCTAssertEqual(version, "revisionA")
                XCTAssertEqual(index, 1)
                XCTAssertEqual(total, 1)
                calls.append(ids.joined(separator: ","))
                if ids[0] == "page-a" { throw failure }
                return try Self.batchResponse(try ids.map { id in try XCTUnwrap(roots.first { $0["id"] as? String == id }) })
            })
            XCTAssertEqual(calls, ["page-a", "section-a,loose-text"], "Leaf TEXT still requires a full node request within the batch")
            let snapshot = try Importer.importData(data, sourceURL: URL(string: "https://www.figma.com/design/SyntheticFile/")!)
            XCTAssertTrue(snapshot.isComplete)
            XCTAssertEqual(snapshot.nodes.first { $0.id == "page-a" }?.children, ["section-a", "loose-text"])
            XCTAssertTrue(snapshot.nodes.contains { $0.id == "hidden-frame" })
        }
    }

    func testAuthorizationRateLimitAndOfflineErrorsNeverTriggerMoreRequests() async throws {
        let failures: [FigmaAPIError] = [
            .init(kind: .unauthorized, statusCode: 401), .init(kind: .forbidden, statusCode: 403),
            .init(kind: .rateLimited, statusCode: 429, retryAfter: "120"),
            .init(kind: .network, networkCode: NSURLErrorNotConnectedToInternet),
            .init(kind: .notFound, statusCode: 404)
        ]
        for expected in failures {
            var count = 0
            do {
                _ = try await FigmaFileLoader.load(fetchManifest: { try Self.manifest(Self.pages()) }, fetchNodes: { _, _, _, _, _ in
                    count += 1
                    throw expected
                })
                XCTFail("A failure cannot return a partially assembled file")
            } catch let actual as FigmaAPIError {
                XCTAssertEqual(actual, expected)
            }
            XCTAssertEqual(count, 1)
        }
    }

    func testVersionMissingOrChangedRejectsResponseWithoutPageFallback() async throws {
        for returnedVersion in [nil, "revisionB"] as [String?] {
            var count = 0
            do {
                _ = try await FigmaFileLoader.load(fetchManifest: { try Self.manifest(Self.pages()) }, fetchNodes: { _, requestedVersion, _, _, _ in
                    count += 1
                    XCTAssertEqual(requestedVersion, "revisionA")
                    return try Self.response(Self.pages()[0], version: returnedVersion)
                })
                XCTFail("Mixed or unidentifiable versions are not a complete file")
            } catch let error as FigmaFileLoadError {
                XCTAssertEqual(error, .versionMismatch)
            }
            XCTAssertEqual(count, 1)
        }
    }

    func testNullMissingWrongNodeAndTruncatedContainerCannotLookComplete() async throws {
        let page = Self.pages()[0]
        var wrongID = page; wrongID["id"] = "another-page"
        var wrongType = page; wrongType["type"] = "FRAME"
        var truncated = page
        var roots = page["children"] as! [[String: Any]]
        roots[0].removeValue(forKey: "children")
        truncated["children"] = roots
        let responses: [([String: Any], FigmaFileLoadError)] = [
            (["version": "revisionA", "nodes": ["page-a": NSNull()]], .missingNode("page-a")),
            (["version": "revisionA", "nodes": [:]], .missingNode("page-a")),
            (["version": "revisionA", "nodes": ["page-a": ["document": wrongID]]], .missingNode("page-a")),
            (["version": "revisionA", "nodes": ["page-a": ["document": wrongType]]], .missingNode("page-a")),
            (["version": "revisionA", "nodes": ["page-a": ["document": truncated]]], .incompleteTree("section-a"))
        ]
        for (response, expected) in responses {
            var count = 0
            do {
                _ = try await FigmaFileLoader.load(fetchManifest: { try Self.manifest([page]) }, fetchNodes: { _, _, _, _, _ in
                    count += 1
                    return try JSONSerialization.data(withJSONObject: response)
                })
                XCTFail("Malformed page data must never be promoted to complete")
            } catch let error as FigmaFileLoadError {
                XCTAssertEqual(error, expected)
            }
            XCTAssertEqual(count, 1, "Invalid successful responses must not be hidden by another request")
        }
    }

    func testChangedPageRootOrderOrMissingRootFailsCoverageCheck() async throws {
        let page = Self.pages()[0]
        let roots = page["children"] as! [[String: Any]]
        for changed in [Array(roots.reversed()), Array(roots.dropLast())] {
            var responsePage = page
            responsePage["children"] = changed
            do {
                _ = try await FigmaFileLoader.load(fetchManifest: { try Self.manifest([page]) }, fetchNodes: { _, _, _, _, _ in
                    try Self.response(responsePage)
                })
                XCTFail("The fixed-version manifest is a coverage contract")
            } catch let error as FigmaFileLoadError {
                XCTAssertEqual(error, .inconsistentPage("page-a"))
            }
        }
    }

    func testFailedLaterPageOrFallbackRootDoesNotReturnEarlierSuccess() async throws {
        var calls: [String] = []
        do {
            _ = try await FigmaFileLoader.load(fetchManifest: { try Self.manifest(Self.pages()) }, fetchNodes: { ids, _, _, _, _ in
                calls.append(ids[0])
                if ids[0] == "page-a" { return try Self.response(Self.pages()[0]) }
                throw FigmaAPIError(kind: .forbidden, statusCode: 403)
            })
            XCTFail("A successful first page is not a successful file")
        } catch let error as FigmaAPIError {
            XCTAssertEqual(error.kind, .forbidden)
        }
        XCTAssertEqual(calls, ["page-a", "page-b"])

        calls = []
        let page = Self.pages()[0]
        let roots = page["children"] as! [[String: Any]]
        do {
            _ = try await FigmaFileLoader.load(fetchManifest: { try Self.manifest([page]) }, fetchNodes: { ids, _, _, _, _ in
                calls.append(ids.joined(separator: ","))
                if ids[0] == "page-a" { throw FigmaAPIError(kind: .network, networkCode: NSURLErrorTimedOut) }
                return try JSONSerialization.data(withJSONObject: ["version": "revisionA", "nodes": [
                    "section-a": ["document": roots[0]], "loose-text": NSNull()
                ]])
            })
            XCTFail("A missing leaf must not be filled from the shallow manifest")
        } catch let error as FigmaFileLoadError {
            XCTAssertEqual(error, .missingNode("loose-text"))
        }
        XCTAssertEqual(calls, ["page-a", "section-a,loose-text"])
    }

    func testLargePageSkipsWholePageAndBatchesEightRootsWithRealRangeProgress() async throws {
        let page = Self.largePage()
        let roots = page["children"] as! [[String: Any]]
        var sizes: [Int] = []
        var names: [String] = []
        let data = try await FigmaFileLoader.load(fetchManifest: { try Self.manifest([page]) }, fetchNodes: { ids, version, name, index, total in
            XCTAssertEqual(version, "revisionA")
            XCTAssertEqual(index, 1)
            XCTAssertEqual(total, 1)
            XCTAssertFalse(ids.contains("large-page"), "Large manifests should bypass the expensive whole-page request")
            sizes.append(ids.count)
            names.append(name)
            let requested = roots.filter { ids.contains($0["id"] as! String) }
            var response = try XCTUnwrap(JSONSerialization.jsonObject(with: Self.batchResponse(requested)) as? [String: Any])
            var nodes = response["nodes"] as! [String: Any]
            nodes["unrequested-extra"] = NSNull()
            response["nodes"] = nodes
            return try JSONSerialization.data(withJSONObject: response)
        })
        XCTAssertEqual(sizes, [8, 8, 8, 1])
        XCTAssertEqual(names, ["Large page · 子项 1–8/25", "Large page · 子项 9–16/25", "Large page · 子项 17–24/25", "Large page · 子项 25/25"])
        let source = URL(string: "https://www.figma.com/design/SyntheticFile/")!
        let actual = try Importer.importData(data, sourceURL: source)
        let expected = try Importer.importData(Self.fullFile([page]), sourceURL: source)
        XCTAssertTrue(actual.isComplete)
        XCTAssertEqual(actual.nodes.map(\.id), expected.nodes.map(\.id))
        XCTAssertEqual(actual.nodes.map(\.subtreeHash), expected.nodes.map(\.subtreeHash))
        XCTAssertEqual(actual.nodes.first { $0.id == "root-0" }?.properties["visible"], "false")
        XCTAssertFalse(actual.nodes.contains { $0.id == "unrequested-extra" })
    }

    func testBatchSplitsOnlyOnEligibleFailureAndReturnsAllRootsInOrder() async throws {
        let page = Self.largePage()
        let roots = page["children"] as! [[String: Any]]
        var sizes: [Int] = []
        let data = try await FigmaFileLoader.load(fetchManifest: { try Self.manifest([page]) }, fetchNodes: { ids, _, _, _, _ in
            sizes.append(ids.count)
            if ids.count > 2 { throw FigmaAPIError(kind: .http, statusCode: 502) }
            return try Self.batchResponse(roots.filter { ids.contains($0["id"] as! String) })
        })
        XCTAssertEqual(Array(sizes.prefix(7)), [8, 4, 2, 2, 4, 2, 2])
        let snapshot = try Importer.importData(data, sourceURL: URL(string: "https://www.figma.com/design/SyntheticFile/")!)
        XCTAssertTrue(snapshot.isComplete)
        XCTAssertEqual(snapshot.nodes.first { $0.id == "large-page" }?.children, roots.map { $0["id"] as! String })
    }

    func testSplitFailureAtSingleRootStopsWithoutRetryOrPartialSuccess() async throws {
        let page = Self.largePage()
        let roots = page["children"] as! [[String: Any]]
        var calls: [[String]] = []
        do {
            _ = try await FigmaFileLoader.load(fetchManifest: { try Self.manifest([page]) }, fetchNodes: { ids, _, _, _, _ in
                calls.append(ids)
                if ids.count > 1 { throw FigmaAPIError(kind: .network, networkCode: NSURLErrorTimedOut) }
                if ids == ["root-1"] { throw FigmaAPIError(kind: .network, networkCode: NSURLErrorNetworkConnectionLost) }
                return try Self.batchResponse(roots.filter { ids.contains($0["id"] as! String) })
            })
            XCTFail("A successful root before a failed sibling is not a complete file")
        } catch let error as FigmaAPIError {
            XCTAssertEqual(error.networkCode, NSURLErrorNetworkConnectionLost)
        }
        XCTAssertEqual(calls.map(\.count), [8, 4, 2, 1, 1])
        XCTAssertEqual(calls.filter { $0 == ["root-1"] }.count, 1, "Never retry a failing single-root subtree")
    }

    func testLargeBatchAuthorizationAndRateLimitsDoNotSplitAndBudgetStopsFurtherRequests() async throws {
        let page = Self.largePage()
        for failure in [FigmaAPIError(kind: .unauthorized, statusCode: 401), .init(kind: .forbidden, statusCode: 403), .init(kind: .rateLimited, statusCode: 429)] {
            var count = 0
            do {
                _ = try await FigmaFileLoader.load(fetchManifest: { try Self.manifest([page]) }, fetchNodes: { ids, _, _, _, _ in
                    count += 1
                    XCTAssertEqual(ids.count, 8)
                    throw failure
                })
                XCTFail("Authorization and rate-limit failures cannot trigger a smaller batch")
            } catch let error as FigmaAPIError {
                XCTAssertEqual(error, failure)
            }
            XCTAssertEqual(count, 1)
        }
        var count = 0
        do {
            _ = try await FigmaFileLoader.load(requestBudget: 2, fetchManifest: { try Self.manifest([page]) }, fetchNodes: { ids, _, _, _, _ in
                count += 1
                return try Self.batchResponse((page["children"] as! [[String: Any]]).filter { ids.contains($0["id"] as! String) })
            })
            XCTFail("Exhausted request budget cannot return the first successful batch as complete")
        } catch let error as FigmaFileLoadError {
            XCTAssertEqual(error, .requestBudgetExceeded)
        }
        XCTAssertEqual(count, 1, "The manifest and first batch consume the two-request budget")
    }

    func testCancellationAfterDownloadStopsBeforeReturningOrFetchingNextPage() async throws {
        let operation = Task {
            try await FigmaFileLoader.load(fetchManifest: { try Self.manifest(Self.pages()) }, fetchNodes: { ids, _, _, _, _ in
                XCTAssertEqual(ids, ["page-a"], "Cancellation must prevent the next page request")
                withUnsafeCurrentTask { $0?.cancel() }
                return try Self.response(Self.pages()[0])
            })
        }
        do {
            _ = try await operation.value
            XCTFail("Cancellation must never return an assembled successful file")
        } catch is CancellationError {
            // Expected. Parent XCTest task remains unaffected.
        }
    }

    func testFourRealDownloadsOverlapAndOversizedLimitClampsToEightWithOrderedMerge() async throws {
        let page = Self.largePage(count: 73)
        let roots = page["children"] as! [[String: Any]]
        for (requested, expectedPeak) in [(4, 4), (100, 8)] {
            let probe = LoaderConcurrencyProbe(firstWave: expectedPeak)
            let activities = LoaderActivityRecorder()
            let data = try await FigmaFileLoader.load(maxConcurrentRequests: requested, activity: { revision, completed, total, names in
                activities.append(revision: revision, completed: completed, total: total, names: names)
            }, fetchManifest: { try Self.manifest([page]) }, fetchNodes: { ids, _, _, _, _ in
                let documents = roots.filter { ids.contains($0["id"] as! String) }
                let response = try Self.batchResponse(documents, registries: ["components": ["scoped-component": ["name": ids[0]]]])
                return try await probe.request(id: ids[0], data: response)
            })
            let observed = await probe.state()
            XCTAssertEqual(observed.peak, expectedPeak, "Requests must actually overlap without exceeding the configured whole-file limit")
            XCTAssertEqual(observed.started.count, 10)
            XCTAssertNotEqual(observed.finished.first, "root-0", "The deliberately delayed first job must finish out of order")
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(((object["components"] as? [String: Any])?["scoped-component"] as? [String: Any])?["name"] as? String, "root-0", "Auxiliary metadata follows original source order, not download completion order")
            let source = URL(string: "https://www.figma.com/design/SyntheticFile/")!
            let snapshot = try Importer.importData(data, sourceURL: source)
            let expected = try Importer.importData(Self.fullFile([page]), sourceURL: source)
            XCTAssertTrue(snapshot.isComplete)
            XCTAssertEqual(snapshot.nodes.map(\.id), expected.nodes.map(\.id))
            XCTAssertEqual(snapshot.nodes.map(\.subtreeHash), expected.nodes.map(\.subtreeHash))
            let updates = activities.values
            XCTAssertEqual(updates.first?.completed, 0)
            XCTAssertEqual(updates.last?.completed, 10)
            XCTAssertEqual(updates.last?.total, 10)
            XCTAssertEqual(updates.last?.names, [])
            XCTAssertTrue(updates.allSatisfy { $0.names.count <= expectedPeak })
            XCTAssertEqual(updates.map(\.completed), updates.map(\.completed).sorted(), "Completion is a monotonic job count, not a page index")
            XCTAssertEqual(updates.map(\.revision), Array(1..<(updates.count + 1)), "Every activity transition has a distinct monotonic UI revision")
        }
    }

    func testConcurrentRateLimitCancelsSiblingsAndNeverSchedulesNextWave() async throws {
        let page = Self.largePage(count: 73)
        let roots = page["children"] as! [[String: Any]]
        let probe = LoaderConcurrencyProbe(firstWave: 4, failFirst: true)
        let activities = LoaderActivityRecorder()
        do {
            _ = try await FigmaFileLoader.load(maxConcurrentRequests: 4, activity: { revision, completed, total, names in
                activities.append(revision: revision, completed: completed, total: total, names: names)
            }, fetchManifest: { try Self.manifest([page]) }, fetchNodes: { ids, _, _, _, _ in
                try await probe.request(id: ids[0], data: Self.batchResponse(roots.filter { ids.contains($0["id"] as! String) }))
            })
            XCTFail("A concurrent failure must never return successful sibling batches as a partial file")
        } catch let error as FigmaAPIError {
            XCTAssertEqual(error.kind, .rateLimited, "Sibling cancellation must not hide the original rate-limit error")
        }
        let observed = await probe.state()
        XCTAssertEqual(observed.peak, 4)
        XCTAssertEqual(Set(observed.started), Set(["root-0", "root-8", "root-16", "root-24"]))
        XCTAssertEqual(observed.cancelled.count, 3)
        XCTAssertTrue(observed.finished.isEmpty)
        XCTAssertEqual(activities.values.last?.names, [])
        XCTAssertEqual(activities.values.last?.completed, 0)
    }

    func testConcurrentWorkersShareOneRequestBudget() async throws {
        let page = Self.largePage(count: 73)
        let roots = page["children"] as! [[String: Any]]
        let probe = LoaderConcurrencyProbe(firstWave: 1)
        do {
            _ = try await FigmaFileLoader.load(requestBudget: 4, maxConcurrentRequests: 8,
                                               fetchManifest: { try Self.manifest([page]) }, fetchNodes: { ids, _, _, _, _ in
                try await probe.request(id: ids[0], data: Self.batchResponse(roots.filter { ids.contains($0["id"] as! String) }))
            })
            XCTFail("A global budget cannot be multiplied by the number of workers")
        } catch let error as FigmaFileLoadError {
            XCTAssertEqual(error, .requestBudgetExceeded)
        }
        let observed = await probe.state()
        XCTAssertLessThanOrEqual(observed.started.count, 3, "Manifest plus at most three node requests consume the four-request budget")
    }

    func testDuplicateDescendantAcrossPagesIsRejectedButAuxiliaryConflictsAreWarnings() async throws {
        let pages = Self.pages()
        var secondPage = pages[1]
        var group = (secondPage["children"] as! [[String: Any]])[0]
        group["children"] = [["id": "inner-text", "name": "Duplicate", "type": "TEXT", "characters": "Repeated identifier"]]
        secondPage["children"] = [group]
        do {
            _ = try await FigmaFileLoader.load(fetchManifest: { try Self.manifest(pages) }, fetchNodes: { _, _, _, index, _ in
                try Self.response(index == 1 ? pages[0] : secondPage)
            })
            XCTFail("Duplicate IDs must not overwrite nodes from an earlier page")
        } catch let error as FigmaFileLoadError {
            XCTAssertEqual(error, .incompleteTree("inner-text"))
        }

        let data = try await FigmaFileLoader.load(fetchManifest: {
            var manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: Self.manifest(pages)) as? [String: Any])
            manifest["styles"] = ["same-style": ["name": "Manifest style"]]
            return try JSONSerialization.data(withJSONObject: manifest)
        }, fetchNodes: { _, _, _, index, _ in
            try Self.response(pages[index - 1], registries: [
                "styles": ["same-style": ["name": "Scoped style \(index)"]],
                "components": ["same-component": ["name": "Scoped component \(index)"]],
                "componentSets": ["same-set": ["name": "Scoped set \(index)"]]
            ])
        })
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let warnings = try XCTUnwrap(object["figmanImportWarnings"] as? [String])
        XCTAssertEqual(warnings.count, 3, "Repeated conflicts are deduplicated per auxiliary registry")
        XCTAssertFalse(warnings.joined().contains("same-style"))
        XCTAssertFalse(warnings.joined().contains("Scoped"), "Warnings must not include raw registry values")
        XCTAssertEqual(((object["styles"] as? [String: Any])?["same-style"] as? [String: Any])?["name"] as? String, "Manifest style")
        XCTAssertEqual(((object["components"] as? [String: Any])?["same-component"] as? [String: Any])?["name"] as? String, "Scoped component 1")
        XCTAssertEqual(((object["componentSets"] as? [String: Any])?["same-set"] as? [String: Any])?["name"] as? String, "Scoped set 1")
        let source = URL(string: "https://www.figma.com/design/SyntheticFile/")!
        let actual = try Importer.importData(data, sourceURL: source)
        let expected = try Importer.importData(Self.fullFile(pages), sourceURL: source)
        XCTAssertTrue(actual.isComplete)
        XCTAssertEqual(actual.nodes.map(\.id), expected.nodes.map(\.id))
        XCTAssertEqual(actual.nodes.map(\.subtreeHash), expected.nodes.map(\.subtreeHash), "Auxiliary warnings cannot alter the original design nodes or hashes")
    }

    func testNonDictionaryAuxiliaryRegistryStillFails() async throws {
        do {
            _ = try await FigmaFileLoader.load(fetchManifest: { try Self.manifest(Self.pages()) }, fetchNodes: { _, _, _, index, _ in
                try Self.response(Self.pages()[index - 1], registries: ["styles": ["invalid-array"]])
            })
            XCTFail("A malformed registry is distinct from differing valid scoped entries")
        } catch let error as FigmaFileLoadError {
            XCTAssertEqual(error, .conflictingMetadata)
        }
    }

    func testManifestMustHaveVersionUniquePagesAndExplicitRootDirectories() async throws {
        let pages = Self.pages()
        var missingChildren = pages[0]; missingChildren.removeValue(forKey: "children")
        let invalid: [[String: Any]] = [
            ["document": ["id": "doc", "type": "DOCUMENT", "children": pages]],
            ["version": "revisionA", "document": ["id": "doc", "type": "DOCUMENT", "children": [pages[0], pages[0]]]],
            ["version": "revisionA", "document": ["id": "doc", "type": "DOCUMENT", "children": [missingChildren]]]
        ]
        for payload in invalid {
            do {
                _ = try await FigmaFileLoader.load(fetchManifest: { try JSONSerialization.data(withJSONObject: payload) }, fetchNodes: { _, _, _, _, _ in
                    XCTFail("An incomplete manifest must fail before node requests")
                    return Data()
                })
                XCTFail("Incomplete manifest cannot create an empty successful file")
            } catch let error as FigmaFileLoadError {
                XCTAssertEqual(error, .incompleteManifest)
            }
        }
    }

    private static func pages() -> [[String: Any]] {
        let text: [String: Any] = ["id": "inner-text", "type": "TEXT", "name": "Nested text", "characters": "Actual description", "absoluteBoundingBox": ["x": 130, "y": 150, "width": 60, "height": 20]]
        let hidden: [String: Any] = ["id": "hidden-frame", "type": "FRAME", "name": "Hidden screen", "visible": false,
                                    "absoluteBoundingBox": ["x": 120, "y": 140, "width": 320, "height": 600], "children": [text]]
        let section: [String: Any] = ["id": "section-a", "type": "SECTION", "name": "Synthetic section", "children": [hidden],
                                     "absoluteBoundingBox": ["x": 100, "y": 100, "width": 800, "height": 900]]
        let loose: [String: Any] = ["id": "loose-text", "type": "TEXT", "name": "Loose text", "characters": "Loose material outside sections"]
        return [
            ["id": "page-a", "type": "CANVAS", "name": "Page A", "children": [section, loose], "backgroundColor": ["r": 0.3, "g": 0.2, "b": 0.1]],
            ["id": "page-b", "type": "CANVAS", "name": "Page B", "children": [["id": "empty-group", "type": "GROUP", "name": "Empty group", "children": []]]]
        ]
    }

    private static func fullFile(_ pages: [[String: Any]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["version": "revisionA", "name": "Synthetic design", "customFileProperty": "preserved",
                                                    "document": ["id": "doc", "type": "DOCUMENT", "name": "Document", "children": pages]])
    }

    private static func largePage(count: Int = 25) -> [String: Any] {
        let roots: [[String: Any]] = (0..<count).map { index in
            if index.isMultiple(of: 2) {
                return ["id": "root-\(index)", "name": "Screen \(index)", "type": "FRAME", "visible": index != 0, "children": []]
            }
            return ["id": "root-\(index)", "name": "Material \(index)", "type": "TEXT", "characters": "Leaf material \(index)"]
        }
        return ["id": "large-page", "name": "Large page", "type": "CANVAS", "children": roots]
    }

    private static func batchResponse(_ documents: [[String: Any]], registries: [String: Any] = [:]) throws -> Data {
        let nodes = Dictionary(uniqueKeysWithValues: documents.map { document -> (String, [String: Any]) in
            var wrapper = registries
            wrapper["document"] = document
            return (document["id"] as! String, wrapper)
        })
        return try JSONSerialization.data(withJSONObject: ["version": "revisionA", "nodes": nodes])
    }

    private static func manifest(_ pages: [[String: Any]]) throws -> Data {
        let shallow = pages.map { page -> [String: Any] in
            var result = page
            result["children"] = (page["children"] as! [[String: Any]]).map { root -> [String: Any] in
                var stub = root
                stub.removeValue(forKey: "children")
                return stub
            }
            return result
        }
        return try fullFile(shallow)
    }

    private static func response(_ document: [String: Any], version: String? = "revisionA", registries: [String: Any] = [:]) throws -> Data {
        var wrapper = registries
        wrapper["document"] = document
        var object: [String: Any] = ["nodes": [document["id"] as! String: wrapper]]
        if let version { object["version"] = version }
        return try JSONSerialization.data(withJSONObject: object)
    }
}

/// Cancellable synthetic downloads. The short barrier proves overlapping requests;
/// its deadline makes a regression to serial execution fail instead of hanging tests.
private actor LoaderConcurrencyProbe {
    let firstWave: Int
    let failFirst: Bool
    private var active = 0
    private var peak = 0
    private var started: [String] = []
    private var finished: [String] = []
    private var cancelled: [String] = []

    init(firstWave: Int, failFirst: Bool = false) { self.firstWave = firstWave; self.failFirst = failFirst }

    func request(id: String, data: Data) async throws -> Data {
        active += 1
        peak = max(peak, active)
        started.append(id)
        defer { active -= 1 }
        do {
            let deadline = Date().addingTimeInterval(1)
            while started.count < firstWave, Date() < deadline {
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            if failFirst, id == "root-0" { throw FigmaAPIError(kind: .rateLimited, statusCode: 429, retryAfter: "120") }
            let delay: UInt64 = failFirst ? 5_000_000_000 : (id == "root-0" ? 100_000_000 : 10_000_000)
            try await Task.sleep(nanoseconds: delay)
            finished.append(id)
            return data
        } catch {
            if error is CancellationError { cancelled.append(id) }
            throw error
        }
    }

    func state() -> (peak: Int, started: [String], finished: [String], cancelled: [String]) {
        (peak, started, finished, cancelled)
    }
}

private final class LoaderActivityRecorder: @unchecked Sendable {
    struct Value { let revision: Int; let completed: Int; let total: Int; let names: [String] }
    private let lock = NSLock()
    private var storage: [Value] = []
    var values: [Value] { lock.lock(); defer { lock.unlock() }; return storage }
    func append(revision: Int, completed: Int, total: Int, names: [String]) {
        lock.lock(); defer { lock.unlock() }
        storage.append(Value(revision: revision, completed: completed, total: total, names: names))
    }
}
