import Foundation
import XCTest
@testable import FigmaWorkbenchCore

final class PlatformClientTests: XCTestCase {
    private let entitlementJSON = #"{"environment":"test","serverTime":"2026-10-14T00:00:00.000Z","trialStartedAt":"2026-10-14T00:00:00.000Z","trialEndsAt":"2026-10-14T00:10:00.000Z","state":"trial","canUseProtectedFeatures":true,"paidUntil":null,"simulationEnabled":true}"#
    func testConfigurationAllowsOnlyExplicitLocalTestOrHTTPSOrigins() throws {
        for raw in ["http://example.test","http://evil.localhost:4319","https://user:password@example.test","https://example.test/path","https://example.test?token=x","https://example.test#x","https://example.test:444"] {XCTAssertThrowsError(try PlatformConfiguration(serviceURL:URL(string:raw)!,allowsLocalTest:true))}
        XCTAssertThrowsError(try PlatformConfiguration(serviceURL:URL(string:"http://127.0.0.1:4319")!))
        XCTAssertEqual(try PlatformConfiguration(serviceURL:URL(string:"http://127.0.0.1:4319/")!,allowsLocalTest:true).serviceURL.absoluteString,"http://127.0.0.1:4319")
        XCTAssertNoThrow(try PlatformConfiguration(serviceURL:URL(string:"https://account.example.test")!))
        XCTAssertNoThrow(try PlatformConfiguration(serviceURL:URL(string:"http://localhost:4319")!,allowsLocalTest:true))
    }
    func testEntitlementUsesOnlyServerTimeAndRejectsContradictoryFlags() throws {
        let value=try JSONDecoder().decode(PlatformEntitlement.self,from:Data(entitlementJSON.utf8));XCTAssertTrue(value.allowsProtectedUsage)
        for altered in [entitlementJSON.replacingOccurrences(of:"\"trial\"",with:"\"expired\""),entitlementJSON.replacingOccurrences(of:"00:10:00",with:"00:00:00"),entitlementJSON.replacingOccurrences(of:"\"trial\"",with:"\"active\""),entitlementJSON.replacingOccurrences(of:"true",with:"false")] {XCTAssertFalse(try JSONDecoder().decode(PlatformEntitlement.self,from:Data(altered.utf8)).allowsProtectedUsage)}
    }
    func testOutboxPersistsAndSeparatesAccountsAndOrigins() async throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer{try? FileManager.default.removeItem(at:dir)}
        let path=dir.appendingPathComponent("feedback.json"),store=PlatformFeedbackOutbox(url:path)
        let first=PendingPlatformFeedback(serviceOrigin:"https://a.test",userID:"A",message:"Synthetic feedback")
        try await store.append(first);try await store.append(first);try await store.append(.init(serviceOrigin:"https://a.test",userID:"B",message:"Other user"));try await store.append(.init(serviceOrigin:"https://b.test",userID:"A",message:"Other service"))
        do {try await store.append(.init(serviceOrigin:"https://a.test",userID:"A",message:"Changed payload",id:first.id));XCTFail("Mismatched retry must fail")}catch{XCTAssertEqual(error as? PlatformError,.conflict)}
        let read=try await PlatformFeedbackOutbox(url:path).items(serviceOrigin:"https://a.test",userID:"A");XCTAssertEqual(read,[first]);try await store.remove(first.id);let cleared=try await store.items(serviceOrigin:"https://a.test",userID:"A");XCTAssertTrue(cleared.isEmpty)
        let raw=try String(contentsOf:path,encoding:.utf8);XCTAssertFalse(raw.contains("token"));XCTAssertFalse(raw.contains("password"))
    }
    func testAuthorizeSendsTokenOnlyInHeaderAndNeverTrustsContradictoryResponse() async throws {
        let transport=try client(status:200,json:"{\"allowed\":true,\"feature\":\"ai_export\",\"entitlement\":\(entitlementJSON)}") { request in
            XCTAssertEqual(request.url?.absoluteString,"https://account.example.test/api/actions/authorize");XCTAssertEqual(request.value(forHTTPHeaderField:"Authorization"),"Bearer synthetic-test-session");XCTAssertNil(request.value(forHTTPHeaderField:"Cookie"));XCTAssertNil(request.url?.query)
        }
        let result=try await transport.authorize(.aiExport,token:"synthetic-test-session");XCTAssertTrue(result.allowsProtectedUsage)
        let invalid=try client(status:200,json:"{\"allowed\":true,\"feature\":\"ai_export\",\"entitlement\":\(entitlementJSON.replacingOccurrences(of:"\"trial\"",with:"\"expired\""))}")
        do{_ = try await invalid.authorize(.aiExport,token:"synthetic");XCTFail()}catch{XCTAssertEqual(error as? PlatformError,.trialExpired)}
    }
    func testErrorsAreTypedAndNeverSurfaceRawServerContent() async throws {
        for(status,error) in [(401,PlatformError.signInRequired),(402,.trialExpired),(403,.forbidden),(409,.conflict),(429,.rateLimited),(503,.server(503))] {
            let c=try client(status:status,json:#"{"error":{"code":"untrusted-secret-message"}}"#)
            do{_ = try await c.me(token:"synthetic");XCTFail()}catch let actual as PlatformError{XCTAssertEqual(actual,error);XCTAssertFalse(actual.localizedDescription.contains("untrusted-secret"))}
        }
    }
    func testRedirectAndOversizedResponsesFailClosed() async throws {
        let redirect=try client(status:302,json:"{}")
        do{_ = try await redirect.me(token:"synthetic");XCTFail()}catch{XCTAssertEqual(error as? PlatformError,.redirectRejected)}
        let large=try client(status:200,json:String(repeating:"x",count:262145))
        do{_ = try await large.me(token:"synthetic");XCTFail()}catch{XCTAssertEqual(error as? PlatformError,.responseInvalid)}
    }
    func testCredentialResponseDebugFormattingIsRedacted() async throws {
        let c=try client(status:200,json:"{\"token\":\"synthetic-sensitive-session\",\"user\":{\"id\":\"1\",\"email\":\"a@example.test\",\"role\":\"member\"},\"entitlement\":\(entitlementJSON)}")
        let value=try await c.signIn(email:"a@example.test",password:"synthetic-only-password",register:true)
        XCTAssertFalse(String(describing:value).contains("synthetic-sensitive"));XCTAssertFalse(String(reflecting:value).contains("synthetic-sensitive"))
    }
    func testRealHTTPTrialExpirySimulationAndFeedbackRoundTrip() async throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent("figman-client-\(UUID().uuidString)")
        let process=Process(),input=Pipe(),output=Pipe();process.executableURL=URL(fileURLWithPath:"/usr/bin/env")
        let package=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        process.arguments=["node",package.appendingPathComponent("platform/tests/client-fixture.mjs").path,dir.path];process.standardInput=input;process.standardOutput=output;process.standardError=Pipe()
        try process.run();defer{try? input.fileHandleForWriting.write(contentsOf:Data("stop\n".utf8));process.waitUntilExit();try? FileManager.default.removeItem(at:dir)}
        let first=String(data:output.fileHandleForReading.availableData,encoding:.utf8)!.trimmingCharacters(in:.whitespacesAndNewlines);let port=try XCTUnwrap(Int(first))
        let c=PlatformClient(configuration:try .init(serviceURL:URL(string:"http://127.0.0.1:\(port)")!,allowsLocalTest:true))
        let user=try await c.signIn(email:"swift-client@example.test",password:"Synthetic-integration-password",register:true);XCTAssertTrue(user.entitlement.allowsProtectedUsage)
        try input.fileHandleForWriting.write(contentsOf:Data("expire\n".utf8));_ = output.fileHandleForReading.availableData
        do{_ = try await c.authorize(.aiExport,token:user.token);XCTFail()}catch{XCTAssertEqual(error as? PlatformError,.trialExpired)}
        let order=try await c.createOrder(token:user.token,idempotencyKey:UUID().uuidString);XCTAssertEqual(order.status,"pending")
        let stillExpired=try await c.entitlement(token:user.token);XCTAssertFalse(stillExpired.allowsProtectedUsage)
        let paid=try await c.confirmOrder(order,token:user.token,idempotencyKey:UUID().uuidString);XCTAssertEqual(paid.entitlement.state,"active")
        let allowed=try await c.authorize(.codexHandoff,token:user.token);XCTAssertTrue(allowed.allowsProtectedUsage)
        let key=UUID().uuidString,a=try await c.feedback(token:user.token,idempotencyKey:key,message:"Swift integration feedback"),b=try await c.feedback(token:user.token,idempotencyKey:key,message:"Swift integration feedback");XCTAssertEqual(a.id,b.id);XCTAssertTrue(b.replayed)
        for message in [String(repeating:"😀",count:2500),String(repeating:"😀",count:4000),String(repeating:"e\u{0301}",count:2000),String(repeating:"👩‍💻",count:1333)+"a","\u{FEFF} trimmed Unicode feedback \u{3000}","\u{0085}"] {
            let receipt=try await c.feedback(token:user.token,idempotencyKey:UUID().uuidString,message:message);XCTAssertFalse(receipt.replayed)
        }
        do {_ = try await c.feedback(token:user.token,idempotencyKey:UUID().uuidString,message:String(repeating:"e\u{0301}",count:2000)+"a");XCTFail("Scalar overflow must be rejected")}catch{XCTAssertEqual(error as? PlatformError,.invalidInput)}
        let serviceOrigin = await c.configuration.serviceURL.absoluteString
        let pending=PendingPlatformFeedback(serviceOrigin:serviceOrigin,userID:user.user.id,message:"Accepted response lost before acknowledgement"),outbox=PlatformFeedbackOutbox(url:dir.appendingPathComponent("retry.json"))
        try await outbox.append(pending)
        let lost=await outbox.retry(serviceOrigin:pending.serviceOrigin,userID:pending.userID) {item in _ = try await c.feedback(token:user.token,idempotencyKey:item.id,message:item.message);throw PlatformError.network}
        XCTAssertEqual(lost.pausedError,.network)
        let replay=try await c.feedback(token:user.token,idempotencyKey:pending.id,message:pending.message);XCTAssertTrue(replay.replayed)
        let recovered=await outbox.retry(serviceOrigin:pending.serviceOrigin,userID:pending.userID) {item in let receipt=try await c.feedback(token:user.token,idempotencyKey:item.id,message:item.message);XCTAssertEqual(receipt.id,replay.id);XCTAssertTrue(receipt.replayed)}
        XCTAssertEqual(recovered.sentCount,1)
        try await c.logout(token:user.token);do{_ = try await c.me(token:user.token);XCTFail()}catch{XCTAssertEqual(error as? PlatformError,.signInRequired)}
    }
    private func client(status:Int,json:String,inspect:((URLRequest)->Void)?=nil)throws->PlatformClient {
        PlatformTestProtocol.handler={request in inspect?(request);return(HTTPURLResponse(url:request.url!,statusCode:status,httpVersion:"HTTP/1.1",headerFields:["Content-Type":"application/json"])!,Data(json.utf8))}
        let config=URLSessionConfiguration.ephemeral;config.protocolClasses=[PlatformTestProtocol.self]
        return PlatformClient(configuration:try .init(serviceURL:URL(string:"https://account.example.test")!),sessionConfiguration:config)
    }
}
private final class PlatformTestProtocol: URLProtocol {
    static var handler:((URLRequest)->(HTTPURLResponse,Data))?
    override class func canInit(with request:URLRequest)->Bool{true}
    override class func canonicalRequest(for request:URLRequest)->URLRequest{request}
    override func startLoading(){let(response,data)=Self.handler!(request);client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed);client?.urlProtocol(self,didLoad:data);client?.urlProtocolDidFinishLoading(self)}
    override func stopLoading(){}
}
