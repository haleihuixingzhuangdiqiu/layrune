import AppKit
import SwiftUI
import FigmaWorkbenchCore

// This executable is QA only. It has no .app bundle and is never installed or registered.
private final class PreviewDefaults: UserDefaults, @unchecked Sendable {
    private var values: [String: Any] = [:]
    override func data(forKey defaultName: String) -> Data? { values[defaultName] as? Data }
    override func set(_ value: Any?, forKey defaultName: String) { values[defaultName] = value }
}
private actor PreviewCredentials {
    private var values: [String: String] = [:]
    func read(_ ref: AIOrganizationCredentialReference) -> String? { values[ref.account] }
    func save(_ ref: AIOrganizationCredentialReference, _ value: String) { values[ref.account] = value }
    func delete(_ ref: AIOrganizationCredentialReference) { values.removeValue(forKey: ref.account) }
}
private actor PreviewService: AIOrganizationServing {
    func testConnection(apiKey: String) async throws { try await Task.sleep(for: .seconds(1)) }
    func chat(_ request: AIChatRequest, apiKey: String) async throws -> AIChatResponse { AIChatResponse(text: "Synthetic response") }
    func organize(_ request: AIOrganizationRequest, apiKey: String, requestID: String) async throws -> AIOrganizationProposal {
        // Deliberate short wait makes cancellation visibly testable without any network call.
        try await Task.sleep(for: .seconds(3))
        let suggestions = request.items.flatMap { item in request.dimensions.map { dimension in
            let after: String
            switch dimension {
            case .title: after = "Checkout and receipt"
            case .summary: after = "Implement checkout with receipt confirmation. Preserve the existing payment flow and verify the empty and error states."
            case .platformTags: after = "[\"ios\",\"web\"]"
            case .handoffNotes: after = "Run UI acceptance for checkout, receipt confirmation, and retry. Include verification evidence in the development handoff."
            }
            return AIOrganizationSuggestion(itemID: item.id, dimension: dimension,
                before: AIOrganizationValidator.value(for: dimension, in: item), after: after,
                reason: "Synthetic example: keep the local record focused on the implementation scope.", evidence: "Synthetic checkout")
        }}
        return AIOrganizationProposal(requestID: requestID, projectID: request.projectID, suggestions: suggestions)
    }
}

@MainActor
private final class PreviewState: ObservableObject {
    let controller: AIOrganizationController
    let reportURL: URL
    @Published var applyAttempts = 0
    @Published var acceptedCount = 0
    @Published var failFirstApply = true
    @Published var allowDefaultSelection = true
    let items = [
        AIOrganizationItem(id: "synthetic-section-a", sourceTitle: "Synthetic checkout and receipt states", localTitle: "Checkout module",
            summary: "Existing summary: checkout, confirmation, retry, and receipt.", platformTags: ["ios"],
            notes: "Keep the existing acceptance requirements and include a before/after screenshot.", sourceText: "Synthetic checkout requires a receipt. Cover payment retry and confirmation states."),
        AIOrganizationItem(id: "synthetic-section-b", sourceTitle: "Synthetic checkout details with a deliberately long readable source name", localTitle: "",
            summary: "Synthetic checkout supporting details.", platformTags: [], notes: "", sourceText: "Synthetic checkout includes optional delivery information.")
    ]
    init(reportURL: URL) {
        self.reportURL = reportURL
        let credentials = PreviewCredentials(), service = PreviewService()
        controller = AIOrganizationController(defaults: PreviewDefaults(), dependencies: AIOrganizationDependencies(
            readKey: { ref, _ in await credentials.read(ref) },
            saveKey: { ref, key in await credentials.save(ref, key) },
            deleteKey: { ref in await credentials.delete(ref) }, makeClient: { _ in service }))
    }
    func configure() async { _ = await controller.save(baseURL: "https://synthetic.invalid/v1", model: "synthetic-preview", newKey: "synthetic-only") }
    func apply(_ changes: [AIOrganizationSuggestion]) async -> Bool {
        applyAttempts += 1
        let accepted = !failFirstApply || applyAttempts > 1
        if accepted { acceptedCount = changes.count }
        // Only synthetic data goes to an explicitly supplied QA path.
        let record = PreviewApplyRecord(attempt: applyAttempts, accepted: accepted, changes: changes)
        do { try JSONEncoder().encode(record).write(to: reportURL, options: .atomic) }
        catch { return false }
        return accepted
    }
}
private struct PreviewApplyRecord: Codable {
    let attempt: Int
    let accepted: Bool
    let changes: [AIOrganizationSuggestion]
}

private struct PreviewHost: View {
    @ObservedObject var state: PreviewState
    @State private var presented = false
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Figman AI review · synthetic native QA").font(.title2.weight(.semibold))
            Text("Actual production review UI with in-memory configuration, credentials, and transport. No AI request, Keychain access, project data, or .app installation.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("Reject the first Apply to check the fixed error message", isOn: $state.failFirstApply)
            Toggle("Select the first section initially", isOn: $state.allowDefaultSelection)
            Text("Generate waits three seconds so Cancel can be tested. Review starts with all suggestions unchecked.")
                .fixedSize(horizontal: false, vertical: true)
            Button("Open actual AI review") { presented = true }.buttonStyle(FigmanPrimaryButtonStyle())
            Text("Apply callbacks: \(state.applyAttempts) · accepted changes: \(state.acceptedCount)").monospacedDigit()
            Text("Synthetic callback evidence: \(state.reportURL.path)").font(.caption).textSelection(.enabled)
        }.padding(28).frame(width: 690)
        .sheet(isPresented: $presented) {
            AIOrganizationSheet(controller: state.controller, projectID: "synthetic-native-qa", items: state.items,
                initialGuidance: "Keep titles concise and preserve existing acceptance requirements.", allowDefaultSelection: state.allowDefaultSelection,
                onApply: state.apply)
        }
        .task { await state.configure(); presented = true }
    }
}

@MainActor
private final class PreviewAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var window: NSWindow?
    func applicationDidFinishLaunching(_ notification: Notification) {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let state = PreviewState(reportURL: directory.appendingPathComponent("synthetic-apply.json"))
        let view = PreviewHost(state: state).environment(\.locale, L10n.locale)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 750, height: 450),
            styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Figman AI Review — Synthetic QA"
        window.contentView = NSHostingView(rootView: view)
        window.isReleasedWhenClosed = false; window.delegate = self
        self.window = window
        window.center(); window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    func windowWillClose(_ notification: Notification) { NSApp.terminate(nil) }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
private struct PreviewApp {
    @MainActor static func main() {
        guard CommandLine.arguments.count == 2 else { fputs("Supply the synthetic QA output directory.\n", stderr); exit(2) }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = PreviewAppDelegate(); app.delegate = delegate
        app.run()
        withExtendedLifetime(delegate) {}
    }
}
