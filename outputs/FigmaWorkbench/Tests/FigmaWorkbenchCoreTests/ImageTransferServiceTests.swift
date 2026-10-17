import Foundation
import ImageIO
import XCTest
@testable import FigmaWorkbenchCore

final class ImageTransferServiceTests: XCTestCase {
    func testCachedPNGCompletesWhileNetworkPoolIsOccupied() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("preview.png")
        let png = try syntheticPNG()
        _ = try ImageTransferService.writePNG(png, to: destination, thumbnailMaxDimension: nil)
        let service = ImageTransferService()
        let networkGate = ImageTestGate()
        let networkEntered = expectation(description: "Network pool is full")
        let network = Task {
            try await service.withPermit(limit: 1) {
                networkEntered.fulfill()
                await networkGate.wait()
            }
        }
        await fulfillment(of: [networkEntered], timeout: 2)
        let cachedCompleted = expectation(description: "Local cache returns before network is released")
        let cached = Task {
            let result = try await service.cachedPNG(at: [destination], limit: 1, thumbnailMaxDimension: 32)
            cachedCompleted.fulfill()
            return result
        }
        await fulfillment(of: [cachedCompleted], timeout: 2)
        // Always release the holder, including on assertion failure, so a regression cannot hang the suite.
        await networkGate.open()
        try await network.value
        let result = try await cached.value
        XCTAssertEqual(result?.url, destination)
        XCTAssertEqual(result?.thumbnail?.width, 32)
        XCTAssertEqual(try Data(contentsOf: destination), png)
    }

    func testCachedPNGUsesTwoDecodeSlotsRegardlessOfNetworkLimit() async throws {
        let gate = ImageTestGate()
        let probe = ImageConcurrencyProbe()
        let occupied = expectation(description: "Both local decode slots are held")
        occupied.expectedFulfillmentCount = 2
        let unexpectedDecoder = expectation(description: "No third decoder enters while the gate is closed")
        unexpectedDecoder.isInverted = true
        let service = ImageTransferService(cachedReader: { url, _ in
            let entry = await probe.enter()
            if entry <= 2 { occupied.fulfill() }
            else if !(await gate.isOpen) { unexpectedDecoder.fulfill() }
            await gate.wait()
            await probe.leave()
            return PreparedPNGImage(url: url, thumbnail: nil)
        })
        let run = Task {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for index in 0..<12 {
                    group.addTask {
                        _ = try await service.cachedPNG(at: [URL(fileURLWithPath: "/synthetic/\(index).png")],
                                                        limit: index.isMultiple(of: 2) ? 1 : 8)
                    }
                }
                try await group.waitForAll()
            }
        }
        await fulfillment(of: [occupied], timeout: 2)
        await fulfillment(of: [unexpectedDecoder], timeout: 0.1)
        await gate.open()
        try await run.value
        let peak = await probe.peak
        let completed = await probe.completed
        XCTAssertEqual(peak, 2)
        XCTAssertEqual(completed, 12)
    }

    func testCancelledCachedReadDoesNotEnterDecoderOrLeakPermit() async throws {
        let gate = ImageTestGate()
        let occupied = expectation(description: "Both decode slots are held")
        occupied.expectedFulfillmentCount = 2
        let service = ImageTransferService(cachedReader: { url, _ in
            if url.lastPathComponent == "cancelled.png" { XCTFail("Cancelled waiter must not enter the decoder") }
            if url.lastPathComponent.hasPrefix("holder") { occupied.fulfill(); await gate.wait() }
            return PreparedPNGImage(url: url, thumbnail: nil)
        })
        let holders = (0..<2).map { index in
            Task { try await service.cachedPNG(at: [URL(fileURLWithPath: "/synthetic/holder\(index).png")], limit: 8) }
        }
        await fulfillment(of: [occupied], timeout: 2)
        let cancelledCompleted = expectation(description: "Cancelled cache waiter finishes without a freed slot")
        let cancelled = Task {
            defer { cancelledCompleted.fulfill() }
            return try await service.cachedPNG(at: [URL(fileURLWithPath: "/synthetic/cancelled.png")], limit: 8)
        }
        await Task.yield()
        cancelled.cancel()
        await fulfillment(of: [cancelledCompleted], timeout: 2)
        await gate.open()
        for holder in holders { _ = try await holder.value }
        do { _ = try await cancelled.value; XCTFail("Cancellation must propagate") }
        catch { XCTAssertTrue(error is CancellationError) }
        let next = URL(fileURLWithPath: "/synthetic/next.png")
        let result = try await service.cachedPNG(at: [next], limit: 8)
        XCTAssertEqual(result?.url, next, "Cancelled waiters must not leak local decode permits")
    }

    func testCancellationDuringCacheDecodeDiscardsResultAndDoesNotTryFallback() async throws {
        let gate = ImageTestGate()
        let entered = expectation(description: "Cache decode started")
        let probe = ImageConcurrencyProbe()
        let service = ImageTransferService(cachedReader: { url, _ in
            let entry = await probe.enter()
            if entry == 1 { entered.fulfill() }
            await gate.wait()
            await probe.leave()
            return PreparedPNGImage(url: url, thumbnail: nil)
        })
        let candidates = ["current", "fallback"].map { URL(fileURLWithPath: "/synthetic/\($0).png") }
        let read = Task { try await service.cachedPNG(at: candidates, limit: 8) }
        await fulfillment(of: [entered], timeout: 2)
        read.cancel()
        await gate.open()
        do { _ = try await read.value; XCTFail("A cancelled decode must not publish its image") }
        catch { XCTAssertTrue(error is CancellationError) }
        let completed = await probe.completed
        XCTAssertEqual(completed, 1, "Cancellation must stop candidate fallback")
        let next = try await service.cachedPNG(at: [candidates[0]], limit: 8)
        XCTAssertEqual(next?.url, candidates[0])
    }

    func testIndependentCallersShareOneBoundedPool() async throws {
        let limiter = AsyncRequestLimiter(limit: 2)
        let gate = ImageTestGate()
        let probe = ImageConcurrencyProbe()
        let occupied = expectation(description: "Two permits are held")
        occupied.expectedFulfillmentCount = 2
        let run = Task {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for _ in 0..<12 {
                    group.addTask {
                        try await limiter.withPermit(limit: 2) {
                            if await probe.enter() <= 2 { occupied.fulfill() }
                            await gate.wait()
                            await probe.leave()
                        }
                    }
                }
                try await group.waitForAll()
            }
        }
        await fulfillment(of: [occupied], timeout: 2)
        await gate.open()
        try await run.value
        let peak = await probe.peak
        let completed = await probe.completed
        XCTAssertEqual(peak, 2)
        XCTAssertEqual(completed, 12)
    }

    func testCancellationDoesNotConsumeAnotherCallersPermit() async throws {
        let limiter = AsyncRequestLimiter(limit: 1)
        let gate = ImageTestGate()
        let entered = expectation(description: "First request entered")
        let holder = Task {
            try await limiter.withPermit(limit: 1) { entered.fulfill(); await gate.wait() }
        }
        await fulfillment(of: [entered], timeout: 2)
        let cancelled = Task {
            try await limiter.withPermit(limit: 1) { XCTFail("Cancelled request must not enter") }
        }
        await Task.yield()
        cancelled.cancel()
        do { try await cancelled.value; XCTFail("Cancellation must propagate") }
        catch { XCTAssertTrue(error is CancellationError) }
        await gate.open()
        try await holder.value
        let value = try await limiter.withPermit(limit: 1) { 42 }
        XCTAssertEqual(value, 42, "A cancelled waiter must not leak its permit")
    }

    func testPNGValidationPreservesFullBytesAndPreparesOnlyRequestedThumbnail() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let png = try syntheticPNG()
        let destination = directory.appendingPathComponent("preview.png")
        let prepared = try ImageTransferService.writePNG(png, to: destination, thumbnailMaxDimension: 32)
        XCTAssertEqual(try Data(contentsOf: destination), png, "A preview thumbnail must never replace the original PNG bytes")
        XCTAssertLessThanOrEqual(try XCTUnwrap(prepared.thumbnail).width, 32)
        let export = try ImageTransferService.readPNG(at: destination, thumbnailMaxDimension: nil)
        XCTAssertNil(export.thumbnail, "Export validation must not retain a full decoded canvas")
        XCTAssertEqual(export.url, destination)
    }

    func testCorruptImageDoesNotOverwriteSuccessfulCache() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("preview.png")
        let png = try syntheticPNG()
        _ = try ImageTransferService.writePNG(png, to: destination, thumbnailMaxDimension: nil)
        XCTAssertThrowsError(try ImageTransferService.writePNG(Data("not an image".utf8), to: destination, thumbnailMaxDimension: nil))
        XCTAssertEqual(try Data(contentsOf: destination), png)
    }

    func testCancelledImageWriteDoesNotCreateCacheFiles() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("preview.png")
        let png = try syntheticPNG()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try ImageTransferService.writePNG(png, to: destination, thumbnailMaxDimension: nil)
        }
        do { _ = try await task.value; XCTFail("Cancelled write must fail") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    private func syntheticPNG() throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 128, height: 64, bitsPerComponent: 8,
            bytesPerRow: 128 * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.7, blue: 0.3, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 128, height: 64))
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }
}

private actor ImageTestGate {
    private(set) var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiting.append($0) }
    }
    func open() { isOpen = true; let all = waiting; waiting.removeAll(); all.forEach { $0.resume() } }
}
private actor ImageConcurrencyProbe {
    private var active = 0
    private var entries = 0
    private(set) var peak = 0
    private(set) var completed = 0
    func enter() -> Int { active += 1; entries += 1; peak = max(peak, active); return entries }
    func leave() { active -= 1; completed += 1 }
}
