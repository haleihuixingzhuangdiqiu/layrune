import Foundation
import SwiftUI
import FigmaWorkbenchCore

/// Deliberately inaccessible from normal UI. Only a fresh, explicitly named temporary
/// workspace may host the production review sheet with an entirely in-memory service.
enum AIReviewFixtureGate {
    struct Launch: Equatable {
        let workspace: URL
        let arguments: [String]
    }

    enum Disposition: Equatable {
        case notRequested
        case accepted(Launch)
        case rejected
    }

    /// A rejected explicit fixture request must never be confused with a normal
    /// launch: restarting a used fixture directory is intentionally rejected.
    static func classify(arguments: [String], environment: [String: String] = [:],
                         temporaryRoots: [URL] = [FileManager.default.temporaryDirectory, URL(fileURLWithPath: "/private/tmp", isDirectory: true)],
                         fileManager: FileManager = .default) -> Disposition {
        let requested = arguments.contains("--ai-review-fixture") ||
            environment["LAYRUNE_AI_REVIEW_FIXTURE"] != nil || environment["LAYRUNE_AI_REVIEW_WORKSPACE"] != nil
        guard requested else { return .notRequested }
        guard let fixture = launch(arguments: arguments, environment: environment,
                                   temporaryRoots: temporaryRoots, fileManager: fileManager) else { return .rejected }
        return .accepted(fixture)
    }

    /// A temporary QA bundle may supply these two exact values through LSEnvironment.
    /// Validate before constructing AppModel, so the review host and its supporting
    /// services share one offline workspace rather than the user's project directory.
    static func launch(arguments: [String], environment: [String: String] = [:],
                       temporaryRoots: [URL] = [FileManager.default.temporaryDirectory, URL(fileURLWithPath: "/private/tmp", isDirectory: true)],
                       fileManager: FileManager = .default) -> Launch? {
        let mode = environment["LAYRUNE_AI_REVIEW_FIXTURE"]
        let path = environment["LAYRUNE_AI_REVIEW_WORKSPACE"]
        var effectiveArguments = arguments
        if mode != nil || path != nil {
            guard mode == "1", let path, path.hasPrefix("/"),
                  !arguments.contains(where: { ["--ai-review-fixture", "--offline-test", "--workspace"].contains($0) }) else { return nil }
            effectiveArguments += ["--ai-review-fixture", "--offline-test", "--workspace", path]
        }
        guard let directory = workspace(arguments: effectiveArguments, temporaryRoots: temporaryRoots, fileManager: fileManager) else { return nil }
        return Launch(workspace: directory, arguments: effectiveArguments)
    }

    static func workspace(arguments: [String],
                          temporaryRoots: [URL] = [FileManager.default.temporaryDirectory, URL(fileURLWithPath: "/private/tmp", isDirectory: true)],
                          fileManager: FileManager = .default) -> URL? {
        guard arguments.filter({ $0 == "--ai-review-fixture" }).count == 1,
              arguments.filter({ $0 == "--offline-test" }).count == 1,
              arguments.filter({ $0 == "--workspace" }).count == 1,
              let index = arguments.firstIndex(of: "--workspace"), arguments.indices.contains(index + 1),
              arguments[index + 1].hasPrefix("/") else { return nil }
        let input = URL(fileURLWithPath: arguments[index + 1], isDirectory: true).standardizedFileURL
        let resolved = input.resolvingSymlinksInPath().standardizedFileURL
        let name = resolved.lastPathComponent
        guard name.hasPrefix("layrune-ai-review-"), name.count > "layrune-ai-review-".count,
              name.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == "-" }),
              temporaryRoots.map({ $0.resolvingSymlinksInPath().standardizedFileURL.path })
                .contains(resolved.deletingLastPathComponent().path),
              let attributes = try? fileManager.attributesOfItem(atPath: input.path),
              attributes[.type] as? FileAttributeType == .typeDirectory,
              let contents = try? fileManager.contentsOfDirectory(atPath: resolved.path), contents.isEmpty else { return nil }
        // The final directory itself must never be an alias, including an alias to a
        // different empty temporary directory. Standard /tmp aliases remain usable.
        guard input.lastPathComponent == resolved.lastPathComponent,
              input.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(input.lastPathComponent).standardizedFileURL.path == resolved.path else { return nil }
        return resolved
    }
}

