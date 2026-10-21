import SwiftUI
import AppKit
import Darwin
import FigmaWorkbenchCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    var revealMainWindow: (() -> Void)?
    func applicationDidFinishLaunching(_ notification: Notification) {
        if let identifier = Bundle.main.bundleIdentifier,
           let existing = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .filter({ $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && !$0.isTerminated })
            .min(by: { $0.processIdentifier < $1.processIdentifier }),
           existing.processIdentifier < ProcessInfo.processInfo.processIdentifier {
            existing.activate(options: [.activateAllWindows])
            NSApp.terminate(nil)
            return
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { revealMainWindow?() }
        return true
    }
}

@main
struct FigmaWorkbenchApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model: AppModel
    @StateObject private var watch: WatchController
    @StateObject private var platform: PlatformController
    @AppStorage("figman.language") private var language = "system"
    @State private var didAttemptWelcome = false
    private let aiReviewFixtureDirectory: URL?

    init() {
        let arguments = ProcessInfo.processInfo.arguments
        let fixture: AIReviewFixtureGate.Launch?
        switch AIReviewFixtureGate.classify(arguments: arguments, environment: ProcessInfo.processInfo.environment) {
        case .notRequested: fixture = nil
        case .accepted(let accepted): fixture = accepted
        case .rejected:
            FileHandle.standardError.write(Data("Layrune: invalid isolated AI review configuration.\n".utf8))
            exit(EX_USAGE)
        }
        let fixtureDirectory = fixture?.workspace
        aiReviewFixtureDirectory = fixtureDirectory
        let model = AppModel(arguments: fixture?.arguments ?? arguments)
        let watch = WatchController(directory: fixtureDirectory ?? model.dataRootDirectory)
        if fixtureDirectory == nil { watch.bind(to: model) }
        let platform = PlatformController(
            configuration: fixtureDirectory == nil ? PlatformController.bundledConfiguration() : nil,
            outboxURL: model.isTestWorkspace ? (fixtureDirectory ?? model.dataRootDirectory).appendingPathComponent("account-feedback.json") : nil,
            ephemeralSession: model.isTestWorkspace)
        model.protectedActionAuthorizer = { [weak platform] feature in
            await platform?.authorize(feature: feature) ?? false
        }
        _model = StateObject(wrappedValue: model)
        _watch = StateObject(wrappedValue: watch)
        _platform = StateObject(wrappedValue: platform)
    }

    var body: some Scene {
        Window(model.windowTitle, id: "main") {
            if let aiReviewFixtureDirectory {
                AIReviewFixtureHost(directory: aiReviewFixtureDirectory)
                    .environment(\.locale, L10n.locale)
            } else {
            WorkbenchView()
                .environmentObject(model)
                .environmentObject(watch)
                .environmentObject(platform)
                .environment(\.locale, L10n.locale)
                .modifier(WatchWindowAccess(watch: watch))
                .modifier(AccountWindowAccess(platform: platform))
                .onAppear { delegate.revealMainWindow = { watch.revealMainWindow?() } }
                .sheet(isPresented: $watch.managerPresented) {
                    WatchManagementView().environmentObject(model).environmentObject(watch)
                        .environment(\.locale, L10n.locale)
                }
                .preferredColorScheme(model.preferences.appearance.colorScheme)
                .frame(minWidth: 1040, minHeight: 680)
                .modifier(MainWindowStartup(model: model, platform: platform, didAttemptWelcome: $didAttemptWelcome))
            }
        }
        .defaultSize(width: 1380, height: 880)
        .commands {
            if aiReviewFixtureDirectory == nil { FigmanCommands(model: model, watch: watch) }
        }
        Window(L10n.tr("Layrune 账户与反馈", "Layrune account & feedback"), id: "account") {
            if aiReviewFixtureDirectory != nil { AIReviewFixtureNotice() }
            else {
                PlatformAccountView(controller: platform)
                    .environment(\.locale, L10n.locale)
                    .preferredColorScheme(model.preferences.appearance.colorScheme)
            }
        }
        .defaultSize(width: 700, height: 730)
        .windowResizability(.contentSize)
        Window(L10n.tr("Layrune AI 聊天", "Layrune AI chat"), id: "ai-chat") {
            if aiReviewFixtureDirectory != nil { AIReviewFixtureNotice() }
            else {
                AIChatHost().environmentObject(model)
                    .preferredColorScheme(model.preferences.appearance.colorScheme)
                    .environment(\.locale, L10n.locale)
            }
        }
        .defaultSize(width: 780, height: 780)
        .windowResizability(.contentMinSize)
        Window(L10n.tr("Layrune 使用教程", "Layrune user guide"), id: "tutorial") {
            FigmanTutorialView()
                .environment(\.locale, L10n.locale)
                .preferredColorScheme(model.preferences.appearance.colorScheme)
                .frame(minWidth: 860, maxWidth: .infinity, minHeight: 580, maxHeight: .infinity)
        }
        .defaultSize(width: 1080, height: 790)
        .windowResizability(.contentMinSize)
        MenuBarExtra {
            if aiReviewFixtureDirectory != nil { AIReviewFixtureNotice() }
            else { WatchMenuBarView().environmentObject(model).environmentObject(watch).environment(\.locale, L10n.locale) }
        } label: {
            Label(watch.state.unreadCount > 0 ? "Layrune · \(watch.state.unreadCount)" : "Layrune",
                  systemImage: watch.state.unreadCount > 0 ? "square.stack.3d.up.fill" : "square.stack.3d.up")
        }.menuBarExtraStyle(.window)
    }
}

