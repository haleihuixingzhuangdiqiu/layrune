import AppKit
import SwiftUI
import XCTest
import FigmaWorkbenchCore
@testable import FigmaWorkbench

/// No event posting, window presentation, private APIs, or physical input. The
/// monitor's handler runs against real AppKit view/scroll/responder hierarchies;
/// only device samples and window activation/sheet state are test doubles.
final class BrowseBackGestureTests: XCTestCase {
    @MainActor func testActualSectionBoardObserverFollowsGridLayoutAndExcludesControls() throws {
        let model = syntheticModel()
        let fixture = HostingFixture(
            VStack(spacing: 0) {
                Text("Synthetic header").frame(height: 40)
                SectionBoardView(presentation: .overview, onOpen: { _ in }, browseBackEnabled: true)
                Text("Synthetic footer").frame(height: 30)
            }.environmentObject(model), size: NSSize(width: 1200, height: 900))
        let observer = try XCTUnwrap(fixture.views(BrowseBackGestureView.self).first)
        let canvas = try XCTUnwrap(fixture.views(SectionCanvasEventView.self).first)
        XCTAssertTrue(observer.enabled)
        XCTAssertTrue(fixture.window.makeFirstResponder(nil))
        for size in [NSSize(width: 1200, height: 900), NSSize(width: 720, height: 600)] {
            fixture.resize(size)
            XCTAssertEqual(observer.bounds.width, canvas.bounds.width, accuracy: 1)
            XCTAssertEqual(observer.bounds.height, canvas.bounds.height, accuracy: 1)
            XCTAssertGreaterThan(observer.bounds.height, 400)
            // The production observer, not a manually sized replacement, must
            // exclude both the outer header/footer and SectionBoard's toolbar.
            for local in [NSPoint(x: 200, y: 10), NSPoint(x: 200, y: size.height - 10),
                          NSPoint(x: 200, y: 60)] {
                let event = fixture.event(at: fixture.host.convert(local, to: nil), phase: .began, x: 100)
                XCTAssertEqual(observer.navigationBlockReason(event), .outsideViewport)
                XCTAssertTrue(observer.handleScroll(event) === event)
                XCTAssertEqual(model.selectedSectionParentID, "synthetic-parent")
            }
        }
        let point = canvas.convert(NSPoint(x: canvas.bounds.midX, y: canvas.bounds.maxY - 60), to: nil)
        // Exercise the documented trackpad preflight as well as real SwiftUI
        // geometry/hit routing; no events are posted to an application queue.
        let preflight = fixture.event(at: point, phase: .mayBegin, x: 0)
        XCTAssertTrue(observer.handleScroll(preflight) === preflight)
        let began = fixture.event(at: point, phase: .began, x: 35)
        XCTAssertNil(observer.navigationBlockReason(began))
        XCTAssertTrue(observer.handleScroll(began) === began)
        XCTAssertNil(observer.handleScroll(fixture.event(at: point, phase: .changed, x: 35)))
        XCTAssertNil(model.selectedSectionParentID)
    }

    @MainActor func testHiddenHorizontalControlsOutsideActualGridRetainGesture() throws {
        let model = syntheticModel()
        let fixture = HostingFixture(
            VStack(spacing: 0) {
                ScrollView(.horizontal) { Text("Synthetic selection controls").frame(width: 200) }
                    .scrollIndicators(.hidden).frame(height: 44)
                SectionBoardView(presentation: .overview, onOpen: { _ in }, browseBackEnabled: true)
            }.environmentObject(model))
        let observer = try XCTUnwrap(fixture.views(BrowseBackGestureView.self).first)
        let toolbar = try XCTUnwrap(fixture.views(NSScrollView.self).first { $0.bounds.height < 80 })
        XCTAssertFalse(toolbar.hasHorizontalScroller, "Hidden SwiftUI indicators cannot identify a horizontal region")
        XCTAssertLessThanOrEqual(try XCTUnwrap(toolbar.documentView).bounds.width, toolbar.contentView.bounds.width)
        let point = toolbar.convert(NSPoint(x: toolbar.bounds.midX, y: toolbar.bounds.midY), to: nil)
        for phase: NSEvent.Phase in [.began, .changed] {
            let event = fixture.event(at: point, phase: phase, x: 35)
            XCTAssertEqual(observer.navigationBlockReason(event), .outsideViewport)
            XCTAssertTrue(observer.handleScroll(event) === event)
        }
        XCTAssertEqual(model.selectedSectionParentID, "synthetic-parent")
    }

