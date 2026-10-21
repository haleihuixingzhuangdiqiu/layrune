import AppKit
import XCTest
@testable import FigmaWorkbench

final class BrowseBackGestureDiagnosticsTests: XCTestCase {
    func testBufferKeepsLatest500AndSeparateDeliveryTotals() throws {
        var buffer = BrowseBackGestureDiagnosticBuffer()
        for i in 0..<620 { buffer.append(sample(timestamp: Double(i))) }
        buffer.append(.init(source: .adapter, event: event(timestamp: 620), observer: nil, gate: "disabled", recognized: false))
        XCTAssertEqual(buffer.samples.count, 500)
        XCTAssertEqual(buffer.samples.first?.event?.timestamp, 121)
        XCTAssertEqual(buffer.dropped, 121)
        XCTAssertEqual(buffer.counts["app.scrollWheel"], 620)
        XCTAssertEqual(buffer.counts["app.swipe"], 0)
        XCTAssertEqual(buffer.counts["adapter.scrollWheel"], 1)
    }

    func testEncodedReportHasOnlyDeclaredSchemaAndZeroDeliveryCounts() throws {
        var buffer = BrowseBackGestureDiagnosticBuffer()
        buffer.append(sample(timestamp: 1))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: buffer.encoded()) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["schemaVersion", "samples", "counts", "dropped", "appMonitorRegisteredAtStart", "elapsedSeconds"])
        XCTAssertEqual(json["schemaVersion"] as? Int, 1)
        XCTAssertEqual(json["appMonitorRegisteredAtStart"] as? Bool, false)
        let samples = try XCTUnwrap(json["samples"] as? [[String: Any]])
        XCTAssertEqual(Set(samples[0].keys), ["source", "event"])
        let event = try XCTUnwrap(samples[0]["event"] as? [String: Any])
        XCTAssertEqual(Set(event.keys), ["kind", "timestamp", "phase", "momentum", "x", "y", "inverted", "precise", "windowKey"])
    }

    func testCaptureBoundarySnapshotsSurviveBusyBuffer() {
        var buffer = BrowseBackGestureDiagnosticBuffer()
        buffer.append(.init(source: .start, event: nil, observer: nil))
        for i in 0..<620 { buffer.append(sample(timestamp: Double(i))) }
        buffer.append(.init(source: .stop, event: nil, observer: nil))
        XCTAssertEqual(buffer.samples.count, 500)
        XCTAssertEqual(buffer.samples.first?.source, .start)
        XCTAssertEqual(buffer.samples.last?.source, .stop)
        XCTAssertEqual(buffer.counts["app.scrollWheel"], 620)
    }

    func testEncodedFileCapPreservesCountsAndObserverSchema() throws {
        var buffer = BrowseBackGestureDiagnosticBuffer()
        var observer = BrowseBackGestureDiagnosticBuffer.Observer(attached: true, monitorRegistered: true, enabled: true,
            isHidden: false, hiddenByAncestor: false, windowKey: true, bounds: [0, 0, 1040, 680],
            firstResponderClass: String(repeating: "C", count: 160))
        observer.childWindows = Array(repeating: .init(className: String(repeating: "W", count: 160),
            styleMask: 0, level: 0, visible: true, ignoresMouseEvents: false,
            canBecomeKey: false, isKey: false, isSheet: false), count: 8)
        for i in 0..<500 {
            buffer.append(.init(source: .adapter, event: event(timestamp: Double(i)), observer: observer,
                                gate: "outsideViewport", recognized: false))
        }
        let data = try buffer.encoded()
        XCTAssertLessThanOrEqual(data.count, BrowseBackGestureDiagnosticBuffer.maximumBytes)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let samples = try XCTUnwrap(json["samples"] as? [[String: Any]])
        let dropped = try XCTUnwrap(json["dropped"] as? Int)
        XCTAssertEqual(samples.count + dropped, 500)
        XCTAssertGreaterThan(dropped, 0, "Exercise the encoded-size cap independently of the sample cap")
        let snapshot = try XCTUnwrap(samples.last?["observer"] as? [String: Any])
        XCTAssertEqual(Set(snapshot.keys), ["attached", "monitorRegistered", "enabled", "isHidden", "hiddenByAncestor", "windowKey", "bounds", "firstResponderClass", "childWindows"])
        let children = try XCTUnwrap(snapshot["childWindows"] as? [[String: Any]])
        XCTAssertEqual(children.count, 8)
        XCTAssertEqual(Set(try XCTUnwrap(children.first).keys), ["className", "styleMask", "level", "visible", "ignoresMouseEvents", "canBecomeKey", "isKey", "isSheet"])
        XCTAssertEqual((json["counts"] as? [String: Int])?["adapter.scrollWheel"], 500)
    }

    @MainActor func testDefaultDisabledDoesNotInspectEventsOrCollectObservers() {
        let diagnostics = BrowseBackGestureDiagnostics()
        let view = BrowseBackGestureView(frame: .zero)
        diagnostics.register(view)
        // Bare NSEvent deliberately lacks scroll properties: the disabled path must not query it.
        diagnostics.captureAdapter(NSEvent(), view: view, gate: nil, recognized: false)
        diagnostics.stop()
        XCTAssertFalse(diagnostics.isActive)
        XCTAssertTrue(diagnostics.buffer.samples.isEmpty)
        XCTAssertFalse(diagnostics.buffer.appMonitorRegisteredAtStart)
    }

    private func event(timestamp: Double) -> BrowseBackGestureDiagnosticBuffer.Event {
        .init(kind: "scrollWheel", timestamp: timestamp, phase: 1, momentum: 0,
              x: 35, y: 0, inverted: false, precise: true, windowKey: true)
    }
    private func sample(timestamp: Double) -> BrowseBackGestureDiagnosticBuffer.Sample {
        .init(source: .app, event: event(timestamp: timestamp), observer: nil)
    }
}
