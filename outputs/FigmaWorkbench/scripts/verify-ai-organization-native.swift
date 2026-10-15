import Foundation
import FigmaWorkbenchCore

// Test-only adapters: no Keychain API, URLSession, app window, or persistent preferences.
private final class MemoryDefaults: UserDefaults, @unchecked Sendable {
    private var values: [String: Any] = [:]
    override func data(forKey defaultName: String) -> Data? { values[defaultName] as? Data }
    override func set(_ value: Any?, forKey defaultName: String) { values[defaultName] = value }
    var serializedData: Data { values.values.compactMap { $0 as? Data }.reduce(Data(), +) }
}

private actor MemoryCredentials {
    private var values: [String: String] = [:]
    func read(_ reference: AIOrganizationCredentialReference) -> String? { values[reference.service + reference.account] }
    func save(_ reference: AIOrganizationCredentialReference, key: String) { values[reference.service + reference.account] = key }
    func delete(_ reference: AIOrganizationCredentialReference) { values.removeValue(forKey: reference.service + reference.account) }
}

private actor SyntheticService: AIOrganizationServing {
    enum Behavior { case valid, suspended, lateAfterCancellation, wrongProject, wrongRequest, untrustedFailure }
    var behavior: Behavior = .valid
    private(set) var organizationCalls = 0
    private(set) var chatCalls = 0
    private(set) var testCalls = 0
    func setBehavior(_ behavior: Behavior) { self.behavior = behavior }
    func testConnection(apiKey: String) async throws { testCalls += 1 }
    func chat(_ request: AIChatRequest, apiKey: String) async throws -> AIChatResponse {
        chatCalls += 1
        return AIChatResponse(text: "Synthetic response")
    }
    func organize(_ request: AIOrganizationRequest, apiKey: String, requestID: String) async throws -> AIOrganizationProposal {
        organizationCalls += 1
        let behavior = self.behavior
        if behavior == .suspended { try await Task.sleep(for: .seconds(10)) }
        if behavior == .lateAfterCancellation { try? await Task.sleep(for: .seconds(10)) }
        if behavior == .untrustedFailure {
            throw NSError(domain: "synthetic", code: 1, userInfo: [NSLocalizedDescriptionKey: "DO-NOT-DISPLAY-RAW-SERVICE-BODY"])
        }
        let item = request.items[0]
        let suggestions = request.dimensions.map { dimension in
            AIOrganizationSuggestion(itemID: item.id, dimension: dimension,
                before: AIOrganizationValidator.value(for: dimension, in: item),
                after: dimension == .platformTags ? "[\"ios\",\"web\"]" : "Suggested \(dimension.rawValue)",
                reason: "Synthetic organization rationale", evidence: "Synthetic checkout")
        }
        return AIOrganizationProposal(requestID: behavior == .wrongRequest ? "another-request" : requestID,
            projectID: behavior == .wrongProject ? "another-project" : request.projectID, suggestions: suggestions)
    }
    var calls: Int { organizationCalls + chatCalls + testCalls }
}

@MainActor
private struct Fixture {
    let defaults = MemoryDefaults()
    let credentials = MemoryCredentials()
    let service = SyntheticService()
    let controller: AIOrganizationController
    let dependencies: AIOrganizationDependencies
    init() {
        let credentials = credentials, service = service
        let dependencies = AIOrganizationDependencies(
            readKey: { reference, _ in await credentials.read(reference) },
            saveKey: { reference, value in await credentials.save(reference, key: value) },
            deleteKey: { reference in await credentials.delete(reference) },
            makeClient: { _ in service })
        self.dependencies = dependencies
        controller = AIOrganizationController(defaults: defaults, dependencies: dependencies)
    }
    func configure() async throws {
        try check(await controller.save(baseURL: "https://synthetic.invalid/v1", model: "synthetic-model", newKey: "synthetic-only"), "fixture configuration")
    }
}

private struct Failure: Error, CustomStringConvertible { let description: String }
private func check(_ condition: Bool, _ message: String) throws { if !condition { throw Failure(description: message) } }