private final class AIReviewFixtureDefaults: UserDefaults, @unchecked Sendable {
    private var values: [String: Any] = [:]
    override func data(forKey defaultName: String) -> Data? { values[defaultName] as? Data }
    override func set(_ value: Any?, forKey defaultName: String) { values[defaultName] = value }
}

private actor AIReviewFixtureStorage {
    private var keys: [String: String] = [:]
    private var generated = 0
    func read(_ reference: AIOrganizationCredentialReference) -> String? { keys[reference.account] }
    func save(_ reference: AIOrganizationCredentialReference, _ value: String) { keys[reference.account] = value }
    func delete(_ reference: AIOrganizationCredentialReference) { keys.removeValue(forKey: reference.account) }
    func didGenerate() { generated += 1 }
    func generationCount() -> Int { generated }
}

private struct AIReviewFixtureService: AIOrganizationServing {
    let storage: AIReviewFixtureStorage
    func testConnection(apiKey: String) async throws { try Task.checkCancellation() }
    func chat(_ request: AIChatRequest, apiKey: String) async throws -> AIChatResponse {
        throw AIOrganizationError.invalidInput // This fixture has no chat route.
    }
    func organize(_ request: AIOrganizationRequest, apiKey: String, requestID: String) async throws -> AIOrganizationProposal {
        guard request.projectID == "synthetic-ai-review",
              request.items.allSatisfy({ AIReviewFixtureState.itemIDs.contains($0.id) }) else {
            throw AIOrganizationError.invalidInput
        }
        try await Task.sleep(for: .milliseconds(300))
        try Task.checkCancellation()
        let suggestions = request.items.flatMap { item in
            request.dimensions.map { dimension in
                let after: String
                switch dimension {
                case .title: after = item.id == "synthetic-section-a" ? "合成 A · 登录与验证码" : "合成 B · 账户设置"
                case .summary: after = item.id == "synthetic-section-a" ? "合成建议 A：处理登录与验证码状态。" : "合成建议 B：处理账户资料与设置。"
                case .platformTags: after = "[\"ios\",\"web\"]"
                case .handoffNotes: after = "合成建议：完成界面验收并保留测试证据。"
                }
                return AIOrganizationSuggestion(itemID: item.id, dimension: dimension,
                    before: AIOrganizationValidator.value(for: dimension, in: item), after: after,
                    reason: "本地合成响应，仅验证审核交互。", evidence: item.sourceText)
            }
        }
        await storage.didGenerate()
        return AIOrganizationProposal(requestID: requestID, projectID: request.projectID, suggestions: suggestions)
    }
}

@MainActor
private final class AIReviewFixtureState: ObservableObject {
    nonisolated static let itemIDs: Set<String> = ["synthetic-section-a", "synthetic-section-b"]
    let controller: AIOrganizationController
    let directory: URL
    let items = [
        AIOrganizationItem(id: "synthetic-section-a", sourceTitle: "合成分区 A · 登录", localTitle: "", summary: "合成原摘要 A", platformTags: [], notes: "", sourceText: "合成资料 A：登录与验证码状态。"),
        AIOrganizationItem(id: "synthetic-section-b", sourceTitle: "合成分区 B · 设置", localTitle: "", summary: "合成原摘要 B", platformTags: [], notes: "", sourceText: "合成资料 B：账户资料与设置。")
    ]
    private let storage: AIReviewFixtureStorage
    @Published private(set) var ready = false
    @Published private(set) var applyCallbacks = 0
    @Published private(set) var reportError: String?

