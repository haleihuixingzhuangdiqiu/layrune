import Foundation
@main struct VerifyCodexHandoff {
    static func main() async throws {
        guard CommandLine.arguments.count == 4 else { fatalError("workspace bundle output") }
        let workspace = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let bundle = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let plan = try CodexExecutionPlan(workspace: workspace, exportDirectory: bundle, additionalPrompt: "Synthetic acceptance only. Create handoff-proof.txt containing exactly FIGMAN_CODEX_HANDOFF_OK. Do not send messages, modify other files, or install dependencies.")
        let result = try await CodexExecutionRunner().run(plan) { update in
            if update.threadID != nil && update.started { print("Codex conversation created and turn started") }
        }
        let proof = (try? String(contentsOf: workspace.appendingPathComponent("handoff-proof.txt"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)) == "FIGMAN_CODEX_HANDOFF_OK"
        let audit: [String: Any] = ["threadID": result.threadID ?? "", "started": result.started, "completed": result.completed, "failed": result.failed, "proofFileMatches": proof, "passed": result.succeeded && proof, "adapter": "CodexExecutionRunner", "scope": "synthetic isolated workspace"]
        try JSONSerialization.data(withJSONObject: audit, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: CommandLine.arguments[3]), options: .atomic)
        print("passed=\(result.succeeded && proof)")
    }
}
