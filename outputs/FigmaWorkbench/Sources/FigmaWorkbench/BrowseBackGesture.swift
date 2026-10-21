import AppKit
import SwiftUI
import FigmaWorkbenchCore

extension View {
    /// Attach to the browsing viewport, after its size is resolved. Toolbars,
    /// folder strips and image/board panning must remain outside this region.
    func browseBackGesture(enabled: Bool, supportsDetailSheet: Bool = false,
                           navigate: @escaping () -> Void) -> some View {
        background {
            GeometryReader { geometry in
                BrowseBackGesture(enabled: enabled, supportsDetailSheet: supportsDetailSheet, navigate: navigate)
                    .frame(width: geometry.size.width, height: geometry.size.height)
            }
        }
    }
}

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

/// Pure classification of facts read from an existing child window. Visible
/// children block by default; only the exact observed sharing decoration passes.
struct BrowseBackGestureChildWindowFacts {
    var className: String
    var isVisible: Bool
    var canBecomeKey: Bool
    var isKeyWindow: Bool
    var hasSheetParent: Bool
    var level: Int
    var styleMask: UInt

    var blocksNavigation: Bool {
        guard isVisible else { return false }
        // This deliberately replaces the broad non-key exemption. Inspecting an
        // existing object's runtime name does not call or construct a private
        // API. The brittle OS name/flags fail closed if changed; remote sharing
        // windows and all other types have no exception. 32768 is the captured
        // exact fullSizeContentView mask, not a test for merely containing it.
        let isObservedSharingDecoration = className == "NSLocalWindowSharingWindow"
            && !canBecomeKey && !isKeyWindow && !hasSheetParent
            && level == 0 && styleMask == 32768
        return !isObservedSharingDecoration
    }
}

final class BrowseBackGestureView: NSView {
    var enabled = false
    var supportsDetailSheet = false
    var navigate: (() -> Void)?
    private var monitor: Any?
    private var policy = BrowseBackGesturePolicy()
    var diagnosticSnapshot: BrowseBackGestureDiagnosticBuffer.Observer {
        .init(attached: window != nil, monitorRegistered: monitor != nil, enabled: enabled,
              isHidden: isHidden, hiddenByAncestor: isHiddenOrHasHiddenAncestor, windowKey: window?.isKeyWindow ?? false,
              bounds: [bounds.origin.x, bounds.origin.y, bounds.width, bounds.height],
              firstResponderClass: window?.firstResponder.map { String(NSStringFromClass(type(of: $0)).prefix(160)) })
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        stop()
        guard window != nil else { BrowseBackGestureDiagnostics.shared.register(self); return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            return self.handleScroll(event)
        }
        BrowseBackGestureDiagnostics.shared.register(self)
    }
    /// Shared by the local monitor and direct, window-local AppKit tests. Tests
    /// need not post generated input into the application or the global queue.
    func handleScroll(_ event: NSEvent) -> NSEvent? {
        guard let window, window === event.window else {
            BrowseBackGestureDiagnostics.shared.captureAdapter(event, view: self, gate: "foreignWindow", recognized: false)
            return event
        }
        let phase: BrowseBackGesturePolicy.Phase
        if event.phase.contains(.began) { phase = .began }
        else if event.phase.contains(.cancelled) { phase = .cancelled }
        else if event.phase.contains(.ended) { phase = .ended }
        else if event.phase.contains(.changed) { phase = .changed }
        else { phase = .other }
        let block = navigationBlockReason(event)
        let recognized = policy.receiveScroll(phase: phase,
            deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY,
            directionInverted: event.isDirectionInvertedFromDevice,
            precise: event.hasPreciseScrollingDeltas, momentum: !event.momentumPhase.isEmpty,
            allowed: block == nil)
        BrowseBackGestureDiagnostics.shared.captureAdapter(event, view: self, gate: block?.rawValue, recognized: recognized)
        if recognized { navigate?(); return nil }
        return event
    }
    enum NavigationBlockReason: String {
        case disabled, hidden, foreignWindow, inactiveWindow, unregisteredSheet, childWindow, modalWindow
        case textFocus, outsideViewport, modifiers, missingContent, textOrScroller, horizontalScroll
    }
    func navigationBlockReason(_ event: NSEvent) -> NavigationBlockReason? {
        guard enabled else { return .disabled }
        guard !isHiddenOrHasHiddenAncestor else { return .hidden }
        guard let window, window === event.window else { return .foreignWindow }
        // Attached sheets always block, even if not present in childWindows.
        let hasChildWindow = window.attachedSheet != nil || window.childWindows?.contains(where: { child in
            BrowseBackGestureChildWindowFacts(
                className: NSStringFromClass(type(of: child)), isVisible: child.isVisible,
                canBecomeKey: child.canBecomeKey, isKeyWindow: child.isKeyWindow,
                hasSheetParent: child.sheetParent != nil, level: child.level.rawValue,
                styleMask: child.styleMask.rawValue).blocksNavigation
        }) == true
        if !BrowseBackGesturePolicy.allowsWindow(ownsEvent: true, isKeyWindow: window.isKeyWindow,
            isSheet: window.sheetParent != nil, supportsDetailSheet: supportsDetailSheet,
            hasChildWindow: hasChildWindow, hasModalWindow: NSApp.modalWindow != nil) {
            if !window.isKeyWindow { return .inactiveWindow }
            if window.sheetParent != nil && !supportsDetailSheet { return .unregisteredSheet }
            if hasChildWindow { return .childWindow }
            return .modalWindow
        }
        guard !(window.firstResponder is NSTextView), !(window.firstResponder is NSTextField) else { return .textFocus }
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return .outsideViewport }
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return .modifiers }
        guard let content = window.contentView else { return .missingContent }
        let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        var hit = content.hitTest(point)
        while let view = hit {
            if view is NSTextView || view is NSTextField || view is NSScroller { return .textOrScroller }
            if let scroll = view as? NSScrollView,
               scroll.hasHorizontalScroller || (scroll.documentView?.bounds.width ?? 0) > scroll.contentView.bounds.width + 1 {
                return .horizontalScroll
            }
            hit = view.superview
        }
        return nil
    }
    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        policy = .init()
        BrowseBackGestureDiagnostics.shared.register(self)
    }
    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
}