@MainActor
private func waitUntil(_ message: String, condition: () async -> Bool) async throws {
    for _ in 0..<200 {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw Failure(description: "Timed out: " + message)
}

@MainActor
@main
private struct NativeAIRegression {
    static let request = AIOrganizationRequest(projectID: "synthetic-project", items: [
        AIOrganizationItem(id: "section-a", sourceTitle: "Synthetic checkout", localTitle: "Local checkout",
            summary: "Current summary", platformTags: ["ios"], notes: "Keep existing acceptance", sourceText: "Synthetic checkout requires a receipt.")
    ], dimensions: [.title, .summary, .platformTags, .handoffNotes])
    static var passed = 0
    static func run(_ name: String, _ test: () async throws -> Void) async throws {
        try await test(); passed += 1; print("PASS \(name)")
    }
    static func ready(_ fixture: Fixture, requestID: String = "synthetic-request") async throws -> AIOrganizationProposal {
        fixture.controller.generate(request, requestID: requestID)
        try await waitUntil("proposal") { !fixture.controller.isBusy }
        guard let proposal = fixture.controller.proposal else { throw Failure(description: "Expected a validated proposal") }
        return proposal
    }
    static func main() async {
        do {
            try await run("save, refresh and opening settings never send a request") {
                let f = Fixture(); try await f.configure(); await f.controller.refreshCredentialState()
                try check(await f.service.calls == 0, "Saving or refreshing sent a request")
                try check(f.controller.isConfigured, "Saved configuration unavailable")
                try check(!String(decoding: f.defaults.serializedData, as: UTF8.self).contains("synthetic-only"), "Key entered public preferences")
            }
            try await run("untouched settings form follows configuration refreshed from another window") {
                let old = AIOrganizationPreferences(baseURL: "https://old.invalid/v1", model: "old-model")
                let current = AIOrganizationPreferences(baseURL: "https://new.invalid/v1", model: "new-model")
                var draft = AIOrganizationSettingsDraft(settings: old)
                draft.refreshIfUnedited(from: old, to: current)
                try check(draft.baseURL == current.baseURL && draft.model == current.model && draft.newKey.isEmpty, "Unedited form retained stale settings")
                let next = AIOrganizationPreferences(baseURL: "https://latest.invalid/v1", model: "latest-model")
                draft.refreshIfUnedited(from: current, to: next)
                try check(draft.baseURL == next.baseURL && draft.model == next.model, "Unedited form missed a later update")
            }
            try await run("settings refresh preserves typed URL, model, and new key drafts") {
                let old = AIOrganizationPreferences(baseURL: "https://old.invalid/v1", model: "old-model")
                let current = AIOrganizationPreferences(baseURL: "https://new.invalid/v1", model: "new-model")
                var urlDraft = AIOrganizationSettingsDraft(settings: old)
                urlDraft.baseURL = "https://typed.invalid/v1"
                let expectedURL = urlDraft
                urlDraft.refreshIfUnedited(from: old, to: current)
                try check(urlDraft == expectedURL, "Refresh overwrote a typed URL")
                var modelDraft = AIOrganizationSettingsDraft(settings: old)
                modelDraft.model = "typed-model"
                let expectedModel = modelDraft
                modelDraft.refreshIfUnedited(from: old, to: current)
                try check(modelDraft == expectedModel, "Refresh overwrote a typed model")
                var keyDraft = AIOrganizationSettingsDraft(settings: old)
                keyDraft.newKey = "synthetic-new-input"
                let expectedKey = keyDraft
                keyDraft.refreshIfUnedited(from: old, to: current)
                try check(keyDraft == expectedKey, "Refresh changed the destination of a typed key")
            }
            try await run("credential origins normalize paths and isolate hosts and ports") {
                let a = AIOrganizationCredentialReference(url: URL(string: "https://EXAMPLE.invalid:443/v1")!)
                try check(a == AIOrganizationCredentialReference(url: URL(string: "https://example.invalid/custom")!), "Same origin did not share its credential reference")
                try check(a != AIOrganizationCredentialReference(url: URL(string: "https://other.invalid/v1")!), "Cross-host reference collision")
                try check(a != AIOrganizationCredentialReference(url: URL(string: "https://example.invalid:8443/v1")!), "Cross-port reference collision")
            }
            try await run("blank key is preserved only for the matching origin") {
                let f = Fixture(); try await f.configure()
                try check(await f.controller.save(baseURL: "https://synthetic.invalid/custom", model: "other-model", newKey: ""), "Same-origin save failed")
                try check(f.controller.credentialState == .saved, "Same-origin key was lost")
                try check(await f.controller.save(baseURL: "https://other.invalid/v1", model: "other-model", newKey: ""), "Other-origin save failed")
                try check(f.controller.credentialState == .missing, "Key copied to another origin")
            }
            try await run("idle controller refreshes settings saved by another window") {
                let f = Fixture(); try await f.configure()
                let other = AIOrganizationController(defaults: f.defaults, dependencies: f.dependencies)
                try check(await f.controller.save(baseURL: "https://other.invalid/v1", model: "changed-model", newKey: ""), "Settings update failed")
                await other.refreshCredentialState()
                try check(other.settings.model == "changed-model" && other.credentialState == .missing, "Other window retained stale configuration")
                try check(await f.service.calls == 0, "Refresh sent a request")
            }
            try await run("cancel stops an active request without publishing a proposal") {
                let f = Fixture(); try await f.configure(); await f.service.setBehavior(.suspended)
                f.controller.generate(request, requestID: "cancel-request")
                try await waitUntil("request started") { await f.service.organizationCalls == 1 }
                f.controller.cancel()
                try await waitUntil("cancel completed") { !f.controller.isBusy }
                try check(f.controller.stage == .cancelled && f.controller.proposal == nil, "Cancellation published a proposal")
            }
            try await run("late transport success after cancellation remains ignored") {
                let f = Fixture(); try await f.configure(); await f.service.setBehavior(.lateAfterCancellation)
                f.controller.generate(request, requestID: "late-request")
                try await waitUntil("request started") { await f.service.organizationCalls == 1 }
                f.controller.cancel()
                try await waitUntil("cancel completed") { !f.controller.isBusy }
                try check(f.controller.stage == .cancelled && f.controller.proposal == nil, "Late response escaped cancellation")
            }
            try await run("generation and an unchecked draft cannot apply changes") {
                let f = Fixture(); try await f.configure(); let proposal = try await ready(f)
                let draft = try AIOrganizationReviewDraft(request: request, proposal: proposal, expectedRequestID: "synthetic-request")
                var calls = 0
                try check(draft.selectedIDs.isEmpty, "Suggestions selected automatically")
                let outcome = try await draft.apply { _ in calls += 1; return true }
                try check(calls == 0 && outcome == .nothingSelected, "Unchecked suggestions were applied")
                try check(f.controller.stage == .ready, "Generation should stop at review")
            }
            try await run("explicit apply sends only checked, edited values and preserves evidence") {
                let f = Fixture(); try await f.configure(); let proposal = try await ready(f)
                var draft = try AIOrganizationReviewDraft(request: request, proposal: proposal, expectedRequestID: "synthetic-request")
                let title = proposal.suggestions.first { $0.dimension == .title }!
                draft.selectedIDs = [title.id]; draft.editedAfter[title.id] = "Edited checkout"
                var delivered: [AIOrganizationSuggestion] = []; var calls = 0
                let outcome = try await draft.apply { delivered = $0; calls += 1; return true }
                try check(outcome == .applied(1) && calls == 1 && delivered.count == 1, "Apply did not deliver the checked subset exactly once")
                try check(delivered[0].after == "Edited checkout" && delivered[0].before == title.before && delivered[0].evidence == title.evidence, "Edited value or original baseline/evidence changed")
            }
            try await run("rejected apply retains the draft for retry") {
                let f = Fixture(); try await f.configure(); let proposal = try await ready(f)
                var draft = try AIOrganizationReviewDraft(request: request, proposal: proposal, expectedRequestID: "synthetic-request")
                let suggestion = proposal.suggestions[0]
                draft.selectedIDs = [suggestion.id]; draft.editedAfter[suggestion.id] = "Preserved edit"
                let outcome = try await draft.apply { _ in false }
                try check(outcome == .rejected && draft.editedAfter[suggestion.id] == "Preserved edit" && draft.selectedIDs.contains(suggestion.id), "Rejected apply lost draft state")
            }
            try await run("invalid edits and unknown selection IDs never reach onApply") {
                let f = Fixture(); try await f.configure(); let proposal = try await ready(f)
                var draft = try AIOrganizationReviewDraft(request: request, proposal: proposal, expectedRequestID: "synthetic-request")
                let title = proposal.suggestions.first { $0.dimension == .title }!
                draft.selectedIDs = [title.id]; draft.editedAfter[title.id] = "invalid\ntitle"
                var calls = 0; var rejected = false
                do { _ = try await draft.apply { _ in calls += 1; return true } } catch { rejected = true }
                try check(rejected && calls == 0, "Invalid edit reached onApply")
                draft.selectedIDs = ["unknown"]
                rejected = false
                do { _ = try await draft.apply { _ in calls += 1; return true } } catch { rejected = true }
                try check(rejected && calls == 0, "Unknown selected ID reached onApply")
            }
            try await run("cross-project proposal is rejected by controller and review") {
                let f = Fixture(); try await f.configure(); await f.service.setBehavior(.wrongProject)
                f.controller.generate(request, requestID: "isolated-request")
                try await waitUntil("rejection") { !f.controller.isBusy }
                try check(f.controller.proposal == nil && f.controller.errorMessage != nil, "Controller accepted another project's proposal")
                let foreign = AIOrganizationProposal(requestID: "isolated-request", projectID: "other-project", suggestions: [])
                try check(!AIOrganizationReviewDraft.matches(foreign, projectID: request.projectID, requestID: "isolated-request"), "Review matched another project")
                var rejected = false
                do { _ = try AIOrganizationReviewDraft(request: request, proposal: foreign, expectedRequestID: "isolated-request") } catch { rejected = true }
                try check(rejected, "Draft accepted another project's proposal")
            }
            try await run("same-project response from another request cannot enter review") {
                let f = Fixture(); try await f.configure(); await f.service.setBehavior(.wrongRequest)
                f.controller.generate(request, requestID: "owned-request")
                try await waitUntil("rejection") { !f.controller.isBusy }
                try check(f.controller.proposal == nil && f.controller.errorMessage != nil, "Controller accepted another request's proposal")
                let foreign = AIOrganizationProposal(requestID: "other-request", projectID: request.projectID, suggestions: [])
                try check(!AIOrganizationReviewDraft.matches(foreign, projectID: request.projectID, requestID: "owned-request"), "Review accepted same-project foreign request")
                var rejected = false
                do { _ = try AIOrganizationReviewDraft(request: request, proposal: foreign, expectedRequestID: "owned-request") } catch { rejected = true }
                try check(rejected, "Draft accepted same-project foreign request")
            }
            try await run("separate review controllers keep independent proposals") {
                let f = Fixture(); try await f.configure(); let first = try await ready(f, requestID: "first-window")
                let other = AIOrganizationController(defaults: f.defaults, dependencies: f.dependencies)
                other.resetResults(); await other.refreshCredentialState()
                try check(f.controller.proposal?.requestID == first.requestID, "Opening a second review erased the first proposal")
                other.generate(request, requestID: "second-window")
                try await waitUntil("second proposal") { !other.isBusy }
                try check(other.proposal?.requestID == "second-window" && f.controller.proposal?.requestID == "first-window", "Review controllers shared result state")
            }
            try await run("busy organization blocks chat and untrusted errors stay sanitized") {
                let f = Fixture(); try await f.configure(); await f.service.setBehavior(.suspended)
                f.controller.generate(request)
                try await waitUntil("request started") { await f.service.organizationCalls == 1 }
                var rejected = false
                do { _ = try await f.controller.chat(AIChatRequest(messages: [.init(role: .user, content: "Synthetic message")])) } catch { rejected = true }
                let chatCalls = await f.service.chatCalls
                try check(rejected && chatCalls == 0, "Busy chat reached the transport")
                f.controller.cancel(); try await waitUntil("cancel") { !f.controller.isBusy }
                await f.service.setBehavior(.untrustedFailure); f.controller.generate(request)
                try await waitUntil("sanitized failure") { !f.controller.isBusy }
                try check(f.controller.errorMessage != nil && !(f.controller.errorMessage ?? "").contains("DO-NOT-DISPLAY"), "Raw service error exposed")
            }
            print("Native AI regression: \(passed) checks passed; synthetic in-memory data only.")
        } catch {
            fputs("FAIL native AI regression: \(error)\n", stderr)
            exit(1)
        }
    }
}
