import Foundation

/// One delegate per request. Only byte counts cross this boundary; raw task errors and URLs do not.
final class FigmaDownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let progress: (@Sendable (FigmaRequestProgress) -> Void)?
    private let clock: @Sendable () -> TimeInterval
    private let lock = NSLock()
    private var lastEmission: TimeInterval?
    private var receivedBytes: Int64 = 0
    private var expectedBytes: Int64?
    private var stopped = false

    init(progress: (@Sendable (FigmaRequestProgress) -> Void)?,
         clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.progress = progress
        self.clock = clock
        super.init()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        // A task delegate overrides the session delegate. Never let the PAT follow a redirect.
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        if let response = downloadTask.response as? HTTPURLResponse,
           !(200..<300).contains(response.statusCode) { return }
        let total = Self.usableTotal(totalBytesExpectedToWrite, bytes: totalBytesWritten, response: downloadTask.response)
        let event: FigmaRequestProgress? = locked {
            guard !stopped, totalBytesWritten >= receivedBytes, totalBytesWritten >= 0 else { return nil }
            receivedBytes = totalBytesWritten
            expectedBytes = total
            let now = clock()
            guard lastEmission == nil || now - lastEmission! >= 0.3 else { return nil }
            lastEmission = now
            return .downloading(bytes: receivedBytes, total: expectedBytes)
        }
        if let event { progress?(event) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        // download(for:delegate:) owns completion and returns its temporary URL to the caller.
        // Do not move, publish, or delete that location from this progress callback.
    }

    func reportCompletion(bytes: Int64, response: URLResponse) {
        let event: FigmaRequestProgress? = locked {
            guard !stopped else { return nil }
            stopped = true
            receivedBytes = max(receivedBytes, max(0, bytes))
            expectedBytes = Self.usableTotal(expectedBytes ?? response.expectedContentLength,
                                            bytes: receivedBytes, response: response)
            return .downloading(bytes: receivedBytes, total: expectedBytes)
        }
        if let event { progress?(event) }
    }

    func stopReporting() { locked { stopped = true } }

    private func locked<T>(_ action: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return action()
    }

    private static func usableTotal(_ expected: Int64, bytes: Int64, response: URLResponse?) -> Int64? {
        if let encoding = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Encoding"),
           !encoding.isEmpty, encoding.lowercased() != "identity" { return nil }
        return expected > 0 && expected >= bytes ? expected : nil
    }
}
