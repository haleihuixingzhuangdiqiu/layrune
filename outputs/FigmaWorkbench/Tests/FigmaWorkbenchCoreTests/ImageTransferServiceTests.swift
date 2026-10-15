import Foundation
import ImageIO
import XCTest
@testable import FigmaWorkbenchCore

final class ImageTransferServiceTests: XCTestCase {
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
    private var isOpen = false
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