private struct FigmanCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var model: AppModel
    @ObservedObject var watch: WatchController
    @ObservedObject private var gestureDiagnostics = BrowseBackGestureDiagnostics.shared

    private func revealMain(_ action: () -> Void) {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
        action()
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(L10n.tr("导入 Figma 链接…", "Import Figma link…")) { revealMain { model.importPresented = true } }
                .keyboardShortcut("o")
            Button(L10n.tr("导入本地快照或备份…", "Import local snapshot or backup…")) { revealMain { model.importLocalFile() } }
            Divider()
            Button(L10n.tr("立即同步", "Sync now")) { Task { await model.syncNow() } }
                .keyboardShortcut("r")
                .disabled(model.isBusy)
            Button(L10n.tr("导出工作台备份…", "Export workspace backup…")) { revealMain { model.exportBackup() } }
        }
        CommandGroup(after: .appSettings) {
            Button(L10n.tr("设置…", "Settings…")) { revealMain { model.settingsPresented = true } }
                .keyboardShortcut(",", modifiers: .command)
            Button(L10n.tr("连接 Figma…", "Connect Figma…")) { revealMain { model.connectionPresented = true } }
            Button(L10n.tr("订阅与通知…", "Subscriptions & notifications…")) { revealMain { watch.managerPresented = true } }
        }
        CommandGroup(replacing: .help) {
            Button(gestureDiagnostics.isActive ? "停止返回手势诊断" : "开始返回手势诊断（5 分钟）") {
                if gestureDiagnostics.isActive { gestureDiagnostics.stop() }
                else {
                    gestureDiagnostics.start(directory: model.dataRootDirectory) { model.infoMessage = $0 }
                }
            }
            Divider()
            Button(L10n.tr("使用教程", "User guide")) {
                openWindow(id: "tutorial")
                NSApp.activate(ignoringOtherApps: true)
            }
            Button(L10n.tr("账户与反馈…", "Account & feedback…")) {
                openWindow(id: "account")
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }
}

private struct MainWindowStartup: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var model: AppModel
    @ObservedObject var platform: PlatformController
    @Binding var didAttemptWelcome: Bool

    func body(content: Content) -> some View {
        content.task {
            // Keep the process latch outside the window, so closing and reopening cannot offer twice.
            let mayOfferWelcome = !didAttemptWelcome
            didAttemptWelcome = true
            await model.start()
            if mayOfferWelcome && !Task.isCancelled && model.canPresentWelcomeTutorial {
                do {
                    if try TutorialPresentationStore(directory: model.dataRootDirectory).claimAutomaticPresentation() {
                        openWindow(id: "tutorial")
                    }
                } catch {
                    model.infoMessage = L10n.tr("首次使用提示未能保存；仍可从「帮助 → 使用教程」打开教程。", "The welcome preference could not be saved. Open the guide from Help → User guide at any time.")
                }
            }
            await platform.restore()
        }
    }
}

private struct AccountWindowAccess: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var platform: PlatformController
    func body(content: Content) -> some View {
        content.onChange(of: platform.showAccount) { _, requested in
            guard requested else { return }
            openWindow(id: "account")
            platform.showAccount = false
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

private struct WatchWindowAccess: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    let watch: WatchController
    func body(content: Content) -> some View {
        content.onAppear {
            watch.revealMainWindow = { openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) }
        }
    }
}
