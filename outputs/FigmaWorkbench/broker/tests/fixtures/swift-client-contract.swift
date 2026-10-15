// Synthetic cross-language test helper. Compiles against the actual debug Core module.
// Never read Keychain or access the network: every HTTPS client request uses MemoryProtocol.
import Foundation
@testable import FigmaWorkbenchCore

private let fixtureNow = Date(timeIntervalSince1970: 2_000_000_000)
private let rfcVerifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
private let syntheticReply = Data(#"{"access_token":"synthetic-access","refresh_token":"synthetic-refresh","token_type":"Bearer","expires_in":3600}"#.utf8)

@main struct SwiftClientContract {
    static func main() async throws {
        let input = try JSONSerialization.jsonObject(with: FileHandle.standardInput.readDataToEndOfFile()) as! [String: Any]
        let config = try FigmaOAuthConfiguration(clientID: "contract-client", brokerBaseURL: URL(string: "https://broker.example.test/desktop")!, figmaRedirectURL: URL(string: "https://broker.example.test/figma/callback")!, appKind: .publicApp)
        let random = Data(base64Encoded: rfcVerifier.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") + "=")!
        let attempt = try FigmaOAuthAttempt(configuration: config, now: fixtureNow, randomBytes: { _ in random })
        let operation = input["operation"] as? String ?? "fixture"
        var output: [String: Any]
        switch operation {
        case "fixture":
            output = ["nowUnixSeconds": fixtureNow.timeIntervalSince1970, "clientID": config.clientID,
                      "baseURL": config.brokerBaseURL.absoluteString, "redirectURI": config.figmaRedirectURL.absoluteString,
                      "appKind": config.appKind.rawValue, "state": attempt.state, "authorizationURL": attempt.authorizationURL.absoluteString,
                      "verifier": rfcVerifier]
        case "validate-callback", "exchange-request":
            let callback = URL(string: input["callback"] as! String)!
            let validationDate = (input["nowUnixSeconds"] as? Double).map(Date.init(timeIntervalSince1970:)) ?? fixtureNow
            do {
                let ticket = try attempt.validateCallback(callback, now: validationDate)
                if operation == "validate-callback" { output = ["ok": true, "ticket": ticket] }
                else {
                    let configSession = URLSessionConfiguration.ephemeral
                    configSession.protocolClasses = [MemoryProtocol.self]
                    let client = FigmaOAuthBrokerClient(configuration: config, sessionConfiguration: configSession, now: { fixtureNow })
                    _ = try await client.exchange(ticket: ticket, attempt: attempt)
                    output = MemoryProtocol.captured!
                }
            } catch { output = ["ok": false, "error": String(describing: error)] }
        case "refresh-request":
            let configSession = URLSessionConfiguration.ephemeral
            configSession.protocolClasses = [MemoryProtocol.self]
            let client = FigmaOAuthBrokerClient(configuration: config, sessionConfiguration: configSession, now: { fixtureNow })
            _ = try await client.refresh(refreshToken: input["refreshToken"] as! String)
            output = MemoryProtocol.captured!
        case "decode-response":
            do {
                let bytes = try JSONSerialization.data(withJSONObject: input["response"] as! [String: Any])
                let tokens = try FigmaOAuthBrokerClient.decodeTokens(bytes, previousRefreshToken: input["previousRefreshToken"] as? String, now: fixtureNow)
                output = ["ok": true, "accessToken": tokens.accessToken, "refreshToken": tokens.refreshToken, "expiresAt": tokens.expiresAt.timeIntervalSince1970]
            } catch { output = ["ok": false, "error": String(describing: error)] }
        default: throw NSError(domain: "Unknown synthetic contract operation", code: 1)
        }
        FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys]))
        FileHandle.standardOutput.write(Data("\n".utf8))
    }
}

private final class MemoryProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var result: [String: Any]?
    static var captured: [String: Any]? { lock.lock(); defer { lock.unlock() }; return result }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let body = try Self.body(request)
            let capture: [String: Any] = ["ok": true, "url": request.url!.absoluteString, "method": request.httpMethod!,
                "body": try JSONSerialization.jsonObject(with: body), "headers": request.allHTTPHeaderFields ?? [:]]
            Self.lock.lock(); Self.result = capture; Self.lock.unlock()
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: syntheticReply)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
    private static func body(_ request: URLRequest) throws -> Data {
        if let bytes = request.httpBody { return bytes }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var bytes = Data(), buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count < 0 { throw URLError(.cannotDecodeRawData) }
            if count == 0 { break }
            bytes.append(contentsOf: buffer.prefix(count))
        }
        return bytes
    }
}
