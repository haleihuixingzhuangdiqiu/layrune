import AppKit
import SwiftUI
import FigmaWorkbenchCore

/// Window-local passive observer. Never participates in hit testing or changes
/// click/selection/drag handling. A gesture's exclusion decision is sticky.
struct BrowseBackGesture: NSViewRepresentable {
    let enabled: Bool
    var supportsDetailSheet = false
    let navigate: () -> Void
    func makeNSView(context: Context) -> BrowseBackGestureView { BrowseBackGestureView() }
    func updateNSView(_ view: BrowseBackGestureView, context: Context) {
        view.enabled = enabled; view.supportsDetailSheet = supportsDetailSheet; view.navigate = navigate
    }
    static func dismantleNSView(_ view: BrowseBackGestureView, coordinator: ()) { view.stop() }
}

final class BrowseBackGestureView: NSView {
    var enabled = false
    var supportsDetailSheet = false
    var navigate: (() -> Void)?
    private var monitor: Any?
    private var policy = BrowseBackGesturePolicy()
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        stop()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            return self.handleScroll(event)
        }
    }
    /// Shared by the local monitor and direct, window-local AppKit tests. Tests
    /// need not post generated input into the application or the global queue.
    func handleScroll(_ event: NSEvent) -> NSEvent? {
        guard let window, window === event.window else { return event }
        let phase: BrowseBackGesturePolicy.Phase
        if event.phase.contains(.began) { phase = .began }
        else if event.phase.contains(.cancelled) { phase = .cancelled }
        else if event.phase.contains(.ended) { phase = .ended }
        else if event.phase.contains(.changed) { phase = .changed }
        else { phase = .other }
        let recognized = policy.receiveScroll(phase: phase,
            deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY,
            directionInverted: event.isDirectionInvertedFromDevice,
            precise: event.hasPreciseScrollingDeltas, momentum: !event.momentumPhase.isEmpty,
            allowed: allowsNavigation(event))
        if recognized { navigate?(); return nil }
        return event
    }
    private func allowsNavigation(_ event: NSEvent) -> Bool {
        guard enabled, !isHiddenOrHasHiddenAncestor, let window,
              BrowseBackGesturePolicy.allowsWindow(ownsEvent: window === event.window,
                  isKeyWindow: window.isKeyWindow, isSheet: window.sheetParent != nil,
                  supportsDetailSheet: supportsDetailSheet,
                  hasChildWindow: window.attachedSheet != nil || window.childWindows?.contains(where: { $0.isVisible }) == true,
                  hasModalWindow: NSApp.modalWindow != nil),
              !(window.firstResponder is NSTextView), !(window.firstResponder is NSTextField),
              bounds.contains(convert(event.locationInWindow, from: nil)),
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
              let content = window.contentView else { return false }
        let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        var hit = content.hitTest(point)
        while let view = hit {
            if view is NSTextView || view is NSTextField || view is NSScroller { return false }
            if let scroll = view as? NSScrollView,
               scroll.hasHorizontalScroller || (scroll.documentView?.bounds.width ?? 0) > scroll.contentView.bounds.width + 1 {
                return false
            }
            hit = view.superview
        }
        return true
    }
    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        policy = .init()
    }
    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
}
