import Foundation
import ImageIO
import XCTest
@testable import FigmaWorkbenchCore

final class PreviewMemoryBudgetTests: XCTestCase {
    func testPurposesUseSeparateDecodeSizesAndBudgets() {
        XCTAssertEqual(PreviewImagePurpose.thumbnail.maximumDimension, 768)
        XCTAssertEqual(PreviewImagePurpose.detail.maximumDimension, 4096)
        var cache = PreviewMemoryBudget(thumbnailBytes: 10, detailBytes: 20)
        XCTAssertTrue(cache.insert("card", purpose: .thumbnail, byteCost: 10).isEmpty)
        XCTAssertTrue(cache.insert("viewer", purpose: .detail, byteCost: 20).isEmpty)
        XCTAssertEqual(cache.insert("next", purpose: .thumbnail, byteCost: 5), ["card"])
        XCTAssertEqual(cache.byteCost(for: .thumbnail), 5)
        XCTAssertEqual(cache.byteCost(for: .detail), 20)
    }

    func testLeastRecentlyUsedUnretainedImageIsEvicted() {
        var cache = PreviewMemoryBudget(thumbnailBytes: 10)
        for key in ["a", "b", "c"] { cache.insert(key, purpose: .thumbnail, byteCost: 3) }
        cache.touch("a")
        XCTAssertEqual(cache.insert("d", purpose: .thumbnail, byteCost: 4), ["b"])
        XCTAssertEqual(cache.totalByteCost, 10)
        XCTAssertEqual(cache.count, 3)
    }

    func testVisibleImageSurvivesUntilItsLastConsumerLeaves() {
        var cache = PreviewMemoryBudget(thumbnailBytes: 10)
        let card = UUID(), dragGhost = UUID()
        cache.retain("a", consumer: card); cache.retain("a", consumer: dragGhost)
        XCTAssertTrue(cache.insert("a", purpose: .thumbnail, byteCost: 12).isEmpty)
        XCTAssertEqual(cache.visibleOverageBytes, 2)
        XCTAssertEqual(cache.peakVisibleOverageBytes, 2)
        XCTAssertTrue(cache.release(consumer: card).isEmpty)
        XCTAssertTrue(cache.isRetained("a"))
        XCTAssertEqual(cache.release(consumer: dragGhost), ["a"])
        XCTAssertEqual(cache.totalByteCost, 0)
        XCTAssertEqual(cache.visibleOverageBytes, 0)
        XCTAssertEqual(cache.peakVisibleOverageBytes, 2)
    }

    func testRebindingAConsumerReclaimsItsOldOverBudgetImage() {
        var cache = PreviewMemoryBudget(thumbnailBytes: 10)
        let cell = UUID()
        cache.retain("old", consumer: cell)
        cache.insert("old", purpose: .thumbnail, byteCost: 12)
        XCTAssertEqual(cache.retain("new", consumer: cell), ["old"])
        XCTAssertFalse(cache.isRetained("old"))
        XCTAssertTrue(cache.isRetained("new"))
    }

    func testReplacingAndInvalidatingAccountForBytesWithoutDroppingLiveConsumer() {
        var cache = PreviewMemoryBudget(detailBytes: 10)
        let viewer = UUID()
        cache.retain("a", consumer: viewer)
        cache.insert("a", purpose: .detail, byteCost: 8)
        cache.insert("a", purpose: .detail, byteCost: 6)
        XCTAssertEqual(cache.totalByteCost, 6)
        cache.remove("a")
        XCTAssertEqual(cache.totalByteCost, 0)
        XCTAssertTrue(cache.isRetained("a"))
        XCTAssertTrue(cache.insert("a", purpose: .detail, byteCost: 12).isEmpty)
        cache.removeAll()
        XCTAssertFalse(cache.isRetained("a"))
        XCTAssertEqual(cache.totalByteCost, 0)
        XCTAssertEqual(cache.peakVisibleOverageBytes, 0)
    }

    func testLongBrowseStaysBoundedAfterConsumersLeave() {
        var cache = PreviewMemoryBudget()
        let cost = 768 * 768 * 4
        let consumer = UUID()
        for index in 0..<1_000 {
            let key = "synthetic-\(index)"
            cache.retain(key, consumer: consumer)
            cache.insert(key, purpose: .thumbnail, byteCost: cost)
            cache.release(consumer: consumer)
            XCTAssertLessThanOrEqual(cache.byteCost(for: .thumbnail), PreviewImagePurpose.thumbnail.defaultByteLimit)
        }
        XCTAssertEqual(cache.count, 56)
        XCTAssertEqual(cache.totalByteCost, 132_120_576)
        XCTAssertEqual(cache.peakVisibleOverageBytes, 0)
    }

    func testBothDecodeSizesKeepOriginalDiskBytes() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let context = try XCTUnwrap(CGContext(data: nil, width: 1_536, height: 1_536, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.7, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1_536, height: 1_536))
        let image = try XCTUnwrap(context.makeImage())
        let bytes = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let file = directory.appendingPathComponent("original.png")
        let small = try ImageTransferService.writePNG(bytes as Data, to: file, thumbnailMaxDimension: PreviewImagePurpose.thumbnail.maximumDimension)
        let large = try ImageTransferService.readPNG(at: file, thumbnailMaxDimension: PreviewImagePurpose.detail.maximumDimension)
        let smallImage = try XCTUnwrap(small.thumbnail), largeImage = try XCTUnwrap(large.thumbnail)
        XCTAssertEqual(smallImage.width, 768)
        XCTAssertEqual(largeImage.width, 1_536)
        XCTAssertLessThan(smallImage.bytesPerRow * smallImage.height, largeImage.bytesPerRow * largeImage.height)
        XCTAssertEqual(try Data(contentsOf: file), bytes as Data)
    }
}
