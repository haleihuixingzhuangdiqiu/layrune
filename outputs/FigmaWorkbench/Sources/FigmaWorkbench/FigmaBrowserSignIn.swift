import AppKit
import AuthenticationServices
import Foundation
import FigmaWorkbenchCore

/// Uses the system authentication browser. No embedded WebView or credential-bearing URL logging.
@MainActor final class FigmaBrowserSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var continuation: CheckedContinuation<URL, Error>?
    private var timeout: Task<Void, Never>?
    private var operationID: UUID?

    func authenticate(_ attempt: FigmaOAuthAttempt) async throws -> URL {
        cancel()
        let id = UUID()
        operationID = id
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                let browser = ASWebAuthenticationSession(url: attempt.authorizationURL, callbackURLScheme: "figman") { [weak self] url, error in
                    Task { @MainActor in
                        guard let self, self.operationID == id else { return }
                        if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                            self.finish(.failure(CancellationError()))
                        } else if error != nil || url == nil {
                            self.finish(.failure(FigmaBrowserSignInError.browserFailed))
                        } else if let url { self.finish(.success(url)) }
                    }
                }
                browser.presentationContextProvider = self
                browser.prefersEphemeralWebBrowserSession = false
                self.session = browser
                guard browser.start() else { self.finish(.failure(FigmaBrowserSignInError.browserFailed)); return }
                self.timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(600)) } catch { return }
                    guard let self, self.operationID == id else { return }
                    self.session?.cancel()
                    self.finish(.failure(FigmaBrowserSignInError.timedOut))
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard self?.operationID == id else { return }
                self?.cancel()
            }
        }
    }

    func cancel() {
        session?.cancel()
        finish(.failure(CancellationError()))
    }

    private func finish(_ result: Result<URL, Error>) {
        let pending = continuation
        continuation = nil; operationID = nil
        session = nil; timeout?.cancel(); timeout = nil
        pending?.resume(with: result)
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
    }
}

private enum FigmaBrowserSignInError: LocalizedError {
    case browserFailed, timedOut
    var errorDescription: String? {
        switch self {
        case .browserFailed: return L10n.tr("无法启动或完成系统浏览器登录。请重试，现有授权保持不变。", "Could not open or complete browser sign-in. Retry; existing authorization is preserved.")
        case .timedOut: return L10n.tr("网页登录等待超时，请重新发起。现有授权保持不变。", "Browser sign-in timed out. Retry; existing authorization is preserved.")
        }
    }
}
