import AppKit
import SwiftUI
import FigmaWorkbenchCore

struct WatchManagementView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var watch: WatchController
    @Environment(\.dismiss) private var dismiss
    @AppStorage("figman.language") private var language = "system"
    @State private var tab = 0
    @State private var query = ""
    @State private var addExpanded = false
    @State private var allCandidates: [WatchSubscription] = []
    @State private var loadedNodeIDs: [String: Set<String>] = [:]
    @State private var loadingCandidates = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label(L10n.tr("更新与通知", "Updates & notifications"), systemImage: "bell.badge").font(.title2.bold())
                Spacer()
                Button(L10n.tr("完成", "Done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Picker(L10n.tr("查看", "View"), selection: $tab) {
                Text(L10n.tr("未读与记录", "Updates")).tag(0)
                Text(L10n.tr("已订阅", "Subscriptions")).tag(1)
                Text(L10n.tr("已隐藏", "Hidden")).tag(2)
                Text(L10n.tr("通知设置", "Preferences")).tag(3)
            }.pickerStyle(.segmented)
            if let message = watch.errorMessage ?? watch.permissionMessage {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if tab == 0 { updates }
                    else if tab == 1 { subscriptions }
                    else if tab == 2 { hidden }
                    else { preferences }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 2)
            }
            Divider()
            Text(L10n.tr("关闭主窗口后，菜单栏仍运行同步和通知；退出 Layrune 会停止。仅在应用运行且已加载范围同步成功后，才能判断具体设计变化。", "Closing the main window keeps menu-bar sync and notifications running. Quitting Layrune stops them. Specific design changes are checked only while the app runs and loaded scopes sync successfully."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(24).figmanSheetFrame(width: 790, preferredHeight: 720)
            .onAppear { tab = watch.managerInitialTab; watch.managerInitialTab = 0 }
            .task(id: candidateRevision) { await loadCandidates() }
    }
    private var updates: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L10n.tr("\(watch.state.unreadCount) 条未读", "\(watch.state.unreadCount) unread")).font(.headline)
                Spacer()
                Button(L10n.tr("全部标为已读", "Mark all read"), action: watch.markAllRead).disabled(watch.state.unreadCount == 0)
            }
            Text(L10n.tr("这里的变更已保存在本机，可直接查看；已读只清除提醒，分区复核需单独完成。", "These changes are saved locally and ready to review. Marking them read clears reminders only; section review is separate."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if watch.state.notices.isEmpty {
                ContentUnavailableView(L10n.tr("还没有订阅更新", "No subscription updates yet"), systemImage: "bell",
                    description: Text(L10n.tr("订阅分区或页面后，后续同步发现变化会在这里保留记录。", "Subscribe to sections or pages. Changes found by subsequent syncs will remain here.")))
            }
            ForEach(watch.state.notices.reversed()) { notice in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Label(notice.fileName, systemImage: notice.isUnread ? "circle.fill" : "checkmark.circle").font(.headline)
                        Spacer()
                        Text(notice.lastChangeAt, style: .relative).foregroundStyle(.secondary)
                    }
                    Text(notice.targetTitles.joined(separator: " · ")).textSelection(.enabled)
                    Text(L10n.tr("\(notice.projectName) · \(notice.changedNodeIDs.count) 个来源节点变化", "\(notice.projectName) · \(notice.changedNodeIDs.count) source nodes changed"))
                        .font(.callout).foregroundStyle(.secondary)
                    if notice.isUnread { Button(L10n.tr("标为已读", "Mark read")) { watch.markRead(notice.id) } }
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }
    private var subscriptions: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.tr("顺序会保留。隐藏分区不取消订阅；取消订阅也不会删除通知历史。", "Order is saved. Hiding a section does not unsubscribe it; unsubscribing keeps its notification history."))
                .foregroundStyle(.secondary)
            ForEach(Array(watch.state.subscriptions.enumerated()), id: \.element.id) { index, item in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: item.kind == .section ? "rectangle.3.group" : "doc")
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.title).font(.headline).textSelection(.enabled)
                        Text(model.projects.first(where: { $0.id == item.projectID })?.name ?? item.projectName).font(.callout).foregroundStyle(.secondary)
                        if item.projectID != model.selectedProjectID || loadedNodeIDs[item.fileKey]?.contains(item.nodeID) != true {
                            Text(L10n.tr("当前未加载；切换项目或加载范围并同步后才能检查更新", "Not currently loaded. Switch project or loading scope and sync to check updates.")).font(.callout).foregroundStyle(.orange)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Button { watch.move(item.id, offset: -1) } label: { Image(systemName: "arrow.up") }
                        .help(L10n.tr("上移", "Move up")).accessibilityLabel(L10n.tr("上移订阅", "Move subscription up")).disabled(index == 0)
                    Button { watch.move(item.id, offset: 1) } label: { Image(systemName: "arrow.down") }
                        .help(L10n.tr("下移", "Move down")).accessibilityLabel(L10n.tr("下移订阅", "Move subscription down")).disabled(index == watch.state.subscriptions.count - 1)
                    Button(L10n.tr("取消订阅", "Unsubscribe")) { watch.unsubscribe(item.id) }
                }.padding(12).background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
            }
            DisclosureGroup(L10n.tr("从当前已加载设计添加订阅", "Subscribe to loaded designs"), isExpanded: $addExpanded) {
                LazyVStack(alignment: .leading, spacing: 12) {
                    TextField(L10n.tr("搜索分区或页面", "Search sections or pages"), text: $query).textFieldStyle(.roundedBorder)
                    ForEach(candidates) { target in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(target.title)
                                Text(target.kind == .section ? L10n.tr("分区", "Section") : target.kind == .canvas ? L10n.tr("Figma 页面", "Figma page") : L10n.tr("子页面", "Screen"))
                                    .font(.callout).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            let subscribed = watch.isSubscribed(projectID: target.projectID, fileKey: target.fileKey, nodeID: target.nodeID)
                            Button(subscribed ? L10n.tr("已订阅 · 取消", "Subscribed · Cancel") : L10n.tr("订阅", "Subscribe")) {
                                watch.toggleSubscription(projectID: target.projectID, fileKey: target.fileKey, nodeID: target.nodeID,
                                    title: target.title, kind: target.kind, projectName: model.currentProjectName)
                            }
                        }.padding(.vertical, 5)
                    }
                    if loadingCandidates { ProgressView(L10n.tr("整理已加载设计…", "Organizing loaded designs…")).controlSize(.small) }
                    else if candidates.isEmpty { Text(L10n.tr("没有匹配的已加载设计", "No matching loaded designs")).foregroundStyle(.secondary) }
                }.padding(.top, 12)
            }
        }
    }
    private var candidateRevision: String {
        ([model.selectedProjectID, model.currentProjectName] + model.sources.map {
            "\($0.fileKey)|\($0.version ?? "")|\($0.capturedAt.timeIntervalSince1970)|\($0.nodes.count)|\($0.focusScope.isAll)|\($0.focusScope.selectedPageIDs.sorted())|\($0.focusScope.selectedRootIDs.sorted())"
        }).joined(separator: "\n")
    }
    private var candidates: [WatchSubscription] {
        allCandidates.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
    }
    private func loadCandidates() async {
        loadingCandidates = true
        let sources = model.sources; let projectID = model.selectedProjectID; let name = model.currentProjectName
        let task = Task.detached(priority: .userInitiated) {
            var result: [WatchSubscription] = []; var loaded: [String: Set<String>] = [:]
            for file in sources {
                guard !Task.isCancelled else { return (result, loaded) }
                loaded[file.fileKey] = Set(file.nodes.map(\.id))
                for page in file.pages {
                    result.append(WatchSubscription(projectID: projectID, projectName: name,
                        fileKey: file.fileKey, nodeID: page.id, title: page.name, kind: .canvas))
                }
                for group in SectionCatalog(snapshot: file).groups {
                    result.append(WatchSubscription(projectID: projectID, projectName: name,
                        fileKey: file.fileKey, nodeID: group.module.nodeID, title: group.module.name, kind: .section))
                    for screen in group.screens {
                        result.append(WatchSubscription(projectID: projectID, projectName: name,
                            fileKey: file.fileKey, nodeID: screen.id, title: "\(group.module.name) / \(screen.name)", kind: .screen))
                    }
                }
            }
            var seen: Set<String> = []
            return (result.filter { seen.insert($0.id).inserted }, loaded)
        }
        let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        guard !Task.isCancelled else { return }
        allCandidates = result.0; loadedNodeIDs = result.1; loadingCandidates = false
    }
    private var hidden: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.tr("隐藏只影响浏览列表，开发进度、PRD 和订阅都保留。恢复后会重新出现在原来的加载范围。", "Hiding only affects browsing lists. Progress, PRDs and subscriptions are preserved. Restoring returns a section to its original loaded scope."))
                .foregroundStyle(.secondary)
            let items = watch.state.hiddenSections.filter { $0.projectID == model.selectedProjectID }
            if items.isEmpty { ContentUnavailableView(L10n.tr("当前项目没有隐藏分区", "No hidden sections in this project"), systemImage: "eye") }
            ForEach(items) { item in
                HStack {
                    Text(item.title).frame(maxWidth: .infinity, alignment: .leading)
                    if watch.isSubscribed(projectID: item.projectID, fileKey: item.fileKey, nodeID: item.nodeID) {
                        Label(L10n.tr("仍已订阅", "Still subscribed"), systemImage: "bell").font(.callout)
                    }
                    Button(L10n.tr("恢复显示", "Restore")) { watch.restore(item.id) }
                }.padding(14).background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }
    private func preferenceBinding<T>(_ path: WritableKeyPath<WatchNotificationPreferences, T>) -> Binding<T> {
        Binding(get: { watch.state.preferences[keyPath: path] }, set: { value in
            watch.updatePreference(path, to: value)
        })
    }
    private var preferences: some View {
        VStack(alignment: .leading, spacing: 18) {
            Toggle(L10n.tr("发送 macOS 系统通知", "Send macOS notifications"), isOn: Binding(get: { watch.state.preferences.systemNotifications }, set: watch.setSystemNotifications))
            Text(L10n.tr("仅开启时请求系统授权。关闭系统通知仍保留应用内未读记录。", "System permission is requested only when enabled. In-app unread records remain when system notifications are off."))
                .font(.callout).foregroundStyle(.secondary)
            Toggle(L10n.tr("播放提示音", "Play sound"), isOn: preferenceBinding(\.sound))
            Picker(L10n.tr("停止编辑后合并提醒", "Merge after editing pauses"), selection: preferenceBinding(\.quietDelaySeconds)) {
                Text(L10n.tr("30 秒", "30 seconds")).tag(TimeInterval(30))
                Text(L10n.tr("2 分钟（推荐）", "2 minutes (recommended)")).tag(TimeInterval(120))
                Text(L10n.tr("5 分钟", "5 minutes")).tag(TimeInterval(300))
            }
            Picker(L10n.tr("两次系统提醒最小间隔", "Minimum time between notifications"), selection: preferenceBinding(\.cooldownSeconds)) {
                Text(L10n.tr("5 分钟", "5 minutes")).tag(TimeInterval(300))
                Text(L10n.tr("15 分钟（推荐）", "15 minutes (recommended)")).tag(TimeInterval(900))
                Text(L10n.tr("1 小时", "1 hour")).tag(TimeInterval(3600))
            }
            Text(L10n.tr("重复版本与重叠订阅去重；同一文件的未发送变化合并。持续编辑最长合并 30 分钟，再受最小间隔和免打扰控制。", "Duplicate versions and overlapping subscriptions are deduplicated. Unsent changes in one file are merged. Continuous editing is batched for up to 30 minutes, subject to the minimum interval and quiet hours."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            Toggle(L10n.tr("定时免打扰", "Scheduled quiet hours"), isOn: preferenceBinding(\.quietHoursEnabled))
            HStack {
                Picker(L10n.tr("开始", "From"), selection: preferenceBinding(\.quietStartHour)) { ForEach(0..<24, id: \.self) { Text(String(format: "%02d:00", $0)).tag($0) } }.id("watch.quietStartHour.\(L10n.language.rawValue)")
                Picker(L10n.tr("结束", "Until"), selection: preferenceBinding(\.quietEndHour)) { ForEach(0..<24, id: \.self) { Text(String(format: "%02d:00", $0)).tag($0) } }.id("watch.quietEndHour.\(L10n.language.rawValue)")
            }.disabled(!watch.state.preferences.quietHoursEnabled)
            Text(L10n.tr("使用本机时区；开始和结束相同表示全天静默。免打扰期间继续保留未读。", "Uses this Mac’s time zone. Matching start and end hours mute all day. Unread records are retained during quiet hours."))
                .font(.callout).foregroundStyle(.secondary)
            if let until = watch.state.preferences.mutedUntil, until > Date() {
                HStack { Text(L10n.tr("已暂停至", "Paused until")); Text(until, style: .time); Spacer(); Button(L10n.tr("恢复提醒", "Resume notifications"), action: watch.resumeNotifications) }
            } else { Button(L10n.tr("暂停系统提醒 1 小时", "Pause notifications for 1 hour"), action: watch.snoozeHour) }
        }.pickerStyle(.menu)
    }
}

struct WatchMenuBarView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var watch: WatchController
    @Environment(\.openWindow) private var openWindow
    @AppStorage("figman.language") private var language = "system"
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack { Text("Layrune").font(.headline); Spacer(); Text(L10n.tr("\(watch.state.unreadCount) 条未读", "\(watch.state.unreadCount) unread")).foregroundStyle(.secondary) }
            Text(model.currentProjectName).font(.callout).foregroundStyle(.secondary)
            DesignSyncStatusButton()
            Text(model.requestSettings.backgroundMode.clearTitle).font(.caption).foregroundStyle(.secondary)
            if model.isBusy { ProgressView(model.activityText).controlSize(.small) }
            ForEach(Array(watch.state.notices.filter(\.isUnread).reversed().prefix(4))) { notice in
                Button { reveal(); watch.managerPresented = true } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(notice.targetTitles.joined(separator: " · ")).lineLimit(2)
                        Text(notice.fileName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.plain)
            }
            Divider()
            Button(L10n.tr("打开 Layrune", "Open Layrune"), action: reveal)
            Button(L10n.tr("更新与通知…", "Updates & notifications…")) { reveal(); watch.managerPresented = true }
                .help(L10n.tr("查看更新、管理订阅与通知，或恢复隐藏分区", "View updates, manage subscriptions and notifications, or restore hidden sections"))
            Button(L10n.tr("同步当前项目", "Sync current project")) { Task { await model.syncNow() } }.disabled(model.isBusy || !model.hasDesignSyncSources)
            Button(L10n.tr("暂停提醒 1 小时", "Pause notifications for 1 hour"), action: watch.snoozeHour)
            Divider()
            Text(L10n.tr("关窗口继续运行 · 退出后停止同步", "Runs with the window closed · Quitting stops sync")).font(.caption).foregroundStyle(.secondary)
            Button(L10n.tr("退出 Layrune", "Quit Layrune")) { NSApp.terminate(nil) }.keyboardShortcut("q")
        }.padding(18).frame(width: 360)
            .onAppear { watch.revealMainWindow = reveal }
    }
    private func reveal() { openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) }
}

struct WatchNodeActions: View {
    @EnvironmentObject var watch: WatchController
    let projectID: String
    let projectName: String
    let fileKey: String
    let nodeID: String
    let title: String
    let kind: WatchTargetKind
    var body: some View {
        Button(watch.isSubscribed(projectID: projectID, fileKey: fileKey, nodeID: nodeID) ? L10n.tr("取消更新订阅", "Unsubscribe from updates") : L10n.tr("订阅更新", "Subscribe to updates")) {
            watch.toggleSubscription(projectID: projectID, fileKey: fileKey, nodeID: nodeID, title: title, kind: kind, projectName: projectName)
        }
    }
}