    @MainActor func testProgressBoardNeverInstallsGridBackObserverEvenWhenEnabled() {
        let fixture = HostingFixture(SectionBoardView(presentation: .board, onOpen: { _ in }, browseBackEnabled: true)
            .environmentObject(syntheticModel()))
        XCTAssertTrue(fixture.views(BrowseBackGestureView.self).isEmpty)
        XCTAssertTrue(fixture.views(NSScrollView.self).contains { $0.hasHorizontalScroller })
    }

    @MainActor func testActualDetailFullImageContentDoesNotEnableBackOrCoverHeader() throws {
        let model = syntheticModel()
        let module = ModuleRecord(id: "synthetic:1", fileKey: "synthetic", nodeID: "1", name: "Synthetic",
            pageID: "0", pageName: "Canvas", type: "SECTION", path: "Synthetic", contentHash: "1",
            descendantCount: 0, isHidden: false, sourceURL: URL(string: "https://example.invalid/synthetic")!)
        // With no child screens this production sheet selects full preview.
        // No source nodes or cached images exist, so its preview task cannot load.
        let fixture = HostingFixture(SectionDetailSheet(module: module, projectID: model.selectedProjectID)
            .environmentObject(model), size: NSSize(width: 1120, height: 790))
        let observer = try XCTUnwrap(fixture.views(BrowseBackGestureView.self).first)
        XCTAssertFalse(observer.enabled, "Full-image panning cannot become back when its scroller/indicator disappears")
        XCTAssertLessThan(observer.bounds.height, fixture.host.bounds.height)
        let headerPoint = fixture.host.convert(NSPoint(x: 100, y: 10), to: nil)
        XCTAssertFalse(observer.bounds.contains(observer.convert(headerPoint, from: nil)))
        let point = observer.convert(NSPoint(x: observer.bounds.midX, y: observer.bounds.midY), to: nil)
        let event = fixture.event(at: point, phase: .began, x: 100)
        XCTAssertEqual(observer.navigationBlockReason(event), .disabled)
        XCTAssertTrue(observer.handleScroll(event) === event)
    }

    @MainActor func testSwiftUIViewportBackgroundFillsOffsetRegionAndResizes() throws {
        var navigations = 0
        let fixture = HostingFixture(
            HStack(spacing: 0) {
                Color.clear.frame(width: 40)
                VStack(spacing: 0) {
                    Color.clear.frame(height: 30)
                    ScrollView(.vertical) { Color.clear.frame(height: 700) }
                        .browseBackGesture(enabled: true, navigate: { navigations += 1 })
                    Color.clear.frame(height: 20)
                }
            })
        let observer = try XCTUnwrap(fixture.views(BrowseBackGestureView.self).first)
        for size in [NSSize(width: 500, height: 400), NSSize(width: 700, height: 550)] {
            fixture.resize(size)
            XCTAssertEqual(observer.bounds.width, size.width - 40, accuracy: 1)
            XCTAssertEqual(observer.bounds.height, size.height - 50, accuracy: 1)
            let point = observer.convert(NSPoint(x: observer.bounds.maxX - 5, y: observer.bounds.midY), to: nil)
            let began = fixture.event(at: point, phase: .began, x: 35)
            XCTAssertNil(observer.navigationBlockReason(began))
            XCTAssertTrue(observer.handleScroll(began) === began)
            XCTAssertNil(observer.handleScroll(fixture.event(at: point, phase: .changed, x: 35)))
        }
        XCTAssertEqual(navigations, 2)
    }

