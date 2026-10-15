import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI
import FigmaWorkbenchCore

struct DocumentConnectionView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let brand: DocumentServiceBrand
    var startImmediately = false

    private var status: FeishuConnectionStatus? { model.documentStatuses[brand] }
    private var authorizationURL: URL? {
        model.documentAuthorizationBrand == brand ? model.documentAuthorizationURL : nil
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.tr("连接 \(brand.title)", "Connect \(brand.title)")).font(.title2.bold())
                    Text(L10n.tr("用于读取文档并生成 PDF，原链接会保留。", "Read documents and generate PDFs while preserving source links."))
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                }
                Spacer()
                Button(model.documentAuthorizationBrand == brand ? L10n.tr("取消授权", "Cancel authorization") : L10n.tr("完成", "Done")) {
                    if model.documentAuthorizationBrand == brand { model.cancelDocumentAuthorization() }
                    dismiss()
                }.keyboardShortcut(.cancelAction)
            }.padding(24)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Label(status?.detail ?? L10n.tr("尚未连接 \(brand.title)", "\(brand.title) is not connected"), systemImage: status?.isConnected == true ? "checkmark.circle.fill" : "person.crop.circle")
                        .font(.system(size: 14)).foregroundStyle(status?.isConnected == true ? Color.green : Color.primary)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    if model.feishuBusy {
                        HStack { ProgressView().controlSize(.small); Text(authorizationURL == nil ? L10n.tr("正在准备授权…", "Preparing authorization…") : L10n.tr("等待浏览器授权完成…", "Waiting for browser authorization…")) }
                            .font(.system(size: 14))
                    }
                    if let url = authorizationURL {
                        Link(L10n.tr("打开 \(brand.title) 授权页面", "Open \(brand.title) authorization"), destination: url).font(.headline)
                        Text(url.absoluteString).font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        if let image = qrCode(for: url) {
                            Image(nsImage: image).interpolation(.none).resizable().scaledToFit()
                                .frame(width: 180, height: 180).padding(10).background(.white, in: RoundedRectangle(cornerRadius: 12))
                                .accessibilityLabel(L10n.tr("\(brand.title) 授权二维码", "\(brand.title) authorization QR code"))
                        }
                        Button(L10n.tr("复制授权链接", "Copy authorization link")) {
                            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(url.absoluteString, forType: .string)
                        }
                    }
                    HStack(spacing: 12) {
                        Button(status?.isConnected == true ? L10n.tr("重新授权", "Reauthorize") : L10n.tr("连接 \(brand.title)", "Connect \(brand.title)")) {
                            Task { await model.connectFeishu(brand: brand) }
                        }.buttonStyle(.borderedProminent).tint(FigmanStyle.accent).disabled(model.feishuBusy)
                        Button(L10n.tr("检查连接", "Check connection")) { Task { await model.checkFeishuConnection(brand: brand) } }.disabled(model.feishuBusy)
                    }
                    DisclosureGroup(L10n.tr("首次使用 / 缺少应用配置", "First use / Missing app configuration")) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(L10n.tr("首次配置会在浏览器引导你创建独立的 \(brand.title) CLI 应用配置，再继续文档授权。已有配置不会覆盖，默认账号不切换。", "The browser guides you through a separate \(brand.title) CLI app setup before document authorization. Existing configurations and the default account are preserved."))
                                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            Button(L10n.tr("首次配置并连接 \(brand.title)", "Set up & connect \(brand.title)")) { Task { await model.configureDocumentService(brand: brand) } }
                                .disabled(model.feishuBusy)
                        }.padding(.top, 8)
                    }
                    Text(L10n.tr("需要本机已安装官方 lark-cli。飞书与 Lark 分别连接；网页登录不会自动变成文档授权。", "Install the official lark-cli locally. Connect Feishu and Lark separately; website login does not authorize document access."))
                        .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
            }
        }
        .figmanSheetFrame(width: 670, preferredHeight: 650)
        .task {
            if startImmediately { await model.connectFeishu(brand: brand) }
            else if status == nil { await model.checkFeishuConnection(brand: brand) }
        }
        .onDisappear { if model.documentAuthorizationBrand == brand { model.cancelDocumentAuthorization() } }
    }

    private func qrCode(for url: URL) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 5, y: 5)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}
