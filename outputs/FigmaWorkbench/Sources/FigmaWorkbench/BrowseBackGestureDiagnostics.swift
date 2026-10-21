import AppKit
import Combine

/// Explicit, process-local opt-in. Only these typed scalar/class-name fields can reach disk.
struct BrowseBackGestureDiagnosticBuffer: Encodable {
    struct Event: Encodable {
        let kind: String, timestamp: Double, phase: UInt, momentum: UInt
        let x: Double, y: Double
        let inverted: Bool, precise: Bool, windowKey: Bool
    }
    struct Observer: Encodable {
        let attached: Bool, monitorRegistered: Bool, enabled: Bool, isHidden: Bool, hiddenByAncestor: Bool, windowKey: Bool
        let bounds: [Double]
        let firstResponderClass: String?
        var childWindows: [ChildWindow] = []
    }
    struct ChildWindow: Encodable {
        let className: String
        let styleMask: UInt, level: Int
        let visible: Bool, ignoresMouseEvents: Bool, canBecomeKey: Bool, isKey: Bool, isSheet: Bool
    }
    struct Sample: Encodable {
        enum Source: String, Encodable { case app, adapter, start, stop, registration }
        let source: Source
        let event: Event?
        let observer: Observer?
        var gate: String? = nil
        var recognized: Bool? = nil
    }
    let schemaVersion = 1
    static let capacity = 500
    static let maximumBytes = 256 * 1024
    private(set) var samples: [Sample] = []
    private(set) var counts: [String: Int] = ["app.scrollWheel": 0, "app.swipe": 0, "adapter.scrollWheel": 0]
    private(set) var dropped = 0
    var appMonitorRegisteredAtStart = false
    var elapsedSeconds = 0.0
    var stopReason: String? = nil

    mutating func append(_ sample: Sample) {
        let key = sample.source.rawValue + (sample.event.map { "." + $0.kind } ?? "")
        counts[key, default: 0] += 1
        if samples.count == Self.capacity { discardSample() }
        samples.append(sample)
    }
    private mutating func discardSample() {
        // Retain capture boundary snapshots even when a busy trackpad fills the ring.
        let index = samples.firstIndex { $0.source != .start && $0.source != .stop } ?? 0
        samples.remove(at: index); dropped += 1
    }
    func encoded() throws -> Data {
        var bounded = self
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var data = try encoder.encode(bounded)
        while data.count > Self.maximumBytes && !bounded.samples.isEmpty {
            bounded.discardSample()
            data = try encoder.encode(bounded)
        }
        return data
    }
}

@MainActor final class BrowseBackGestureDiagnostics: ObservableObject {
    static let shared = BrowseBackGestureDiagnostics()
    @Published private(set) var isActive = false
    private(set) var buffer = BrowseBackGestureDiagnosticBuffer()
    private let observers = NSHashTable<BrowseBackGestureView>.weakObjects()
    private let writer = DispatchQueue(label: "local.layrune.browse-back-diagnostics")
    private var monitor: Any?
    private var periodic: Timer?, expiry: Timer?
    private var started = 0.0
    private var destination: URL?
    private var status: ((String) -> Void)?

    func register(_ view: BrowseBackGestureView) {
        observers.add(view)
        if isActive { snapshot(view, source: .registration) }
    }
    func start(directory: URL, status: @escaping (String) -> Void) {
        guard !isActive else { return }
        buffer = .init(); started = ProcessInfo.processInfo.systemUptime
        destination = directory.appendingPathComponent("Diagnostics/browse-back-gesture.json")
        self.status = status
        isActive = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .swipe]) { [weak self] event in
            self?.capture(event)
            return event
        }
        buffer.appMonitorRegisteredAtStart = monitor != nil
        observers.allObjects.forEach { snapshot($0, source: .start) }
        periodic = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.export() }
        }
        expiry = Timer(timeInterval: 300, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop(reason: "timeout") }
        }
        RunLoop.main.add(periodic!, forMode: .common)
        RunLoop.main.add(expiry!, forMode: .common)
        status("返回手势诊断已开始（5 分钟），报告：\(destination!.path)")
        export()
    }
    func stop(reason: String = "explicit") {
        guard isActive else { return }
        observers.allObjects.forEach { snapshot($0, source: .stop) }
        if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil
        periodic?.invalidate(); expiry?.invalidate(); periodic = nil; expiry = nil
        isActive = false; buffer.stopReason = reason
        export(final: true)
        status = nil
    }
    private func capture(_ event: NSEvent) {
        guard isActive else { return }
        buffer.append(.init(source: .app, event: Self.scalars(event), observer: nil))
    }
    func captureAdapter(_ event: NSEvent, view: BrowseBackGestureView, gate: String?, recognized: Bool) {
        guard isActive else { return }
        buffer.append(.init(source: .adapter, event: Self.scalars(event), observer: observerSnapshot(view),
                            gate: gate ?? "eligible", recognized: recognized))
    }
    private func snapshot(_ view: BrowseBackGestureView, source: BrowseBackGestureDiagnosticBuffer.Sample.Source) {
        buffer.append(.init(source: source, event: nil, observer: observerSnapshot(view)))
    }
    private func observerSnapshot(_ view: BrowseBackGestureView) -> BrowseBackGestureDiagnosticBuffer.Observer {
        var snapshot = view.diagnosticSnapshot
        snapshot.childWindows = (view.window?.childWindows ?? []).prefix(8).map { window in
            .init(className: String(NSStringFromClass(type(of: window)).prefix(160)),
                  styleMask: window.styleMask.rawValue, level: window.level.rawValue,
                  visible: window.isVisible, ignoresMouseEvents: window.ignoresMouseEvents,
                  canBecomeKey: window.canBecomeKey, isKey: window.isKeyWindow, isSheet: window.sheetParent != nil)
        }
        return snapshot
    }
    private static func scalars(_ event: NSEvent) -> BrowseBackGestureDiagnosticBuffer.Event {
        let scroll = event.type == .scrollWheel
        func finite(_ value: Double) -> Double { value.isFinite ? value : 0 }
        return .init(kind: scroll ? "scrollWheel" : "swipe", timestamp: finite(event.timestamp),
                     phase: scroll ? event.phase.rawValue : 0, momentum: scroll ? event.momentumPhase.rawValue : 0,
                     x: finite(scroll ? event.scrollingDeltaX : event.deltaX),
                     y: finite(scroll ? event.scrollingDeltaY : event.deltaY),
                     inverted: scroll && event.isDirectionInvertedFromDevice,
                     precise: scroll && event.hasPreciseScrollingDeltas, windowKey: event.window?.isKeyWindow ?? false)
    }
    private func export(final: Bool = false) {
        guard let destination else { return }
        buffer.elapsedSeconds = ProcessInfo.processInfo.systemUptime - started
        let report = buffer, callback = status
        // Only an immutable value crosses queues; AppKit is queried exclusively on main.
        writer.async {
            let success: Bool
            do {
                let data = try report.encoded()
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: destination, options: .atomic)
                success = true
            } catch { success = false }
            if final || !success {
                DispatchQueue.main.async {
                    callback?(success ? "返回手势诊断已停止，报告：\(destination.path)" : "返回手势诊断报告写入失败。")
                }
            }
        }
    }
}