    @MainActor private func syntheticModel() -> AppModel {
        // No start(), disk reads, notifications controller, credentials or API.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("layrune-gesture-host-" + UUID().uuidString)
        let model = AppModel(arguments: ["LayruneTests", "--offline-test", "--workspace", directory.path])
        model.selectedSectionParentID = "synthetic-parent"
        return model
    }

    @MainActor private final class HostingFixture<Content: View> {
        let window: TestWindow
        let host: NSHostingView<Content>
        init(_ root: Content, size: NSSize = NSSize(width: 500, height: 400)) {
            _ = NSApplication.shared
            window = TestWindow()
            host = NSHostingView(rootView: root)
            window.contentView = host
            resize(size)
        }
        func resize(_ size: NSSize) {
            window.setContentSize(size)
            host.layoutSubtreeIfNeeded()
        }
        func views<T: NSView>(_ type: T.Type) -> [T] {
            func descendants(_ view: NSView) -> [T] {
                ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap(descendants)
            }
            return descendants(host)
        }
        func event(at point: NSPoint, phase: NSEvent.Phase, x: Double) -> NSEvent {
            ScrollEvent(window: window, point: point, phase: phase, x: x, y: 0,
                inverted: false, modifiers: [], precise: true, momentum: [])
        }
        deinit {
            MainActor.assumeIsolated { views(BrowseBackGestureView.self).forEach { $0.stop() } }
        }
    }

    @MainActor func testObserverDoesNotStealButtonTextOrImageHitTesting() {
        let fixture = Fixture()
        for target in [NSButton(), NSTextField(), NSImageView()] {
            target.frame = fixture.region
            fixture.content.addSubview(target, positioned: .below, relativeTo: fixture.observer)
            XCTAssertTrue(fixture.content.hitTest(fixture.point) === target)
            XCTAssertNil(fixture.observer.hitTest(fixture.point))
            target.removeFromSuperview()
        }
    }

    @MainActor func testAdapterNormalizesDirectionAndConsumesOnlyCommittingSample() {
        for inverted in [false, true] {
            let fixture = Fixture()
            let delta = inverted ? -35.0 : 35.0
            let began = fixture.event(.began, x: delta, inverted: inverted)
            let commit = fixture.event(.changed, x: delta, inverted: inverted)
            let remainder = fixture.event(.changed, x: delta, inverted: inverted)
            XCTAssertTrue(fixture.observer.handleScroll(began) === began)
            XCTAssertNil(fixture.observer.handleScroll(commit))
            XCTAssertTrue(fixture.observer.handleScroll(remainder) === remainder)
            XCTAssertEqual(fixture.navigations, 1)
        }
    }

    @MainActor func testAdapterRejectsRightAndVerticalGesturesUnderBothInversionSettings() {
        for inverted in [false, true] {
            let sign = inverted ? -1.0 : 1.0
            for (x, y) in [(-35.0, 0.0), (35.0, 50.0), (35.0, -50.0)] {
                let fixture = Fixture()
                let began = fixture.event(.began, x: x * sign, y: y * sign, inverted: inverted)
                let changed = fixture.event(.changed, x: x * sign, y: y * sign, inverted: inverted)
                XCTAssertTrue(fixture.observer.handleScroll(began) === began)
                XCTAssertTrue(fixture.observer.handleScroll(changed) === changed)
                XCTAssertEqual(fixture.navigations, 0)
                let laterLeft = fixture.event(.changed, x: 100 * sign, inverted: inverted)
                XCTAssertTrue(fixture.observer.handleScroll(laterLeft) === laterLeft)
                XCTAssertEqual(fixture.navigations, 0, "Rejection remains sticky after turning left")
            }
        }
    }

    @MainActor func testForeignWindowAndOutsideObserverNeverStartNavigation() {
        let fixture = Fixture()
        let foreign = TestWindow()
        let foreignEvent = fixture.event(.began, x: 100, window: foreign)
        XCTAssertTrue(fixture.observer.handleScroll(foreignEvent) === foreignEvent)
        fixture.send(.changed, x: 100)
        fixture.send(.began, x: 100, point: NSPoint(x: 10, y: 10))
        fixture.send(.changed, x: 100)
        XCTAssertEqual(fixture.navigations, 0)
    }

