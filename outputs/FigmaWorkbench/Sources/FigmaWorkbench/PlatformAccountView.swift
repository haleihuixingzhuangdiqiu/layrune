import SwiftUI
import FigmaWorkbenchCore

struct PlatformAccountView: View {
    @ObservedObject var controller: PlatformController
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var email=""
    @State private var password=""
    @State private var feedback=""
    var body: some View {
        VStack(spacing:0){
            HStack {VStack(alignment:.leading,spacing:5){Text(L10n.tr("Layrune 账户与反馈","Layrune account & feedback")).font(.title2.bold());Text(L10n.tr("试用、权益与反馈由账户服务管理。","Trials, access and feedback are managed by the account service.")).font(.callout).foregroundStyle(.secondary)};Spacer();Button(L10n.tr("完成","Done")){password="";dismissWindow(id:"account")}.keyboardShortcut(.cancelAction)}.padding(24)
            Divider()
            ScrollView {VStack(alignment:.leading,spacing:22){
                if !controller.isConfigured {Label(PlatformError.notConfigured.localizedDescription,systemImage:"network.slash").fixedSize(horizontal:false,vertical:true);Text(L10n.tr("部署后在安装包中配置公开的 HTTPS 服务地址。开发测试可显式配置 127.0.0.1；这里不接收服务端密钥。","Configure the public HTTPS service URL in the app build after deployment. Development testing can explicitly configure 127.0.0.1; server secrets never belong here.")).font(.callout).foregroundStyle(.secondary)}
                else if let account=controller.account {
                    VStack(alignment:.leading,spacing:8){HStack{Text(account.user.email).font(.headline);Spacer();Text(controller.statusTitle).font(.headline).foregroundStyle(account.entitlement.state == "expired" ? .orange : .blue)}
                        Text(account.entitlement.environment == "test" ? L10n.tr("测试服务 · 试用 10 分钟","Test service · 10-minute trial") : L10n.tr("正式服务 · 试用 1 天","Production service · 1-day trial")).font(.callout)
                        dateRow(L10n.tr("试用开始","Trial started"),account.entitlement.trialStartedAt);dateRow(L10n.tr("试用截止","Trial ends"),account.entitlement.trialEndsAt)
                        if let until=account.entitlement.paidUntil{dateRow(L10n.tr("权益有效至","Access until"),until)}
                        HStack{Button(L10n.tr("刷新权益","Refresh access")){Task{await controller.refresh()}};if account.entitlement.simulationEnabled{Button(L10n.tr("模拟升级","Simulate upgrade")){Task{await controller.prepareSimulation()}}.buttonStyle(.borderedProminent)};Spacer();Button(L10n.tr("退出账户","Sign out")){Task{await controller.signOut()}}}
                        Text(L10n.tr("时间以服务端为准。清缓存、重装或修改电脑时间不会重置试用。已有本地资料可继续浏览。","Timing is server-authoritative. Clearing cache, reinstalling or changing the computer clock does not reset the trial. Existing local materials remain available.")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }
                } else {
                    VStack(alignment:.leading,spacing:12){TextField(L10n.tr("邮箱","Email"),text:$email).textContentType(.username);SecureField(L10n.tr("密码（注册至少 12 字符）","Password (12+ characters to register)"),text:$password).textContentType(.password)
                        HStack{Button(L10n.tr("登录","Sign in")){authenticate(register:false)}.buttonStyle(.borderedProminent).disabled(email.isEmpty || password.isEmpty);Button(L10n.tr("注册并开始试用","Register & start trial")){authenticate(register:true)}.disabled(email.isEmpty || password.count<12)}
                        Text(L10n.tr("Layrune 账户独立于 Figma 授权；不要在此填写 PAT。试用从首次注册开始，正式 1 天，测试 10 分钟。","Your Layrune account is separate from Figma authorization. Do not enter a PAT here. Trial starts at registration: 1 day in production, 10 minutes in testing.")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }.textFieldStyle(.roundedBorder)
                    if controller.needsKeychainConfirmation{Button(L10n.tr("确认账户授权","Confirm account access")){Task{await controller.restore(allowInteraction:true)}}}
                }
                if let order=controller.pendingOrder{
                    VStack(alignment:.leading,spacing:12){Label(L10n.tr("确认模拟付款","Confirm simulated payment"),systemImage:"creditcard").font(.headline);Text(L10n.tr("这不是实际支付，不扣费。只有点击下方最后确认后，服务端才会增加 30 天测试权益。","This is not a real payment and no money is charged. Only the final confirmation below adds 30 days of test access on the server.")).fixedSize(horizontal:false,vertical:true);Text(order.id).font(.caption.monospaced()).textSelection(.enabled);HStack{Button(L10n.tr("取消","Cancel")){controller.cancelSimulation()};Button(L10n.tr("确认模拟付款并继续","Confirm simulation & continue")){Task{await controller.confirmSimulation()}}.buttonStyle(.borderedProminent)}}.padding(18).background(Color.blue.opacity(0.08),in:RoundedRectangle(cornerRadius:14))
                }
                if controller.isBusy{HStack{ProgressView().controlSize(.small);Text(L10n.tr("正在处理…","Working…"))}}
                if let message=controller.message{Text(message).font(.callout).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)}
                Divider()
                feedbackForm
                if !controller.pendingFeedback.isEmpty {
                    VStack(alignment:.leading,spacing:12) {
                        Text(L10n.tr("待提交反馈（\(controller.pendingFeedbackCount)）","Pending feedback (\(controller.pendingFeedbackCount))")).font(.headline)
                        Text(L10n.tr("需修改的内容保留在这里，不会阻塞其他反馈。登录过期、限流或网络故障会暂停整批，请处理后手动重试。","Rejected items stay here without blocking other feedback. Expired sign-in, rate limits and network failures pause the batch; resolve the issue and retry manually.")).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                        LazyVStack(alignment:.leading,spacing:12) {
                            ForEach(controller.pendingFeedback) { item in
                                FeedbackQueueItemView(item:item) { text in await controller.editFeedback(item.id,text:text) }
                            }
                        }
                    }
                }
                if !controller.feedbackHistory.isEmpty {
                    DisclosureGroup(L10n.tr("已提交反馈的修正记录（\(controller.feedbackHistory.count)）","Submitted feedback correction history (\(controller.feedbackHistory.count))")) {
                        LazyVStack(alignment:.leading,spacing:12) {
                            ForEach(controller.feedbackHistory) { item in FeedbackQueueItemView(item:item) {_ in false} }
                        }.padding(.top,12)
                    }
                }
                HStack{Button(L10n.tr("官网与连接指南","Website & connection guide")){controller.openWebsite()};Button(L10n.tr("管理后台","Admin console")){controller.openAdmin()};Spacer()}.disabled(!controller.isConfigured)
            }.padding(24).disabled(controller.isBusy)}
        }.figmanSheetFrame(width:700,preferredHeight:730).task{await controller.restore()}.onDisappear{password=""}
    }
    private func authenticate(register:Bool){let secret=password;password="";Task{await controller.signIn(email:email,password:secret,register:register)}}
    private var feedbackForm: some View {
        VStack(alignment:.leading,spacing:10) {
            Text(L10n.tr("反馈与建议","Feedback & suggestions")).font(.headline)
            TextEditor(text:$feedback).font(.body).frame(minHeight:110)
                .accessibilityLabel(L10n.tr("反馈内容","Feedback message"))
                .overlay(RoundedRectangle(cornerRadius:8).stroke(.quaternary))
            FeedbackTextLimit(value:feedback)
            Text(L10n.tr("请勿包含密码、PAT 或私密设计。失败反馈会保留在下方，可查看并重试。","Do not include passwords, PATs or private designs. Failed feedback stays below for review and retry.")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            HStack {
                Button(L10n.tr("提交反馈","Send feedback")) {Task{let submitted=feedback;if await controller.submitFeedback(submitted),feedback==submitted{feedback=""}}}
                    .disabled(controller.account == nil || !PlatformFeedbackText.isValid(feedback))
                let retryable=controller.pendingFeedback.filter{$0.failure == nil}.count
                if retryable>0 {Button(L10n.tr("重试待提交 \(retryable) 条","Retry \(retryable) pending")){Task{await controller.retryFeedback()}}}
            }
        }
    }
    private func dateRow(_ label:String,_ raw:String)->some View {HStack{Text(label).foregroundStyle(.secondary);Spacer();Text(PlatformEntitlement.date(raw)?.formatted(.dateTime.locale(L10n.locale).year().month(.abbreviated).day().hour().minute()) ?? raw)}.font(.callout)}
}

private struct FeedbackTextLimit: View {
    let value: String
    var body: some View {
        let count=PlatformFeedbackText.count(value)
        VStack(alignment:.leading,spacing:4) {
            Text(L10n.tr("\(count) / 4000 字符","\(count) / 4000 characters"))
                .foregroundStyle(count>4000 ? Color.red : Color.secondary)
            if count>4000 {Text(L10n.tr("内容过长，请缩短后提交。原文不会自动截断。","This message is too long. Shorten it before submitting; it will not be truncated.")).foregroundStyle(.red)}
            Text(L10n.tr("组合表情和带组合符号的文字可能计为多个字符。","Composed emoji and combining marks may count as multiple characters.")).foregroundStyle(.secondary)
        }.font(.caption).fixedSize(horizontal:false,vertical:true)
    }
}

private struct FeedbackQueueItemView: View {
    let item: PendingPlatformFeedback
    let save: (String) async -> Bool
    @State private var editing=false
    @State private var draft=""
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            Label(item.delivered == true ? L10n.tr("已提交","Submitted") : item.failure == nil ? L10n.tr("等待重试","Waiting to retry") : L10n.tr("需要修改","Needs editing"),systemImage:item.delivered == true ? "checkmark.circle" : item.failure == nil ? "clock" : "exclamationmark.circle").font(.headline)
            if editing {
                TextEditor(text:$draft).font(.body).frame(minHeight:100).accessibilityLabel(L10n.tr("修正反馈内容","Corrected feedback message"))
                FeedbackTextLimit(value:draft)
                Text(L10n.tr("修正后保留原失败内容和提交记录；网络异常时可安全重试。","Corrections keep the original rejected content and submission history. Network failures can be retried safely.")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                HStack {
                    Button(L10n.tr("取消编辑","Cancel editing")){editing=false;draft=""}
                    Button(L10n.tr("保存并重试","Save & retry")){Task{if await save(draft){editing=false;draft=""}}}.disabled(!PlatformFeedbackText.isValid(draft))
                }
            } else {
                Text(item.message).font(.body).lineLimit(4).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                if item.message.count>160 || item.message.filter({$0 == "\n"}).count>3 {
                    DisclosureGroup(L10n.tr("查看完整内容","View full message")) {
                        Text(item.message).font(.body).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                    }
                }
                if let failure=item.failure {
                    Text(failure.description).font(.callout).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
                    Button(L10n.tr("编辑后重试","Edit & retry")){draft=item.message;editing=true}
                }
            }
            if let revisions=item.revisions,!revisions.isEmpty {
                DisclosureGroup(L10n.tr("查看原失败内容（\(revisions.count)）","Original rejected content (\(revisions.count))")) {
                    ForEach(Array(revisions.enumerated()),id:\.offset) { _, revision in
                        VStack(alignment:.leading,spacing:6) {
                            Text(revision.failure.description).font(.caption).foregroundStyle(.secondary)
                            Text(revision.message).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                        }.padding(.vertical,8)
                    }
                }
            }
        }.padding(14).background(.quaternary.opacity(0.25),in:RoundedRectangle(cornerRadius:10))
    }
}
