import AppKit
import CryptoKit
import Foundation
import FigmaWorkbenchCore

@MainActor
final class PlatformController: ObservableObject {
    @Published var showAccount = false
    @Published private(set) var account: PlatformAccount?
    @Published private(set) var isBusy = false
    @Published private(set) var message: String?
    @Published private(set) var pendingOrder: PlatformOrder?
    @Published private(set) var pendingFeedbackCount = 0
    @Published private(set) var pendingFeedback: [PendingPlatformFeedback] = []
    @Published private(set) var feedbackHistory: [PendingPlatformFeedback] = []
    @Published private(set) var needsKeychainConfirmation = false
    let configuration: PlatformConfiguration?
    private let client: PlatformClient?
    private let credentialStore: KeychainCredentialStore?
    private let outbox: PlatformFeedbackOutbox
    private let ephemeralSession: Bool
    private var token: String?
    private let processLaunchID = UUID().uuidString
    private var recordedLaunchAccounts = Set<String>()
    private var orderKey: String?
    private var restoring = false
    private var authenticationGeneration = 0
    private var signOutSuppressionKey: String { "figman.platform.signedOut." + (configuration?.serviceURL.absoluteString ?? "unconfigured") }

    init(configuration: PlatformConfiguration? = PlatformController.bundledConfiguration(), outboxURL: URL? = nil, ephemeralSession: Bool = false) {
        self.configuration=configuration;self.ephemeralSession=ephemeralSession
        client=configuration.map { PlatformClient(configuration: $0) }
        if let configuration,!ephemeralSession {
            let digest=SHA256.hash(data:Data(configuration.serviceURL.absoluteString.utf8)).map { String(format:"%02x",$0) }.joined()
            credentialStore=KeychainCredentialStore(service:"com.lgj.figman.platform.session",account:digest)
        } else {credentialStore=nil}
        let path=outboxURL ?? (ephemeralSession ? FileManager.default.temporaryDirectory.appendingPathComponent("FigmanPlatformQA-" + UUID().uuidString).appendingPathComponent("feedback-outbox.json") : FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("FigmanAccount/feedback-outbox.json"))
        outbox=PlatformFeedbackOutbox(url:path)
    }
    nonisolated static func bundledConfiguration() -> PlatformConfiguration? {
        guard let raw=Bundle.main.object(forInfoDictionaryKey:"FigmanServiceURL") as? String,let url=URL(string:raw) else{return nil}
        return try? PlatformConfiguration(serviceURL:url,allowsLocalTest:(Bundle.main.object(forInfoDictionaryKey:"FigmanServiceEnvironment") as? String) == "test")
    }
    private var pendingOrderStorageKey: String? { guard !ephemeralSession,let account,let configuration else{return nil};return "figman.platform.pendingOrder." + configuration.serviceURL.absoluteString + "." + account.user.id }
    var websiteURL: URL? { configuration?.serviceURL }
    var adminURL: URL? { configuration?.serviceURL.appendingPathComponent("admin") }
    var isConfigured: Bool { configuration != nil }
    var statusTitle: String {
        guard let value=account?.entitlement else {return L10n.tr("尚未登录","Not signed in")}
        switch value.state {case "trial":return L10n.tr("试用中","Trial active");case "active":return L10n.tr("权益已生效","Access active");default:return L10n.tr("试用已结束","Trial expired")}
    }
    func restore(allowInteraction: Bool = false) async {
        guard !ephemeralSession,!restoring,token==nil,!UserDefaults.standard.bool(forKey:signOutSuppressionKey),let client,let store=credentialStore else{return}
        restoring=true;let generation=authenticationGeneration;defer{restoring=false}
        do {let stored=try await Task.detached {try store.read(allowInteraction:allowInteraction)}.value
            guard let stored,generation==authenticationGeneration else{return};needsKeychainConfirmation=false;let restored=try await client.me(token:stored);guard generation==authenticationGeneration else{return};token=stored;account=restored
            await refreshPendingFeedback();await recordLaunch()
        }catch let error as CredentialStoreError {guard generation==authenticationGeneration else{return};needsKeychainConfirmation = error == .interactionRequired;message=L10n.tr("系统尚未允许读取 Layrune 账户凭据；可点击确认账户授权。原凭据保留。","The system has not allowed access to Layrune account credentials. Confirm account access to retry; existing credentials are preserved.")}
        catch {if generation==authenticationGeneration{handle(error)}}
    }
    func signIn(email: String, password: String, register: Bool) async {
        guard !isBusy else{return};guard let client else{handle(PlatformError.notConfigured);return}
        isBusy=true;defer{isBusy=false}
        authenticationGeneration += 1
        do {let value=try await client.signIn(email:email,password:password,register:register)
            if !ephemeralSession,let store=credentialStore {do {try await Task.detached {try store.save(value.token)}.value} catch {try? await client.logout(token:value.token);throw error}}
            if !ephemeralSession{UserDefaults.standard.removeObject(forKey:signOutSuppressionKey)};token=value.token;account=PlatformAccount(user:value.user,entitlement:value.entitlement);pendingOrder=nil;orderKey=nil;needsKeychainConfirmation=false;message=nil
            await refreshPendingFeedback();await recordLaunch()
        } catch {handle(error)}
    }
    func refresh() async {
        guard !isBusy else{return};guard let client,let token else{handle(configuration==nil ? PlatformError.notConfigured : PlatformError.signInRequired);return}
        isBusy=true;defer{isBusy=false};do{account=try await client.me(token:token);message=nil;await refreshPendingFeedback();await recordLaunch()}catch{handle(error)}
    }
    /// Every protected action calls the service. Cached UI state never unlocks an operation.
    func authorize(feature: String) async -> Bool {
        guard let value=PlatformFeature(rawValue:feature) else{handle(PlatformError.invalidInput);return false}
        return await authorize(value)
    }
    func authorize(_ feature: PlatformFeature) async -> Bool {
        guard let client else{handle(PlatformError.notConfigured);showAccount=true;return false}
        if token==nil {await restore()}
        guard let token else{handle(PlatformError.signInRequired);showAccount=true;return false}
        let generation=authenticationGeneration
        do{let entitlement=try await client.authorize(feature,token:token);guard generation==authenticationGeneration,self.token==token else{return false};if let user=account?.user{account=PlatformAccount(user:user,entitlement:entitlement)};return true}
        catch{guard generation==authenticationGeneration else{return false};handle(error);showAccount=true;return false}
    }
    func prepareSimulation() async {
        guard !isBusy else{return};guard let client,let token,account?.entitlement.simulationEnabled==true else{handle(PlatformError.simulationDisabled);return}
        isBusy=true;defer{isBusy=false};if orderKey==nil{orderKey=pendingOrderStorageKey.flatMap{UserDefaults.standard.string(forKey:$0)} ?? UUID().uuidString};if let pendingOrderStorageKey{UserDefaults.standard.set(orderKey,forKey:pendingOrderStorageKey)}
        do{pendingOrder=try await client.createOrder(token:token,idempotencyKey:orderKey!);message=nil}catch{handle(error)}
    }
    func cancelSimulation(){pendingOrder=nil /* retain request key so reopening does not create another pending order */}
    func confirmSimulation() async {
        guard !isBusy,let client,let token,let order=pendingOrder,let orderKey else{return}
        isBusy=true;defer{isBusy=false}
        do{let result=try await client.confirmOrder(order,token:token,idempotencyKey:orderKey);if let user=account?.user{account=PlatformAccount(user:user,entitlement:result.entitlement)};if let pendingOrderStorageKey{UserDefaults.standard.removeObject(forKey:pendingOrderStorageKey)};pendingOrder=nil;self.orderKey=nil;message=L10n.tr("模拟付款已确认，服务端权益已解锁。未产生实际扣款。","Simulated payment confirmed. Server access is unlocked. No real charge was made.")}
        catch{handle(error)}
    }
    func submitFeedback(_ text: String) async -> Bool {
        guard !isBusy,let account,let configuration else{handle(PlatformError.signInRequired);return false}
        guard PlatformFeedbackText.isValid(text) else {message=L10n.tr("反馈不能为空，最多 4000 个字符。组合表情可能计为多个字符。","Enter 1–4000 characters. Composed emoji may count as multiple characters.");return false}
        let clean=PlatformFeedbackText.normalized(text)
        // Acquire before the first await so repeated clicks cannot enqueue the same draft twice.
        isBusy=true;defer{isBusy=false}
        do {let existing=try await outbox.items(serviceOrigin:configuration.serviceURL.absoluteString,userID:account.user.id)
            if !existing.contains(where:{$0.message.utf8.elementsEqual(clean.utf8)}) {try await outbox.append(PendingPlatformFeedback(serviceOrigin:configuration.serviceURL.absoluteString,userID:account.user.id,message:clean))}
            await performFeedbackRetry();return true // Safe to clear only after durable enqueue; the visible queue retains failures.
        }catch{handle(error);return false}
    }
    func retryFeedback() async {
        guard !isBusy else{return}
        isBusy=true;defer{isBusy=false}
        await performFeedbackRetry()
    }
    func editFeedback(_ itemID: String, text: String) async -> Bool {
        guard !isBusy,let account,let configuration else{return false}
        isBusy=true;defer{isBusy=false}
        do {
            try await outbox.editRejected(itemID,serviceOrigin:configuration.serviceURL.absoluteString,userID:account.user.id,message:text)
            await performFeedbackRetry();return true
        } catch {handle(error);return false}
    }
    private func performFeedbackRetry() async {
        guard let client,let token,let account,let configuration else{handle(PlatformError.signInRequired);return}
        let generation=authenticationGeneration
        let result=await outbox.retry(serviceOrigin:configuration.serviceURL.absoluteString,userID:account.user.id) {item in
            _ = try await client.feedback(token:token,idempotencyKey:item.id,message:item.message)
        }
        guard generation==authenticationGeneration,self.account?.user.id==account.user.id else{return}
        await refreshPendingFeedback()
        if let error=result.pausedError {handle(error);return}
        if result.cancelled {message=L10n.tr("已暂停提交，未完成反馈仍保留，可继续重试。","Submission paused. Unfinished feedback is retained for retry.");return}
        let rejected=pendingFeedback.filter{$0.failure != nil}.count
        if rejected>0 {message=L10n.tr("本次已提交 \(result.sentCount) 条，\(rejected) 条需修改；原内容已保留，其他反馈不受影响。","Submitted \(result.sentCount); \(rejected) need editing. Originals are retained; other feedback is unaffected.")}
        else {message=L10n.tr("反馈已提交，谢谢。","Feedback submitted. Thank you.")}
    }
    func signOut() async {
        guard !isBusy else{return}
        isBusy=true;defer{isBusy=false}
        let previousToken=token
        authenticationGeneration += 1
        // Suppression is a local sign-out preference, never an entitlement override.
        // It prevents restoration if a system Keychain prompt blocks deletion.
        if !ephemeralSession{UserDefaults.standard.set(true,forKey:signOutSuppressionKey)}
        token=nil;account=nil;pendingOrder=nil;orderKey=nil;pendingFeedbackCount=0;pendingFeedback=[];feedbackHistory=[];needsKeychainConfirmation=false
        var deletionFailed=false,revocationFailed=false
        if let store=credentialStore{do{try await Task.detached {try store.delete()}.value}catch{deletionFailed=true}}
        if let client,let previousToken {do{try await client.logout(token:previousToken)}catch{revocationFailed=true}}
        if deletionFailed {message=L10n.tr("已退出本机账户。系统尚未允许删除钥匙串凭据，自动恢复已停用；下次登录将替换它。", "Signed out locally. The system did not allow Keychain deletion; automatic restore is disabled. The next sign-in will replace it.")}
        else if revocationFailed {message=L10n.tr("已退出并移除本机凭据。服务暂不可达，旧服务端会话尚未确认撤销，将按服务端期限失效。", "Signed out and removed local credentials. The service is unreachable, so revocation of the old server session is unconfirmed; it will expire on the server.")}
        else{message=L10n.tr("已退出账户。", "Signed out.")}
    }
    func openWebsite(){if let websiteURL{NSWorkspace.shared.open(websiteURL)}}
    func openAdmin(){if let adminURL{NSWorkspace.shared.open(adminURL)}}
    private func refreshPendingFeedback() async {
        guard let userID=account?.user.id,let configuration else{pendingFeedbackCount=0;pendingFeedback=[];feedbackHistory=[];return}
        let generation=authenticationGeneration
        do {
            let items=try await outbox.items(serviceOrigin:configuration.serviceURL.absoluteString,userID:userID)
            let history=try await outbox.history(serviceOrigin:configuration.serviceURL.absoluteString,userID:userID)
            guard generation==authenticationGeneration,account?.user.id==userID else{return}
            pendingFeedback=items;pendingFeedbackCount=items.count;feedbackHistory=history
        } catch {handle(error)}
    }
    private func recordLaunch() async {guard let client,let token,let user=account?.user,!recordedLaunchAccounts.contains(user.id) else{return};do{_ = try await client.launch(token:token,idempotencyKey:processLaunchID);recordedLaunchAccounts.insert(user.id)}catch{/* Retry same process event on the next explicit refresh/sign-in. */}}
    private func handle(_ error: Error) {
        if let error=error as? PlatformError {message=error.localizedDescription;if error == .signInRequired{token=nil;account=nil;pendingFeedback=[];pendingFeedbackCount=0;feedbackHistory=[]}}
        else if error is CredentialStoreError{message=L10n.tr("账户凭据未能安全保存或读取。请重试系统授权，勿将密码或令牌写入普通文件。","Account credentials could not be securely saved or read. Retry system access; do not put passwords or tokens in ordinary files.")}
        else{message=PlatformError.network.localizedDescription}
    }
}