    @MainActor func testOffsetAndFlippedSuperviewUseWindowCoordinatesForTextExclusion() {
        let fixture = Fixture()
        let container = FlippedView(frame: fixture.region)
        let field = NSTextField(frame: NSRect(x: 15, y: 20, width: 100, height: 30))
        container.addSubview(field)
        fixture.content.addSubview(container, positioned: .below, relativeTo: fixture.observer)
        let point = field.convert(NSPoint(x: 25, y: 15), to: nil)
        XCTAssertTrue(fixture.content.hitTest(point) === field)
        fixture.send(.began, x: 100, point: point)
        fixture.send(.changed, x: 100)
        XCTAssertEqual(fixture.navigations, 0, "A blocked start remains blocked after moving to blank content")
    }

    @MainActor func testTextResponderBlocksGestureAwayFromEditor() {
        let fixture = Fixture()
        let text = NSTextView(frame: NSRect(x: 320, y: 20, width: 150, height: 150))
        fixture.content.addSubview(text)
        XCTAssertTrue(fixture.window.makeFirstResponder(text))
        fixture.send(.began, x: 100)
        XCTAssertEqual(fixture.navigations, 0)
        XCTAssertTrue(fixture.window.makeFirstResponder(nil))
        fixture.send(.changed, x: 100)
        XCTAssertEqual(fixture.navigations, 0)
        fixture.send(.began, x: 100)
        XCTAssertEqual(fixture.navigations, 1)
    }

    @MainActor func testHorizontalImageScrollAndScrollerRetainGesture() {
        for explicitScroller in [false, true] {
            let fixture = Fixture()
            let scroll = NSScrollView(frame: fixture.region)
            scroll.hasHorizontalScroller = explicitScroller
            // A document wider than the viewport must be protected even when
            // the horizontal scroller is hidden, as with image panning.
            let image = NSImageView(frame: NSRect(x: 0, y: 0, width: 600, height: 500))
            scroll.documentView = image
            fixture.content.addSubview(scroll, positioned: .below, relativeTo: fixture.observer)
            fixture.send(.began, x: 100)
            fixture.send(.changed, x: 100)
            XCTAssertEqual(fixture.navigations, 0)
        }
        let fixture = Fixture()
        let scroller = NSScroller(frame: fixture.region)
        fixture.content.addSubview(scroller, positioned: .below, relativeTo: fixture.observer)
        fixture.send(.began, x: 100)
        XCTAssertEqual(fixture.navigations, 0)
    }