    init(directory: URL) {
        self.directory = directory
        let storage = AIReviewFixtureStorage()
        self.storage = storage
        let service = AIReviewFixtureService(storage: storage)
        controller = AIOrganizationController(defaults: AIReviewFixtureDefaults(), dependencies: AIOrganizationDependencies(
            readKey: { reference, _ in await storage.read(reference) },
            saveKey: { reference, key in await storage.save(reference, key) },
            deleteKey: { reference in await storage.delete(reference) },
            makeClient: { _ in service }))
    }

    func configure() async {
        guard !ready else { return }
        ready = await controller.save(baseURL: "https://synthetic.invalid/v1", model: "local-synthetic-review", newKey: "synthetic-only")
        await writeReport()
    }
    func rejectApply(_ changes: [AIOrganizationSuggestion]) async -> Bool {
        applyCallbacks += 1
        await writeReport()
        return false // Never reaches any project store, including an isolated one.
    }
    func writeReport() async {
        let generations = await storage.generationCount()
        let report: [String: Any] = [
            "fixture": "offline-ai-review", "syntheticOnly": true,
            "generationCount": generations, "applyCallbackCount": applyCallbacks,
            "appliedChanges": 0, "networkRequests": 0, "keychainAccesses": 0,
            "persistentPreferencesWrites": 0, "projectStoreWrites": 0
        ]
        do {
            let manager = FileManager.default
            guard directory.resolvingSymlinksInPath().standardizedFileURL.path == directory.path,
                  try manager.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
            let url = directory.appendingPathComponent("ai-review-fixture-report.json")
            if manager.fileExists(atPath: url.path) {
                guard try manager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeRegular else {
                    throw CocoaError(.fileWriteInvalidFileName)
                }
            }
            try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: url, options: .atomic)
            reportError = nil
        } catch { reportError = "合成验收记录无法保存；未修改任何项目。" }
    }
}

struct AIReviewFixtureHost: View {
    @StateObject private var state: AIReviewFixtureState
    @State private var presented = false
    init(directory: URL) { _state = StateObject(wrappedValue: AIReviewFixtureState(directory: directory)) }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            AIReviewFixtureNotice()
            Text("复用正式 AI 审核界面；所有建议由本机合成。只验证分区草稿、恢复单条建议及退出确认。")
                .fixedSize(horizontal: false, vertical: true)
            Button("打开合成审核") { presented = true }.disabled(!state.ready)
            Text("应用回调：\(state.applyCallbacks) · 已写入项目：0").monospacedDigit()
            if let error = state.reportError { Text(error).foregroundStyle(.red) }
            Text(state.directory.path).font(.caption).textSelection(.enabled)
        }
        .padding(28).frame(minWidth: 720, minHeight: 440, alignment: .topLeading)
        .sheet(isPresented: $presented) {
            VStack(spacing: 0) {
                Text("离线合成验收 · 不调用 AI · 不写入项目").font(.headline).padding(10)
                    .frame(maxWidth: .infinity).background(Color.orange.opacity(0.12))
                AIOrganizationSheet(controller: state.controller, projectID: "synthetic-ai-review", items: state.items,
                    initiallySelectedIDs: AIReviewFixtureState.itemIDs,
                    initialGuidance: "离线合成资料，仅验证交互。", onApply: state.rejectApply)
            }
        }
        .task { await state.configure(); if state.ready { presented = true } }
        .onReceive(state.controller.$proposal) { _ in Task { await state.writeReport() } }
        .onChange(of: presented) { _, _ in Task { await state.writeReport() } }
    }
}

struct AIReviewFixtureNotice: View {
    var body: some View {
        Label("Layrune · 离线合成验收（无网络、无钥匙串、无真实资料）", systemImage: "testtube.2")
            .font(.title3.weight(.semibold)).padding(12)
    }
}
