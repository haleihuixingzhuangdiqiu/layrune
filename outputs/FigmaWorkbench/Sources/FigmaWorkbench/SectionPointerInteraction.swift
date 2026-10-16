import AppKit
import SwiftUI

/// Event handling stays in AppKit so a completed drag can never fall through as a SwiftUI button click.
@MainActor
final class SectionCanvasCoordinates: ObservableObject {
    weak var view: NSView?
    func point(for event: NSEvent) -> CGPoint? {
        guard let view, view.window === event.window else { return nil }
        return view.convert(event.locationInWindow, from: nil)
    }
}

struct SectionPointerSurface: NSViewRepresentable {
    let coordinates: SectionCanvasCoordinates
    var enabled = true
    var dragOnly = false
    var contextClick: (() -> Void)?
    let click: (NSEvent.ModifierFlags) -> Void
    let dragChanged: (CGPoint, CGPoint) -> Void
    let dragEnded: (CGPoint) -> Void
    let dragCancelled: () -> Void

    func makeNSView(context: Context) -> SectionPointerView { SectionPointerView() }
    func updateNSView(_ view: SectionPointerView, context: Context) {
        view.coordinates = coordinates
        view.interactionEnabled = enabled
        view.dragOnly = dragOnly
        view.contextClick = contextClick
        view.click = click; view.dragChanged = dragChanged
        view.dragEnded = dragEnded; view.dragCancelled = dragCancelled
    }
}

final class SectionPointerView: NSView {
    weak var coordinates: SectionCanvasCoordinates?
    var interactionEnabled = true
    var dragOnly = false
    var contextClick: (() -> Void)?
    var click: ((NSEvent.ModifierFlags) -> Void)?
    var dragChanged: ((CGPoint, CGPoint) -> Void)?
    var dragEnded: ((CGPoint) -> Void)?
    var dragCancelled: (() -> Void)?
    private var downPoint: CGPoint?
    private var downTime = 0.0
    private var downModifiers: NSEvent.ModifierFlags = []
    private var moved = false
    private var dragging = false
    private var cancelled = false
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard interactionEnabled, let point = coordinates?.point(for: event) else { return }
        window?.makeFirstResponder(self)
        downPoint = point; downTime = event.timestamp; downModifiers = event.modifierFlags
        moved = false; dragging = false; cancelled = false
    }
    override func mouseDragged(with event: NSEvent) {
        guard interactionEnabled, !cancelled, let start = downPoint,
              let point = coordinates?.point(for: event) else { return }
        let distance = hypot(point.x - start.x, point.y - start.y)
        if distance >= 6 { moved = true }
        // Holding permits a precise short drag; a deliberate larger movement should
        // also start immediately, so a quick drag is not silently discarded.
        guard moved, dragOnly || event.timestamp - downTime >= 0.18 || distance >= 12 else { return }
        dragging = true
        dragChanged?(point, start)
    }
    override func mouseUp(with event: NSEvent) {
        defer { downPoint = nil; dragging = false; moved = false }
        guard interactionEnabled, !cancelled, downPoint != nil else { return }
        if dragging, let point = coordinates?.point(for: event) { dragEnded?(point) }
        else if !moved && !dragOnly { click?(downModifiers) }
    }
    var hasActiveTracking: Bool { downPoint != nil && !cancelled }
    func cancelTracking() { cancelled = true; dragCancelled?() }
    override func rightMouseDown(with event: NSEvent) {
        if interactionEnabled, event.modifierFlags.contains(.control), !dragOnly { click?(event.modifierFlags) }
        else {
            if interactionEnabled { contextClick?() }
            super.rightMouseDown(with: event)
        }
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, downPoint != nil {
            cancelTracking(); return
        }
        super.keyDown(with: event)
    }
    override func viewDidMoveToWindow() {
        if window == nil, dragging { dragCancelled?() }
    }
}

/// Transparent observation of empty canvas only. Card controls keep their own event delivery.
struct SectionCanvasEvents: NSViewRepresentable {
    let coordinates: SectionCanvasCoordinates
    let cardFrames: [CGRect]
    let enabled: Bool
    let begin: (CGPoint, NSEvent.ModifierFlags) -> Void
    let changed: (CGPoint) -> Void
    let ended: () -> Void
    let cancel: () -> Void
    let selectAll: () -> Void

    func makeNSView(context: Context) -> SectionCanvasEventView { SectionCanvasEventView() }
    func updateNSView(_ view: SectionCanvasEventView, context: Context) {
        coordinates.view = view
        view.cardFrames = cardFrames; view.interactionEnabled = enabled
        view.begin = begin; view.changed = changed; view.ended = ended
        view.cancel = cancel; view.selectAll = selectAll
    }
    static func dismantleNSView(_ view: SectionCanvasEventView, coordinator: ()) { view.stopObserving() }
}

final class SectionCanvasEventView: NSView {
    var cardFrames: [CGRect] = []
    var interactionEnabled = true
    var begin: ((CGPoint, NSEvent.ModifierFlags) -> Void)?
    var changed: ((CGPoint) -> Void)?
    var ended: (() -> Void)?
    var cancel: (() -> Void)?
    var selectAll: (() -> Void)?
    private var monitor: Any?
    private var boxing = false
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        stopObserving()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .keyDown]) { [weak self] event in
            guard let self, self.interactionEnabled, self.window === event.window,
                  !self.isHiddenOrHasHiddenAncestor else { return event }
            let point = self.convert(event.locationInWindow, from: nil)
            switch event.type {
            case .leftMouseDown:
                guard self.bounds.insetBy(dx: 2, dy: 2).contains(point),
                      !self.cardFrames.contains(where: { $0.contains(point) }) else { return event }
                // Scrollbar clicks belong to the native scroller, never the marquee.
                if let content = self.window?.contentView {
                    let hitPoint = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
                    var hit = content.hitTest(hitPoint)
                    while let candidate = hit {
                        if candidate is NSScroller { return event }
                        hit = candidate.superview
                    }
                }
                self.window?.makeFirstResponder(self)
                self.boxing = true; self.begin?(point, event.modifierFlags); return nil
            case .leftMouseDragged where self.boxing:
                self.changed?(point); return nil
            case .leftMouseUp where self.boxing:
                self.boxing = false; self.ended?(); return nil
            case .keyDown:
                let ownsFocus = self.window?.firstResponder === self || self.window?.firstResponder is SectionPointerView
                guard ownsFocus else { return event }
                if event.keyCode == 53 {
                    if let pointer = self.window?.firstResponder as? SectionPointerView, pointer.hasActiveTracking {
                        pointer.cancelTracking(); return nil
                    }
                    self.boxing = false; self.cancel?(); return nil
                }
                if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "a" {
                    self.selectAll?(); return nil
                }
                return event
            default: return event
            }
        }
    }
    func stopObserving() {
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        boxing = false
    }
    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
}