    @MainActor func testVerticalScrollStillAllowsDeliberateHorizontalBack() {
        let fixture = Fixture()
        let scroll = NSScrollView(frame: fixture.region)
        scroll.hasVerticalScroller = true
        scroll.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 600))
        fixture.content.addSubview(scroll, positioned: .below, relativeTo: fixture.observer)
        fixture.send(.began, x: 35)
        fixture.send(.changed, x: 35)
        XCTAssertEqual(fixture.navigations, 1)
    }

    @MainActor func testExplicitHorizontalScrollerProtectsNonoversizedDocument() {
        let fixture = Fixture()
        let scroll = NSScrollView(frame: fixture.region)
        scroll.hasHorizontalScroller = true
        let image = NSImageView(frame: NSRect(x: 0, y: 0, width: 200, height: 160))
        scroll.documentView = image
        fixture.content.addSubview(scroll, positioned: .below, relativeTo: fixture.observer)
        XCTAssertTrue(scroll.hasHorizontalScroller)
        XCTAssertLessThanOrEqual(image.bounds.width, scroll.contentView.bounds.width)
        XCTAssertTrue(fixture.content.hitTest(fixture.point) === image)
        let began = fixture.event(.began, x: 35)
        let changed = fixture.event(.changed, x: 35)
        XCTAssertTrue(fixture.observer.handleScroll(began) === began)
        XCTAssertTrue(fixture.observer.handleScroll(changed) === changed)
        XCTAssertEqual(fixture.navigations, 0)
    }

    @MainActor func testDisabledHiddenInactiveAndModifiedGesturesAreStickyExclusions() {
        for block in 0..<4 {
            let fixture = Fixture()
            if block == 0 { fixture.observer.enabled = false }
            if block == 1 { fixture.content.isHidden = true }
            if block == 2 { fixture.window.testIsKey = false }
            fixture.send(.began, x: 35, modifiers: block == 3 ? .command : [])
            fixture.observer.enabled = true
            fixture.content.isHidden = false
            fixture.window.testIsKey = true
            fixture.send(.changed, x: 100)
            XCTAssertEqual(fixture.navigations, 0)
        }
    }

    @MainActor func testOnlyRegisteredDetailSheetCanNavigateAndChildSheetCancelsPendingGesture() {
        let fixture = Fixture()
        let parent = TestWindow()
        fixture.window.testSheetParent = parent
        fixture.send(.began, x: 100)
        XCTAssertEqual(fixture.navigations, 0)
        fixture.observer.supportsDetailSheet = true
        fixture.send(.began, x: 35)
        let child = TestWindow()
        fixture.window.testAttachedSheet = child
        fixture.send(.changed, x: 100)
        fixture.window.testAttachedSheet = nil
        fixture.send(.changed, x: 100)
        XCTAssertEqual(fixture.navigations, 0)
        fixture.send(.began, x: 100)
        XCTAssertEqual(fixture.navigations, 1)
    }

    @MainActor func testPhaseMomentumAndLegacyWheelMappingNeverCommitNavigation() {
        for end: NSEvent.Phase in [.ended, .cancelled] {
            let fixture = Fixture()
            fixture.send(.began, x: 35)
            fixture.send(end, x: 100)
            fixture.send(.changed, x: 100)
            fixture.send([], x: 100, momentum: .began)
            fixture.send([], x: 100, momentum: .changed)
            fixture.send([], x: 100, momentum: .ended)
            XCTAssertEqual(fixture.navigations, 0)
        }
        let fixture = Fixture()
        fixture.send([], x: 100)
        fixture.send(.began, x: 100, precise: false)
        fixture.send(.changed, x: 100)
        XCTAssertEqual(fixture.navigations, 0)
    }

    @MainActor func testNavigationUpdateAndObserverReplacementDoNotDoubleBack() {
        let fixture = Fixture()
        fixture.observer.navigate = {
            fixture.navigations += 1
            fixture.observer.enabled = false
            fixture.observer.enabled = true
            fixture.observer.navigate = { fixture.navigations += 1 }
        }
        fixture.send(.began, x: 35)
        fixture.send(.changed, x: 35)
        fixture.send(.changed, x: 100)
        XCTAssertEqual(fixture.navigations, 1)
        fixture.observer.removeFromSuperview()
        fixture.content.addSubview(fixture.observer)
        fixture.send(.changed, x: 100)
        fixture.send([], x: 100, momentum: .began)
        XCTAssertEqual(fixture.navigations, 1)
        fixture.send(.began, x: 100)
        XCTAssertEqual(fixture.navigations, 2)
        fixture.observer.navigate = nil
    }

    @MainActor func testMomentumChangedRejectsActiveBelowThresholdTracking() {
        let fixture = Fixture()
        let began = fixture.event(.began, x: 35)
        XCTAssertTrue(fixture.observer.handleScroll(began) === began)
        XCTAssertEqual(fixture.navigations, 0)
        // This would cross the threshold if the adapter dropped momentumPhase.
        let momentum = fixture.event(.changed, x: 35, momentum: .changed)
        XCTAssertTrue(fixture.observer.handleScroll(momentum) === momentum)
        XCTAssertEqual(fixture.navigations, 0)
        let later = fixture.event(.changed, x: 100)
        XCTAssertTrue(fixture.observer.handleScroll(later) === later)
        XCTAssertEqual(fixture.navigations, 0, "Momentum rejection remains sticky")
        let restart = fixture.event(.began, x: 100)
        XCTAssertNil(fixture.observer.handleScroll(restart))
        XCTAssertEqual(fixture.navigations, 1)
    }

    @MainActor private final class Fixture {
        let window: TestWindow
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 400))
        let observer = BrowseBackGestureView(frame: NSRect(x: 40, y: 30, width: 240, height: 200))
        let region = NSRect(x: 40, y: 30, width: 240, height: 200)
        let point = NSPoint(x: 100, y: 100)
        var navigations = 0

        init() {
            _ = NSApplication.shared
            window = TestWindow()
            window.contentView = content
            content.addSubview(observer)
            observer.enabled = true
            observer.navigate = { [weak self] in self?.navigations += 1 }
        }

        func event(_ phase: NSEvent.Phase, x: Double, y: Double = 0, inverted: Bool = false,
                   point: NSPoint? = nil, window: NSWindow? = nil,
                   modifiers: NSEvent.ModifierFlags = [], precise: Bool = true,
                   momentum: NSEvent.Phase = []) -> NSEvent {
            ScrollEvent(window: window ?? self.window, point: point ?? self.point,
                        phase: phase, x: x, y: y, inverted: inverted, modifiers: modifiers,
                        precise: precise, momentum: momentum)
        }

        func send(_ phase: NSEvent.Phase, x: Double, point: NSPoint? = nil,
                  modifiers: NSEvent.ModifierFlags = [], precise: Bool = true,
                  momentum: NSEvent.Phase = []) {
            _ = observer.handleScroll(event(phase, x: x, point: point, modifiers: modifiers,
                                            precise: precise, momentum: momentum))
        }

        deinit { MainActor.assumeIsolated { observer.stop() } }
    }

    @MainActor private final class TestWindow: NSWindow {
        var testIsKey = true
        var testSheetParent: NSWindow?
        var testAttachedSheet: NSWindow?
        override var isKeyWindow: Bool { testIsKey }
        override var sheetParent: NSWindow? { testSheetParent }
        override var attachedSheet: NSWindow? { testAttachedSheet }
        init() {
            super.init(contentRect: NSRect(x: 0, y: 0, width: 500, height: 400),
                       styleMask: .borderless, backing: .buffered, defer: true)
            isReleasedWhenClosed = false
        }
    }

    @MainActor private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }

    private final class ScrollEvent: NSEvent {
        private weak var owner: NSWindow?
        private let point: NSPoint
        private let gesturePhase: NSEvent.Phase
        private let x: Double
        private let y: Double
        private let inverted: Bool
        private let modifiers: NSEvent.ModifierFlags
        private let precise: Bool
        private let momentum: NSEvent.Phase
        override var type: NSEvent.EventType { .scrollWheel }
        override var window: NSWindow? { owner }
        override var locationInWindow: NSPoint { point }
        override var phase: NSEvent.Phase { gesturePhase }
        override var scrollingDeltaX: CGFloat { x }
        override var scrollingDeltaY: CGFloat { y }
        override var isDirectionInvertedFromDevice: Bool { inverted }
        override var modifierFlags: NSEvent.ModifierFlags { modifiers }
        override var hasPreciseScrollingDeltas: Bool { precise }
        override var momentumPhase: NSEvent.Phase { momentum }

        init(window: NSWindow, point: NSPoint, phase: NSEvent.Phase, x: Double, y: Double,
             inverted: Bool, modifiers: NSEvent.ModifierFlags, precise: Bool,
             momentum: NSEvent.Phase) {
            owner = window; self.point = point; gesturePhase = phase; self.x = x
            self.y = y
            self.inverted = inverted; self.modifiers = modifiers
            self.precise = precise; self.momentum = momentum
            super.init()
        }

        required init?(coder: NSCoder) { fatalError("Not used by these tests") }
    }
}
