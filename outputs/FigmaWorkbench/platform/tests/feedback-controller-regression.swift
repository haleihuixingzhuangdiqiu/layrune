import Foundation
import FigmaWorkbenchCore

/// Runs the actual controller against an isolated loopback service. No Keychain or user data.
@main struct FeedbackControllerRegression {
    @MainActor static func main() async throws {
        let package = URL(fileURLWithPath:CommandLine.arguments[1])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("figman-feedback-regression-" + UUID().uuidString)
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath:"/usr/bin/env")
        process.arguments = ["node", package.appendingPathComponent("platform/tests/client-fixture.mjs").path, directory.appendingPathComponent("service").path]
        process.standardInput = input; process.standardOutput = output; process.standardError = Pipe()
        try process.run()
        defer { try? input.fileHandleForWriting.write(contentsOf:Data("stop\n".utf8)); process.waitUntilExit(); try? FileManager.default.removeItem(at:directory) }
        let first = String(data:output.fileHandleForReading.availableData,encoding:.utf8)!.trimmingCharacters(in:.whitespacesAndNewlines)
        guard let port = Int(first) else { throw RegressionError.failed }
        let configuration = try PlatformConfiguration(serviceURL:URL(string:"http://127.0.0.1:\(port)")!,allowsLocalTest:true)
        var failed = 0
        func check(_ condition:Bool,_ label:String) { FileHandle.standardOutput.write(Data("\(condition ? "PASS" : "FAIL"): \(label)\n".utf8)); if !condition { failed += 1 } }

        let unicode = PlatformController(configuration:configuration,outboxURL:directory.appendingPathComponent("unicode.json"),ephemeralSession:true)
        await unicode.signIn(email:"unicode@example.test",password:"Synthetic-feedback-only-password",register:true)
        check(unicode.account != nil,"isolated synthetic account signed in")
        _ = await unicode.submitFeedback(String(repeating:"😀",count:2500))
        check(unicode.pendingFeedbackCount == 0,"2500 emoji accepted by Swift and server without stranded feedback")

        let path = directory.appendingPathComponent("queue.json")
        let controller = PlatformController(configuration:configuration,outboxURL:path,ephemeralSession:true)
        await controller.signIn(email:"queue@example.test",password:"Synthetic-feedback-only-password",register:true)
        guard let user = controller.account?.user else { throw RegressionError.failed }
        let store = PlatformFeedbackOutbox(url:path)
        let bad = PendingPlatformFeedback(serviceOrigin:configuration.serviceURL.absoluteString,userID:user.id,message:String(repeating:"x",count:4001))
        let good = PendingPlatformFeedback(serviceOrigin:configuration.serviceURL.absoluteString,userID:user.id,message:"Synthetic valid feedback behind an invalid item")
        // Seed the on-disk legacy format: new submissions now reject this invalid item before enqueue.
        try JSONEncoder().encode([bad,good]).write(to:path)
        await controller.retryFeedback()
        let remaining = try await store.items(serviceOrigin:configuration.serviceURL.absoluteString,userID:user.id)
        check(remaining.count == 1 && remaining.first?.id == bad.id,"permanent first failure retained without starving later valid feedback")
        check(controller.pendingFeedback.first?.failure == .invalidInput,"permanent failure is visible to the account UI")
        let corrected=await controller.editFeedback(bad.id,text:"Corrected synthetic feedback")
        check(corrected && controller.pendingFeedbackCount == 0,"editing and retrying rejected feedback completes normally")
        check(controller.feedbackHistory.first?.id != bad.id && controller.feedbackHistory.first?.revisions?.first?.message == bad.message,"new request key and original failed content remain visible after delivery")
        let reopened=PlatformController(configuration:configuration,outboxURL:path,ephemeralSession:true)
        await reopened.signIn(email:"queue@example.test",password:"Synthetic-feedback-only-password",register:false)
        check(reopened.feedbackHistory.count == 1,"correction history survives controller restart and re-login")
        await reopened.signOut()
        check(reopened.pendingFeedback.isEmpty && reopened.feedbackHistory.isEmpty,"sign-out clears account feedback UI without deleting records")
        FileHandle.standardOutput.write(Data("Feedback controller regression: \(failed) failed\n".utf8))
        if failed != 0 { throw RegressionError.failed }
    }
    enum RegressionError: Error { case failed }
}
