import AppKit
import SwiftUI
import FigmaWorkbenchCore

enum FigmanStyle {
    static let accent = Color(red: 101 / 255, green: 88 / 255, blue: 232 / 255)
    static let onAccent = Color.white
    static let selection = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 212 / 255, green: 207 / 255, blue: 247 / 255, alpha: 1)
            : NSColor(red: 238 / 255, green: 234 / 255, blue: 254 / 255, alpha: 1)
    })
    static let selectionText = Color(red: 36 / 255, green: 33 / 255, blue: 55 / 255)
    // Compatibility for existing light-fill treatments; UI accents are no longer neon green.
    static let lime = selection
    static let previewBackground = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 0.11, alpha: 1) : NSColor(white: 0.95, alpha: 1)
    })
    static let detailFont = Font.system(size: 12)
    static let bodyFont = Font.system(size: 14)
}

enum SectionPresentation: String, CaseIterable, Identifiable {
    case overview, board
    var id: String { rawValue }
    var title: String { self == .overview ? L10n.tr("分区总览", "Sections") : L10n.tr("进度看板", "Board") }
    var symbol: String { self == .overview ? "square.grid.2x2" : "rectangle.split.3x1" }
}

let sectionStatuses: [WorkStatus] = WorkStatus.allCases
let sectionPlatformTags: [(id: String, title: String, symbol: String)] = [
    ("android", "Android", "smartphone"), ("ios", "iOS", "iphone"),
    ("web", "Web", "globe"), ("macos", "macOS", "desktopcomputer")
]

private let sectionBoardCoordinateSpace = "FigmanSectionBoard"
private let sectionFolderStripHeight: CGFloat = 54

enum SectionBoardDropTarget: Hashable {
    case card(String)
    case column(String)
    case end
    case folder(String)
    case folderCard(String)
    case folderEnd
}

/// Resolves measured targets without consulting the view hierarchy or changing state.
/// The same calculation drives hover feedback and the final drop.
enum SectionDropTargetHitTesting {
    static func target(at point: CGPoint, excluding ids: Set<String>,
                       frames: [SectionBoardDropTarget: CGRect], viewport: CGSize,
                       folderStripHeight: CGFloat) -> SectionBoardDropTarget? {
        guard CGRect(origin: .zero, size: viewport).contains(point) else { return nil }
        // Scroll content retains offscreen geometry. Fixed folder chips must win
        // over cards scrolled underneath them, and blank strip space is no target.
        let contentTop = max(0, min(folderStripHeight, viewport.height))
        if point.y < contentTop {
            let strip = CGRect(x: 0, y: 0, width: viewport.width, height: contentTop)
            for (target, rect) in frames where rect.intersection(strip).contains(point) {
                if case .folder = target { return target }
            }
            return nil
        }
        let visibleContent = CGRect(x: 0, y: contentTop, width: viewport.width, height: max(0, viewport.height - contentTop))
        for (target, rect) in frames where rect.intersection(visibleContent).contains(point) {
            if case .folderCard = target { return target }
            if case .card(let id) = target, !ids.contains(id) { return target }
        }
        for (target, rect) in frames where rect.intersection(visibleContent).contains(point) {
            switch target { case .column, .end: return target; case .card, .folder, .folderCard, .folderEnd: break }
        }
        return nil
    }
}

enum FolderDropTargetHitTesting {
    static func target(at point: CGPoint, excluding ids: Set<String>, frames: [SectionBoardDropTarget: CGRect], viewport: CGSize) -> SectionBoardDropTarget? {
        guard CGRect(origin: .zero, size: viewport).contains(point) else { return nil }
        for (target, rect) in frames where rect.contains(point) {
            if case .folderCard(let id) = target, !ids.contains(id) { return target }
            if case .folderEnd = target { return target }
        }
        return nil
    }
}

private struct SectionBoardFramePreference: PreferenceKey {
    static let defaultValue: [SectionBoardDropTarget: CGRect] = [:]
    static func reduce(value: inout [SectionBoardDropTarget: CGRect], nextValue: () -> [SectionBoardDropTarget: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}
private extension View {
    func sectionBoardTarget(_ target: SectionBoardDropTarget) -> some View {
        background {
            GeometryReader { geometry in
                Color.clear.preference(key: SectionBoardFramePreference.self,
                    value: [target: geometry.frame(in: .named(sectionBoardCoordinateSpace))])
            }
        }
    }
}
private struct SectionBoardDrag {
    let module: ModuleRecord
    let ids: [String]
    let anchor: CGPoint
    let width: CGFloat
    let previewHeight: CGFloat
    var location: CGPoint
}
private struct SectionMarquee {
    let start: CGPoint
    let baseline: Set<String>
    let folderBaseline: Set<String>
    var end: CGPoint
    var rect: CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(start.x - end.x), height: abs(start.y - end.y))
    }
}

private struct FolderBoardDrag {
    let folder: SectionFolder
    let ids: [String]
    let anchor: CGPoint
    let width: CGFloat
    let projectID: String
    let reviewCount: Int
    var location: CGPoint
}

struct SectionBoardView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var watch: WatchController
    let presentation: SectionPresentation
    let onOpen: (ModuleRecord) -> Void
    var browseBackEnabled = false
    @StateObject private var coordinates = SectionCanvasCoordinates()
    @State private var targetFrames: [SectionBoardDropTarget: CGRect] = [:]
    @State private var drag: SectionBoardDrag?
    @State private var folderDrag: FolderBoardDrag?
    @State private var rejectedMixedDrag = false
    @State private var marquee: SectionMarquee?
    @State private var selectedIDs: Set<String> = []
    @State private var selectedFolderIDs: Set<String> = []
    @State private var folderSelectionAnchor: String?
    @State private var selectionMode = false
    @State private var selectionAnchor: String?
    @State private var suppressOpenUntil = Date.distantPast
    @State private var viewportWidth: CGFloat = 800

    private var showsFolderStrip: Bool { !model.sectionFolders.isEmpty && !model.isFolderOverview }
    private var hasActiveDrag: Bool { drag != nil || folderDrag != nil }
    private var chosenFolders: [SectionFolder] { model.visibleFolders.filter { selectedFolderIDs.contains($0.id) } }
    private var visibleModules: [ModuleRecord] {
        let displayed = model.modules
        guard presentation == .board else { return displayed }
        let columns = boardColumns(for: displayed)
        return sectionStatuses.flatMap { columns[$0] ?? [] }
    }
    private func boardColumns(for modules: [ModuleRecord]) -> [WorkStatus: [ModuleRecord]] {
        let grouped = Dictionary(grouping: modules, by: { model.status(for: $0) })
        return Dictionary(uniqueKeysWithValues: sectionStatuses.map { status in
            (status, model.orderedModules(grouped[status] ?? [], status: status))
        })
    }
    private var chosenModules: [ModuleRecord] { visibleModules.filter { selectedIDs.contains($0.id) } }
    private var chosenIDs: [String] { chosenModules.map(\.id) }
    private var scopeKey: String {
        [model.selectedProjectID, model.query, model.filter.rawValue, model.platformFilter ?? "",
         model.statusFilter?.rawValue ?? "", model.visibilityFilter.rawValue, model.prdAssociationFilter.rawValue,
         model.userEditFilter.rawValue, model.selectedFileKey ?? "", model.selectedPageID ?? "", model.selectedSectionParentID ?? "", model.selectedFolderID ?? "", String(model.showsUnfiledSections)].joined(separator: "\u{001f}")
    }

    var body: some View {
        // Resolve source filters and ordering once for this render. Each card
        // receives the shared visible selection instead of scanning the list.
        let displayed = model.modules
        let columns = presentation == .board ? boardColumns(for: displayed) : [:]
        let visible = presentation == .board ? sectionStatuses.flatMap { columns[$0] ?? [] } : displayed
        let chosen = visible.filter { selectedIDs.contains($0.id) }
        let folders = chosenFolders
        VStack(spacing: 0) {
            selectionToolbar(visible: visible, chosen: chosen)
            Divider()
            GeometryReader { geometry in
                let target = folderDrag.flatMap { FolderDropTargetHitTesting.target(at: $0.location, excluding: Set($0.ids), frames: targetFrames, viewport: geometry.size) }
                    ?? drag.flatMap { dropTarget(at: $0.location, excluding: Set($0.ids), viewport: geometry.size) }
                VStack(spacing: 0) {
                    if showsFolderStrip { folderTargets(target: target) }
                    if presentation == .overview {
                        overview(target: target, viewport: geometry.size, modules: visible, chosen: chosen)
                            .browseBackGesture(enabled: browseBackEnabled, navigate: model.navigateUp)
                    }
                    else { board(target: target, viewport: geometry.size, columns: columns, chosen: chosen) }
                }
                .onAppear { viewportWidth = geometry.size.width }
                .onChange(of: geometry.size.width) { _, width in viewportWidth = width }
                .onPreferenceChange(SectionBoardFramePreference.self) { frames in
                    if targetFrames != frames { targetFrames = frames }
                }
                .overlay {
                    SectionCanvasEvents(coordinates: coordinates,
                        cardFrames: targetFrames.compactMap { switch $0.key { case .card, .folder, .folderCard, .folderEnd: return $0.value; default: return nil } },
                        enabled: !model.isBusy,
                        begin: beginMarquee, changed: updateMarquee, ended: { marquee = nil },
                        cancel: cancelInteraction, selectAll: selectAllVisible)
                        .allowsHitTesting(false)
                }
                .overlay(alignment: .topLeading) {
                    if let marquee, marquee.rect.width > 3 || marquee.rect.height > 3 {
                        Rectangle().fill(FigmanStyle.accent.opacity(0.12))
                            .overlay(Rectangle().strokeBorder(FigmanStyle.accent, lineWidth: 1))
                            .frame(width: marquee.rect.width, height: marquee.rect.height)
                            .offset(x: marquee.rect.minX, y: marquee.rect.minY).allowsHitTesting(false)
                    }
                    if let drag {
                        dragPreview(drag, target: target)
                            .frame(width: drag.width)
                            .offset(x: drag.location.x - drag.anchor.x, y: drag.location.y - drag.anchor.y)
                            .allowsHitTesting(false)
                    }
                    if let folderDrag {
                        folderDragPreview(folderDrag)
                            .frame(width: folderDrag.width)
                            .offset(x: folderDrag.location.x - folderDrag.anchor.x, y: folderDrag.location.y - folderDrag.anchor.y)
                            .allowsHitTesting(false)
                    }
                }
                .clipped()
            }
            .coordinateSpace(name: sectionBoardCoordinateSpace)
        }
        .contextMenu {
            if !chosen.isEmpty || !folders.isEmpty {
                WorkspaceSelectionContextActions(modules: chosen, folders: folders, presentation: presentation).disabled(hasActiveDrag)
            }
        }
        .onExitCommand(perform: cancelInteraction)
        .onChange(of: model.isBusy) { _, busy in if busy { cancelDrag(); marquee = nil } }
        .onChange(of: scopeKey) { _, _ in resetSelection() }
        .onChange(of: presentation) { _, _ in resetSelection() }
        .onChange(of: displayed.map(\.id)) { _, ids in
            let visible = Set(ids)
            let remaining = selectedIDs.intersection(visible)
            if selectedIDs != remaining { selectedIDs = remaining }
            if let drag, !Set(drag.ids).isSubset(of: visible) { cancelDrag() }
        }
        .onChange(of: model.visibleFolders.map(\.id)) { _, ids in
            let visible = Set(ids)
            let remaining = selectedFolderIDs.intersection(visible)
            if selectedFolderIDs != remaining { selectedFolderIDs = remaining }
            if let folderDrag, !Set(folderDrag.ids).isSubset(of: visible) { cancelDrag() }
        }
        .onDisappear { resetSelection() }
    }

    private func selectionToolbar(visible: [ModuleRecord], chosen: [ModuleRecord]) -> some View {
        let folders = chosenFolders
        return Group {
            if selectionMode || !selectedIDs.isEmpty || !selectedFolderIDs.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 12) {
                        selectionModeButton
                        selectionCount
                        let pending = model.pendingReviewIDs(in: chosen.map(\.id))
                        if !pending.isEmpty {
                            Menu {
                                SectionReviewDecisionActions { model.batchAcknowledge(ids: pending, needsWork: $0) }
                            } label: {
                                Label(L10n.tr("复核所选（\(pending.count)）", "Review selected (\(pending.count))"), systemImage: "arrow.triangle.branch")
                            }.fixedSize()
                        }
                        if !folders.isEmpty {
                            FolderBatchStatusMenu(ids: folders.map(\.id))
                            Menu(L10n.tr("文件夹操作", "Folder actions")) {
                                FolderSelectionContextActions(folders: folders)
                            }.fixedSize()
                            if !chosen.isEmpty {
                                Menu(L10n.tr("分区操作（\(chosen.count)）", "Section actions (\(chosen.count))")) {
                                    SectionSelectionContextActions(modules: chosen, presentation: presentation)
                                }.fixedSize()
                            }
                        } else {
                            statusBatchMenu(chosenCount: chosen.count)
                            hideBatchButton(chosenCount: chosen.count)
                            MoveSectionsToFolderMenu(ids: chosen.map(\.id))
                        }
                        Menu {
                            selectAllButton(visibleCount: visible.count + model.visibleFolders.count)
                            Divider()
                            if folders.isEmpty {
                                batchActions(selected: chosen).disabled(chosen.isEmpty)
                            }
                            Divider()
                            undoBatchButton
                        } label: { Label(L10n.tr("更多", "More"), systemImage: "ellipsis.circle") }
                        .fixedSize()
                        Spacer(minLength: 0)
                        undoBatchButton
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .disabled(model.isBusy || watch.saving)
                }.scrollIndicators(.hidden)

            } else {
                HStack(spacing: 12) {
                    selectionModeButton
                    Text(L10n.tr("点开预览 · 按住拖动 · ⌘ / Ctrl 点选 · 空白处框选", "Click to open · Hold to drag · ⌘ / Ctrl to select · Drag empty space to select"))
                        .font(FigmanStyle.detailFont).foregroundStyle(.secondary).lineLimit(1)
                        .help(L10n.tr("点击打开分区；⌘ / Ctrl 点选、Shift 连选；从空白处拖动框选；Esc 取消。", "Click to open; ⌘ / Ctrl to select, Shift to select a range; drag empty space for marquee selection; Esc cancels."))
                    Spacer(minLength: 4)
                    if presentation == .overview {
                        SectionGridControls(preferences: $model.preferences, layout: gridLayout(width: viewportWidth), onCommit: model.savePreferences)
                    }
                    undoBatchButton
                }
            }
        }
        // The canvas origin must stay fixed when a marquee changes the selected count.
        .frame(height: 34)
        .padding(.horizontal, 24).padding(.vertical, 11)
        .background(selectedIDs.isEmpty && selectedFolderIDs.isEmpty ? Color(nsColor: .windowBackgroundColor) : FigmanStyle.accent.opacity(0.06))
    }
    private var selectionModeButton: some View {
        Button {
            if selectionMode { resetSelection() } else { selectionMode = true }
        } label: {
            Label(selectionMode ? L10n.tr("完成", "Done") : L10n.tr("批量选择", "Select sections"), systemImage: selectionMode ? "checkmark.circle.fill" : "checkmark.circle")
        }.buttonStyle(.bordered).fixedSize()
    }
    private var selectionCount: some View {
        Text(selectedFolderIDs.isEmpty
             ? L10n.tr("已选 \(selectedIDs.count) 个分区", "\(selectedIDs.count) sections selected")
             : selectedIDs.isEmpty ? L10n.tr("已选 \(selectedFolderIDs.count) 个文件夹", "\(selectedFolderIDs.count) folders selected")
             : L10n.tr("\(selectedFolderIDs.count) 个文件夹 · \(selectedIDs.count) 个分区", "\(selectedFolderIDs.count) folders · \(selectedIDs.count) sections"))
            .font(.system(size: 13, weight: .semibold)).monospacedDigit().fixedSize()
    }
    private func selectAllButton(visibleCount: Int) -> some View {
        Button(L10n.tr("全选当前列表", "Select all shown"), action: selectAllVisible).buttonStyle(.link)
            .disabled(model.isBusy || visibleCount == 0).fixedSize()
    }
    @ViewBuilder private var undoBatchButton: some View {
        if model.folderBatchUndoAvailable {
            Button { model.undoFolderBatch() } label: { Label(L10n.tr("撤销文件夹操作", "Undo folder action"), systemImage: "arrow.uturn.backward") }
                .disabled(model.isBusy).fixedSize()
        }
        if model.sectionBatchUndoAvailable {
            Button { model.undoSectionBatch() } label: { Label(L10n.tr("撤销批量操作", "Undo batch"), systemImage: "arrow.uturn.backward") }
                .disabled(model.isBusy).fixedSize()
        }
    }
    private func statusBatchMenu(chosenCount: Int) -> some View {
        Menu {
            ForEach(sectionStatuses) { status in
                Button { model.batchSetStatus(ids: chosenIDs, status: status) } label: {
                    Label(status.title, systemImage: sectionStatusIcon(status))
                }
            }
        } label: { Label(L10n.tr("修改状态", "Set status"), systemImage: "circle.lefthalf.filled") }
        .disabled(chosenCount == 0).fixedSize()
        .help(L10n.tr("只修改当前选中的分区", "Changes only selected sections"))
    }
    private func hideBatchButton(chosenCount: Int) -> some View {
        Button {
            watch.setHidden(modules: chosenModules, projectID: model.selectedProjectID, hidden: model.filter != .hidden)
        } label: {
            Label(model.filter == .hidden ? L10n.tr("恢复显示", "Unhide") : L10n.tr("隐藏", "Hide"), systemImage: model.filter == .hidden ? "eye" : "eye.slash")
        }.disabled(chosenCount == 0 || watch.saving).fixedSize()
            .help(L10n.tr("仅影响本机列表；在左侧「已隐藏」可恢复，设计与进度保留。", "Only affects local lists. Restore from Hidden; designs and progress are preserved."))
    }
    @ViewBuilder private func batchActions(selected: [ModuleRecord]) -> some View {
        Menu {
            Button(L10n.tr("关注所选分区", "Star selected")) { model.batchSetStarred(ids: chosenIDs, starred: true) }
            Button(L10n.tr("取消关注", "Unstar selected")) { model.batchSetStarred(ids: chosenIDs, starred: false) }
        } label: { Label(L10n.tr("关注", "Star"), systemImage: "star") }
        Menu {
            ForEach(sectionPlatformTags, id: \.id) { tag in
                Menu(tag.title) {
                    Button(L10n.tr("添加标签", "Add tag")) { model.batchSetPlatformTag(ids: chosenIDs, tag: tag.id, enabled: true) }
                    Button(L10n.tr("移除标签", "Remove tag")) { model.batchSetPlatformTag(ids: chosenIDs, tag: tag.id, enabled: false) }
                }
            }
        } label: { Label(L10n.tr("平台", "Platforms"), systemImage: "tag") }
        Menu {
            Button(L10n.tr("移到最前", "Move to start")) { moveSelectedToEdge(end: false) }
            Button(L10n.tr("移到最后", "Move to end")) { moveSelectedToEdge(end: true) }
        } label: { Label(L10n.tr("排序", "Reorder"), systemImage: "arrow.up.arrow.down") }
        .disabled(presentation == .board && Set(selected.map { model.status(for: $0) }).count > 1)
        .help(presentation == .board ? L10n.tr("看板排序请先选择同一状态列的分区；跨列可直接拖动", "To reorder the board, select sections in one status column; drag to move across columns") : L10n.tr("调整本机顺序，不改变开发状态", "Change local order without changing status"))
        Button { model.presentAIOrganization(modules: chosenModules, preselectAll: true) } label: {
            Label(L10n.tr("AI 整理…", "Organize with AI…"), systemImage: "sparkles")
        }
        .help(L10n.tr("仅整理所选分区，生成后先对比确认；每次最多 20 个", "Only selected sections; review changes before applying. Up to 20 per batch."))
        .disabled(selected.count > 20)
    }
    private func moveSelectedToEdge(end: Bool) {
        if presentation == .overview {
            model.reorderModules(ids: chosenIDs, beforeID: end ? nil : visibleModules.first { !selectedIDs.contains($0.id) }?.id)
        } else {
            guard let first = chosenModules.first else { return }
            let status = model.status(for: first)
            guard chosenModules.allSatisfy({ model.status(for: $0) == status }) else { return }
            let before = end ? nil : model.orderedModules(status: status).first { !selectedIDs.contains($0.id) }?.id
            model.moveModules(ids: chosenIDs, to: status, beforeID: before)
        }
    }
    private func gridLayout(width: CGFloat) -> SectionGridLayout {
        SectionGridLayout(availableWidth: Double(width), preferredColumns: model.preferences.sectionGridColumns,
                          preferredCardWidth: model.preferences.sectionCardWidth)
    }
    private func overview(target: SectionBoardDropTarget?, viewport: CGSize, modules: [ModuleRecord], chosen: [ModuleRecord]) -> some View {
        let layout = gridLayout(width: viewport.width)
        let foldersChosen = chosenFolders
        return ScrollView {
            if model.isFolderOverview { folderGrid(target: target) }
            if !modules.isEmpty && model.isFolderOverview && !model.visibleFolders.isEmpty {
                Text(L10n.tr("未归档分区", "Unfiled sections")).font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 24).padding(.top, 8)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: layout.gap, alignment: .top), count: layout.effectiveColumns), alignment: .leading, spacing: 20) {
                ForEach(modules) { module in
                    card(module, compact: false, target: target, previewHeight: layout.previewHeight,
                         contextModules: selectedIDs.contains(module.id) ? chosen : [module],
                         contextFolders: selectedIDs.contains(module.id) ? foldersChosen : [])
                }
            }
            .padding(.horizontal, layout.effectiveHorizontalInset).padding(.vertical, 24)
            if !modules.isEmpty {
                endTarget(targeted: target == .end, status: nil)
                    .padding(.horizontal, layout.effectiveHorizontalInset).padding(.bottom, 24).sectionBoardTarget(.end)
            }
        }
    }
    private func folderGrid(target: SectionBoardDropTarget?) -> some View {
        let folders = model.visibleFolders
        let selected = folders.filter { selectedFolderIDs.contains($0.id) }
        let selectedSections = chosenModules
        let ownership = model.folderOwnership
        let reviewCounts = model.folderReviewCounts
        let matches = Dictionary(grouping: model.folderMatchingModules, by: { ownership[$0.id] ?? "" }).mapValues(\.count)
        return VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 14, alignment: .top)], alignment: .leading, spacing: 14) {
                ForEach(folders) { folder in
                    SelectableFolderCard(folder: folder,
                        detail: model.hasSectionCriteria
                            ? L10n.tr("\(matches[folder.id, default: 0]) 项匹配", "\(matches[folder.id, default: 0]) matches")
                            : L10n.tr("\(folder.sectionIDs.count) 个分区", "\(folder.sectionIDs.count) sections"),
                        reviewCount: reviewCounts[folder.id, default: 0], selected: selectedFolderIDs.contains(folder.id),
                        selectionMode: selectionMode, targeted: folderDrag == nil && target == .folderCard(folder.id), disabled: model.isBusy,
                        coordinates: coordinates, onClick: { clickFolder(folder, modifiers: $0) },
                        onContext: { prepareFolderContext(folder) },
                        onDrag: { updateFolderDrag(folder, point: $0, start: $1) },
                        onEnd: finishFolderDrag, onCancel: cancelDrag,
                        actions: AnyView(folderContext(folder,
                            folders: selectedFolderIDs.contains(folder.id) ? selected : [folder],
                            modules: selectedFolderIDs.contains(folder.id) ? selectedSections : [])))
                    .opacity(folderDrag?.ids.contains(folder.id) == true ? 0.35 : 1)
                    .overlay(alignment: .top) {
                        if folderDrag != nil && target == .folderCard(folder.id) {
                            Capsule().fill(FigmanStyle.accent).frame(height: 4).offset(y: -6).allowsHitTesting(false)
                        }
                    }
                    .sectionBoardTarget(.folderCard(folder.id))
                }
            }
            if !folders.isEmpty {
                Text(target == .folderEnd ? L10n.tr("松开，放到文件夹最后", "Release to place folders last") : L10n.tr("文件夹按手动顺序排列 · 拖到这里放在最后", "Folders use manual order · Drop here to place last"))
                    .font(.system(size: 12)).foregroundStyle(target == .folderEnd ? FigmanStyle.accent : .secondary)
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .background(target == .folderEnd ? FigmanStyle.selection : Color.secondary.opacity(0.025), in: RoundedRectangle(cornerRadius: 8))
                    .sectionBoardTarget(.folderEnd)
            }
        }.padding(.horizontal, 24).padding(.top, folders.isEmpty ? 0 : 20).padding(.bottom, folders.isEmpty ? 0 : 12)
    }
    @ViewBuilder private func folderContext(_ folder: SectionFolder, folders: [SectionFolder], modules: [ModuleRecord]) -> some View {
        if folders.count == 1 && modules.isEmpty {
            Button(L10n.tr("打开文件夹", "Open folder")) { model.selectFolder(folder.id, preservingFilters: true) }
            SectionFolderActions(folder: folder)
            Divider()
        }
        WorkspaceSelectionContextActions(modules: modules, folders: folders, presentation: presentation)
            .disabled(hasActiveDrag)
    }
    private func folderTargets(target: SectionBoardDropTarget?) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                folderTarget(id: "", title: L10n.tr("未归档", "Unfiled"), target: target)
                ForEach(model.sectionFolders) { folder in folderTarget(id: folder.id, title: folder.title, target: target) }
            }.padding(.horizontal, 24).padding(.vertical, 10)
        }.frame(height: sectionFolderStripHeight).background(Color.secondary.opacity(0.035))
    }
    private func folderTarget(id: String, title: String, target: SectionBoardDropTarget?) -> some View {
        let targeted = target == .folder(id)
        return Button { model.selectFolder(id.isEmpty ? nil : id, unfiled: id.isEmpty) } label: {
            Label(title, systemImage: id.isEmpty ? "tray" : "folder")
                .font(.system(size: 13, weight: .medium)).lineLimit(1)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(targeted ? FigmanStyle.selection : Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(targeted ? FigmanStyle.accent : Color.secondary.opacity(0.2), lineWidth: targeted ? 2 : 1))
        }.buttonStyle(.plain).disabled(model.isBusy)
            .help(L10n.tr("点击查看；拖入分区可收纳到这里", "Click to view; drop sections here to organize"))
            .sectionBoardTarget(.folder(id))
    }
    private func board(target: SectionBoardDropTarget?, viewport: CGSize, columns: [WorkStatus: [ModuleRecord]], chosen: [ModuleRecord]) -> some View {
        let foldersChosen = chosenFolders
        return ScrollView([.horizontal, .vertical]) {
            VStack(alignment: .leading, spacing: 0) {
            if model.isFolderOverview { folderGrid(target: target).frame(width: viewport.width) }
            HStack(alignment: .top, spacing: 16) {
                ForEach(sectionStatuses) { status in
                    let modules = columns[status] ?? []
                    LazyVStack(alignment: .leading, spacing: 14) {
                        HStack {
                            SectionStatusBadge(status: status).font(FigmanStyle.bodyFont.weight(.semibold))
                            Spacer(); Text("\(modules.count)").font(FigmanStyle.detailFont.monospacedDigit()).foregroundStyle(.secondary)
                        }.padding(.horizontal, 3)
                        ForEach(modules) { module in
                            card(module, compact: true, target: target,
                                 contextModules: selectedIDs.contains(module.id) ? chosen : [module],
                         contextFolders: selectedIDs.contains(module.id) ? foldersChosen : [])
                        }
                        endTarget(targeted: target == .column(status.rawValue), status: status).sectionBoardTarget(.column(status.rawValue))
                    }
                    .padding(12).frame(width: max(260, (viewport.width - 96) / 4))
                    .background(Color.secondary.opacity(0.035), in: RoundedRectangle(cornerRadius: 16))
                }
            }
            .padding(24).frame(minWidth: viewport.width, minHeight: viewport.height, alignment: .topLeading)
            }
        }
    }
    private func card(_ module: ModuleRecord, compact: Bool, target: SectionBoardDropTarget?, previewHeight: Double? = nil, contextModules: [ModuleRecord], contextFolders: [SectionFolder]) -> some View {
        SectionCard(module: module, compact: compact, presentation: presentation, onOpen: { click($0, modifiers: NSEvent.modifierFlags) }, onPreview: onOpen,
            contextModules: contextModules, contextFolders: contextFolders, onContextSelection: { prepareContextSelection(module) },
            detailInteractionDisabled: hasActiveDrag, previewHeight: previewHeight, selected: selectedIDs.contains(module.id), selectionMode: selectionMode,
            onToggleSelection: { click(module, modifiers: NSEvent.modifierFlags.union(.command)) }, coordinates: coordinates,
            onPointerClick: { click(module, modifiers: $0) },
            onPointerDragChanged: { point, start in updateDrag(module: module, point: point, start: start) },
            onPointerDragEnded: finishDrag, onPointerDragCancelled: cancelDrag)
            .opacity(drag?.ids.contains(module.id) == true ? 0.35 : 1)
            .overlay(alignment: .top) {
                if target == .card(module.id) {
                    Capsule().fill(FigmanStyle.accent).frame(height: 4).offset(y: -8).allowsHitTesting(false)
                }
            }
            .sectionBoardTarget(.card(module.id))
    }
    private func prepareContextSelection(_ module: ModuleRecord) {
        guard !model.isBusy, !hasActiveDrag else { return }
        focusSelectionCanvas()
        if !selectedIDs.contains(module.id) { selectedFolderIDs = [] }
        selectedIDs = Set(SectionContextSelection.ids(clickedID: module.id, selectedIDs: selectedIDs, visibleIDs: visibleModules.map(\.id)))
        selectionMode = !selectedIDs.isEmpty
        selectionAnchor = module.id
    }
    private func endTarget(targeted: Bool, status: WorkStatus?) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.down.to.line")
            Text(targeted ? L10n.tr("松开，移到这里", "Release to move here") : L10n.tr("拖到这里，排在最后", "Drag here to place last"))
        }
        .font(FigmanStyle.detailFont).foregroundStyle(targeted ? FigmanStyle.accent : Color.secondary)
        .frame(maxWidth: .infinity, minHeight: 62)
        .background(targeted ? FigmanStyle.accent.opacity(0.09) : Color.secondary.opacity(0.025), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(style: StrokeStyle(lineWidth: targeted ? 2 : 1, dash: [5, 4])).foregroundStyle(targeted ? FigmanStyle.accent : Color.secondary.opacity(0.2)))
    }
    private func click(_ module: ModuleRecord, modifiers: NSEvent.ModifierFlags) {
        guard !hasActiveDrag, Date() > suppressOpenUntil else { return }
        if modifiers.contains(.shift) {
            let ids = visibleModules.map(\.id)
            if let anchor = selectionAnchor, let from = ids.firstIndex(of: anchor), let to = ids.firstIndex(of: module.id) {
                selectedIDs.formUnion(ids[min(from, to)...max(from, to)])
            } else { selectedIDs.insert(module.id); selectionAnchor = module.id }
            selectionMode = true
        } else if selectionMode || modifiers.contains(.command) || modifiers.contains(.control) { toggleSelection(module.id) }
        else if !model.browsableChildSections(for: module).isEmpty { model.enterSection(module) }
        else { onOpen(module) }
    }
    private func toggleSelection(_ id: String) {
        guard !hasActiveDrag, !model.isBusy else { return }
        focusSelectionCanvas()
        selectionMode = true; selectionAnchor = id
        if selectedIDs.contains(id) { selectedIDs.remove(id) } else { selectedIDs.insert(id) }
    }
    private func selectAllVisible() {
        guard !model.isBusy, !hasActiveDrag, !rejectedMixedDrag else { return }
        focusSelectionCanvas()
        selectionMode = true; selectedIDs = Set(visibleModules.map(\.id)); selectionAnchor = visibleModules.first?.id
        selectedFolderIDs = Set(model.visibleFolders.map(\.id)); folderSelectionAnchor = model.visibleFolders.first?.id
    }
    private func focusSelectionCanvas() {
        // Checkbox and context-menu clicks are SwiftUI controls and otherwise leave
        // keyboard focus in the sidebar. Keep Escape and Cmd-A with this selection.
        if let view = coordinates.view { view.window?.makeFirstResponder(view) }
    }
    private func beginMarquee(_ point: CGPoint, modifiers: NSEvent.ModifierFlags) {
        guard !hasActiveDrag else { return }
        let additive = modifiers.contains(.command) || modifiers.contains(.control) || modifiers.contains(.shift)
        let baseline = additive ? selectedIDs : []
        let folders = additive ? selectedFolderIDs : []
        marquee = SectionMarquee(start: point, baseline: baseline, folderBaseline: folders, end: point)
        selectedIDs = baseline
        selectedFolderIDs = folders
    }
    private func updateMarquee(_ point: CGPoint) {
        guard var selection = marquee else { return }
        guard selection.end != point else { return }
        selection.end = point; marquee = selection
        guard selection.rect.width > 3 || selection.rect.height > 3 else { return }
        if !selectionMode { selectionMode = true }
        let visible = Set(visibleModules.map(\.id))
        let enclosed = targetFrames.compactMap { target, rect -> String? in
            if case .card(let id) = target, visible.contains(id), rect.intersects(selection.rect) { return id }
            return nil
        }
        let selected = selection.baseline.union(enclosed)
        if selectedIDs != selected { selectedIDs = selected }
        let visibleFolders = Set(model.visibleFolders.map(\.id))
        let folderHits = targetFrames.compactMap { target, rect -> String? in
            if case .folderCard(let id) = target, visibleFolders.contains(id), rect.intersects(selection.rect) { return id }
            return nil
        }
        let folders = selection.folderBaseline.union(folderHits)
        if selectedFolderIDs != folders { selectedFolderIDs = folders }
    }
    private func dropTarget(at point: CGPoint, excluding ids: Set<String>, viewport: CGSize) -> SectionBoardDropTarget? {
        SectionDropTargetHitTesting.target(at: point, excluding: ids, frames: targetFrames, viewport: viewport,
                                           folderStripHeight: showsFolderStrip ? sectionFolderStripHeight : 0)
    }
    private func updateDrag(module: ModuleRecord, point: CGPoint, start: CGPoint) {
        guard !model.isBusy, folderDrag == nil, !rejectedMixedDrag else { return }
        if drag == nil {
            if selectedIDs.contains(module.id), !selectedFolderIDs.isEmpty { rejectMixedDrag(); return }
            if !selectedIDs.contains(module.id) { selectedIDs = [module.id]; selectedFolderIDs = [] }
            selectionMode = true
            let rect = targetFrames[.card(module.id)] ?? CGRect(x: start.x - 20, y: start.y - 20, width: 320, height: 400)
            let ids = selectedIDs.contains(module.id) ? chosenIDs : [module.id]
            drag = SectionBoardDrag(module: module, ids: ids, anchor: CGPoint(x: start.x - rect.minX, y: start.y - rect.minY), width: rect.width, previewHeight: presentation == .board ? 176 : gridLayout(width: viewportWidth).previewHeight, location: point)
            suppressOpenUntil = .distantFuture
            SectionDragDiagnostics.record("gesture-begin", ["node": module.nodeID, "count": "\(ids.count)"])
        } else { drag?.location = point }
    }
    private func finishDrag(_ point: CGPoint) {
        if rejectedMixedDrag { cancelDrag(); return }
        guard let drag else { return }
        defer { cancelDrag() }
        guard !model.isBusy, let view = coordinates.view,
              let target = dropTarget(at: point, excluding: Set(drag.ids), viewport: view.bounds.size) else { return }
        switch target {
        case .card(let id):
            if presentation == .overview { model.reorderModules(ids: drag.ids, beforeID: id) }
            else if let before = model.modules.first(where: { $0.id == id }) { model.moveModules(ids: drag.ids, to: model.status(for: before), beforeID: id) }
        case .column(let status):
            if let status = WorkStatus(rawValue: status) { model.moveModules(ids: drag.ids, to: status, beforeID: nil) }
        case .end: model.reorderModules(ids: drag.ids, beforeID: nil)
        case .folder(let id), .folderCard(let id): model.moveToFolder(ids: drag.ids, folderID: id.isEmpty ? nil : id)
        case .folderEnd: break
        }
        SectionDragDiagnostics.record("gesture-applied", ["node": drag.module.nodeID, "count": "\(drag.ids.count)"])
    }
    private func cancelDrag() {
        let wasDragging = hasActiveDrag || rejectedMixedDrag
        drag = nil; folderDrag = nil; rejectedMixedDrag = false
        if wasDragging { suppressOpenUntil = Date().addingTimeInterval(0.3) }
    }
    private func cancelInteraction() {
        if hasActiveDrag || rejectedMixedDrag { cancelDrag() }
        else if let marquee { selectedIDs = marquee.baseline; selectedFolderIDs = marquee.folderBaseline; self.marquee = nil }
        else { resetSelection() }
    }
    private func resetSelection() { cancelDrag(); marquee = nil; selectedIDs = []; selectedFolderIDs = []; selectionAnchor = nil; folderSelectionAnchor = nil; selectionMode = false }
    private func rejectMixedDrag() {
        rejectedMixedDrag = true
        model.infoMessage = L10n.tr("文件夹和分区请分别拖动；右键可按类型批量管理。", "Drag folders and sections separately. Right-click to manage each selected type.")
    }
    private func clickFolder(_ folder: SectionFolder, modifiers: NSEvent.ModifierFlags) {
        guard !model.isBusy, !hasActiveDrag, Date() > suppressOpenUntil else { return }
        if selectionMode || modifiers.contains(.command) || modifiers.contains(.control) || modifiers.contains(.shift) {
            focusSelectionCanvas(); selectionMode = true
            let ids = model.visibleFolders.map(\.id)
            if modifiers.contains(.shift), let anchor = folderSelectionAnchor,
               let from = ids.firstIndex(of: anchor), let to = ids.firstIndex(of: folder.id) {
                selectedFolderIDs.formUnion(ids[min(from, to)...max(from, to)])
            } else {
                if selectedFolderIDs.contains(folder.id) { selectedFolderIDs.remove(folder.id) }
                else { selectedFolderIDs.insert(folder.id) }
                folderSelectionAnchor = folder.id
            }
        } else { model.selectFolder(folder.id, preservingFilters: true) }
    }
    private func prepareFolderContext(_ folder: SectionFolder) {
        guard !model.isBusy, !hasActiveDrag else { return }
        focusSelectionCanvas()
        if !selectedFolderIDs.contains(folder.id) { selectedIDs = [] }
        selectedFolderIDs = Set(SectionContextSelection.ids(clickedID: folder.id, selectedIDs: selectedFolderIDs, visibleIDs: model.visibleFolders.map(\.id)))
        selectionMode = !selectedFolderIDs.isEmpty; folderSelectionAnchor = folder.id
    }
    private func updateFolderDrag(_ folder: SectionFolder, point: CGPoint, start: CGPoint) {
        guard !model.isBusy, drag == nil, !rejectedMixedDrag else { return }
        if folderDrag == nil {
            if selectedFolderIDs.contains(folder.id), !selectedIDs.isEmpty { rejectMixedDrag(); return }
            if !selectedFolderIDs.contains(folder.id) { selectedFolderIDs = [folder.id]; selectedIDs = [] }
            selectionMode = true
            let rect = targetFrames[.folderCard(folder.id)] ?? CGRect(x: start.x - 20, y: start.y - 20, width: 280, height: 130)
            folderDrag = FolderBoardDrag(folder: folder, ids: chosenFolders.map(\.id),
                anchor: CGPoint(x: start.x - rect.minX, y: start.y - rect.minY), width: rect.width,
                projectID: model.selectedProjectID, reviewCount: model.folderReviewCount(folder), location: point)
            suppressOpenUntil = .distantFuture
        } else { folderDrag?.location = point }
    }
    private func finishFolderDrag(_ point: CGPoint) {
        if rejectedMixedDrag { cancelDrag(); return }
        guard let folderDrag else { return }
        defer { cancelDrag() }
        let visible = Set(model.visibleFolders.map(\.id))
        guard !model.isBusy, folderDrag.projectID == model.selectedProjectID,
              !folderDrag.ids.isEmpty, Set(folderDrag.ids).isSubset(of: visible), let view = coordinates.view,
              let target = FolderDropTargetHitTesting.target(at: point, excluding: Set(folderDrag.ids), frames: targetFrames, viewport: view.bounds.size) else { return }
        switch target {
        case .folderCard(let before) where visible.contains(before): model.reorderFolders(ids: folderDrag.ids, beforeID: before)
        case .folderEnd: model.reorderFolders(ids: folderDrag.ids, beforeID: nil)
        default: break
        }
    }
    private func folderDragPreview(_ drag: FolderBoardDrag) -> some View {
        SelectableFolderCard(folder: drag.folder, detail: L10n.tr("\(drag.folder.sectionIDs.count) 个分区", "\(drag.folder.sectionIDs.count) sections"),
            reviewCount: drag.reviewCount, previewOnly: true)
            .overlay(alignment: .topTrailing) {
                if drag.ids.count > 1 {
                    Text(L10n.tr("\(drag.ids.count) 个文件夹", "\(drag.ids.count) folders"))
                        .font(.system(size: 12, weight: .semibold)).padding(7)
                        .foregroundStyle(.white).background(FigmanStyle.accent, in: Capsule()).offset(y: -12)
                }
            }
            .shadow(color: .black.opacity(0.22), radius: 16, y: 8).opacity(0.94).accessibilityHidden(true)
    }
    private func dragPreview(_ drag: SectionBoardDrag, target: SectionBoardDropTarget?) -> some View {
        SectionCard(module: drag.module, compact: presentation == .board, presentation: presentation, onOpen: { _ in }, detailInteractionDisabled: true, previewHeight: drag.previewHeight,
            selected: false, previewOnly: true)
            .overlay(alignment: .topTrailing) {
                if drag.ids.count > 1 {
                    Text(L10n.tr("\(drag.ids.count) 个分区", "\(drag.ids.count) sections"))
                        .font(.system(size: 13, weight: .semibold)).padding(.horizontal, 11).padding(.vertical, 7)
                        .foregroundStyle(.white).background(FigmanStyle.accent, in: Capsule()).padding(12)
                }
            }
            .overlay(alignment: .bottom) {
                Text(target == nil ? L10n.tr("拖到目标卡片 · Esc 取消", "Drag to a target · Esc cancels") : L10n.tr("松开放置 · Esc 取消", "Release to place · Esc cancels"))
                    .font(.system(size: 12, weight: .medium)).padding(9).frame(maxWidth: .infinity)
                    .background(.regularMaterial)
            }
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .shadow(color: .black.opacity(0.22), radius: 18, y: 9).opacity(0.94)
            .accessibilityHidden(true)
    }
}

struct SectionCard: View {
    @EnvironmentObject var model: AppModel
    let module: ModuleRecord
    let compact: Bool
    var presentation: SectionPresentation = .board
    let onOpen: (ModuleRecord) -> Void
    var onPreview: ((ModuleRecord) -> Void)?
    var contextModules: [ModuleRecord] = []
    var contextFolders: [SectionFolder] = []
    var onContextSelection: (() -> Void)?
    var detailInteractionDisabled = false
    var previewHeight: Double?
    var selected = false
    var selectionMode = false
    var previewOnly = false
    var onToggleSelection: (() -> Void)?
    var coordinates: SectionCanvasCoordinates?
    var onPointerClick: ((NSEvent.ModifierFlags) -> Void)?
    var onPointerDragChanged: ((CGPoint, CGPoint) -> Void)?
    var onPointerDragEnded: ((CGPoint) -> Void)?
    var onPointerDragCancelled: (() -> Void)?

    var body: some View {
        let group = model.sectionGroup(for: module)
        let childCount = model.browsableChildSections(for: module).count
        VStack(alignment: .leading, spacing: 0) {
            Button { onOpen(module) } label: {
                SectionThumbnail(fileKey: module.fileKey, nodeID: module.nodeID, name: module.name, height: previewHeight ?? (compact ? 176 : 252))
                    .overlay(alignment: .topLeading) { SectionStatusBadge(status: model.status(for: module), filled: true).padding(11) }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.tr("打开分区 \(module.name)", "Open section \(module.name)"))
            .overlay { pointerSurface() }
            .overlay(alignment: .topTrailing) {
                if !previewOnly, let onToggleSelection {
                    Button(action: onToggleSelection) {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(selected ? FigmanStyle.accent : Color.secondary)
                            .frame(width: 32, height: 32).background(.regularMaterial, in: Circle())
                    }
                    .buttonStyle(.plain).padding(9)
                    .accessibilityLabel(selected ? L10n.tr("取消选择 \(module.name)", "Deselect \(module.name)") : L10n.tr("选择 \(module.name)", "Select \(module.name)"))
                    .help(L10n.tr("选择后可批量管理；Shift 点选可连选", "Select for batch actions; Shift-click selects a range"))
                    .disabled(model.isBusy || detailInteractionDisabled)
                }
            }
            VStack(alignment: .leading, spacing: compact ? 10 : 12) {
                HStack(alignment: .top, spacing: 8) {
                    Button { onOpen(module) } label: {
                        Text(model.displayTitle(for: module)).font(.system(size: compact ? 14 : 16, weight: .semibold))
                            .foregroundStyle(.primary).lineLimit(2, reservesSpace: !compact)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(height: compact ? nil : 44, alignment: .topLeading)
                            .help(model.displayTitle(for: module))
                    }
                    .buttonStyle(.plain).overlay { pointerSurface() }
                    Button { model.toggleStar(module) } label: {
                        Image(systemName: model.progress(for: module).starred ? "star.fill" : "star")
                            .foregroundStyle(model.progress(for: module).starred ? Color.orange : Color.secondary)
                            .frame(width: 25, height: 25)
                    }
                    .buttonStyle(.plain).disabled(model.isBusy || detailInteractionDisabled || previewOnly)
                    .help(model.progress(for: module).starred ? L10n.tr("取消关注", "Unstar") : L10n.tr("关注分区", "Star section"))
                    .accessibilityLabel(model.progress(for: module).starred ? L10n.tr("取消关注", "Unstar") : L10n.tr("关注分区", "Star section"))
                }
                Text(model.hasSectionCriteria || model.filter != .all || group?.parentSectionID != nil ? module.path : module.pageName)
                    .font(FigmanStyle.detailFont).foregroundStyle(.secondary).lineLimit(1).help(module.path)
                HStack(spacing: 13) {
                    Label(L10n.tr("\(group?.screens.count ?? 0) 子页面", "\(group?.screens.count ?? 0) screens"), systemImage: "rectangle.on.rectangle")
                    Label(L10n.tr("\(group?.annotations.count ?? 0) 说明", "\(group?.annotations.count ?? 0) notes"), systemImage: "text.bubble")
                }.font(FigmanStyle.detailFont).foregroundStyle(.secondary).lineLimit(1)
                if !compact || model.platformProgress(for: module).needsReview {
                    // Keep overview rows stable when a design update arrives or is acknowledged.
                    Group {
                        if previewOnly { reviewLabel }
                        else {
                            Menu {
                                SectionReviewDecisionActions { model.acknowledge(module, needsWork: $0) }
                            } label: {
                                HStack(spacing: 5) {
                                    reviewLabel
                                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                                }
                            }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                            .disabled(model.isBusy || detailInteractionDisabled || selectionMode || !model.platformProgress(for: module).needsReview)
                            .help(L10n.tr("直接复核此分区；确认无影响会保留当前进度，需要修改会设为进行中。", "Review this section: No impact keeps its status; Needs changes sets it to In progress."))
                            .accessibilityLabel(L10n.tr("复核分区 \(module.name)", "Review section \(module.name)"))
                        }
                    }
                    .font(FigmanStyle.detailFont.weight(.semibold)).foregroundStyle(.orange).lineLimit(1)
                    .padding(.horizontal, 9).padding(.vertical, 6).background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                    .opacity(model.platformProgress(for: module).needsReview ? 1 : 0)
                    .accessibilityHidden(!model.platformProgress(for: module).needsReview)
                }
                PlatformTagChips(module: module, editable: false, singleLine: !compact)
                HStack {
                    Image(systemName: "line.3.horizontal").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                        .frame(width: 30, height: 28).background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
                        .overlay { pointerSurface(dragOnly: true) }
                        .help(L10n.tr("拖动排序；在进度看板中可跨列调整状态", "Drag to reorder; move across board columns to change status"))
                        .accessibilityLabel(L10n.tr("拖动分区 \(module.name)", "Drag section \(module.name)"))
                    if childCount > 0 {
                        Button { model.enterSection(module) } label: {
                            Label(L10n.tr("\(childCount) 个子分区", "\(childCount) subsections"), systemImage: "folder.fill")
                                .font(FigmanStyle.detailFont.weight(.semibold)).lineLimit(1)
                        }.buttonStyle(.link).disabled(detailInteractionDisabled || selectionMode || previewOnly)
                            .help(L10n.tr("进入 \(childCount) 个子分区", "Open \(childCount) subsections"))
                            .accessibilityLabel(L10n.tr("进入 \(childCount) 个子分区", "Open \(childCount) subsections"))
                    } else if module.isHidden {
                        Label(L10n.tr("隐藏来源", "Hidden in source"), systemImage: "eye.slash").font(FigmanStyle.detailFont).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Menu { contextActions } label: { Image(systemName: "ellipsis").frame(width: 25, height: 22) }
                        .menuStyle(.borderlessButton).fixedSize().disabled(detailInteractionDisabled || previewOnly)
                        .help(L10n.tr("分区操作与排序", "Section actions & ordering"))
                        .accessibilityLabel(L10n.tr("\(module.name) 的操作与排序", "Actions & ordering for \(module.name)"))
                }
            }.padding(compact ? 13 : 16)
        }
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(selected ? FigmanStyle.accent : Color.secondary.opacity(0.14), lineWidth: selected ? 2 : 1))
        .shadow(color: .black.opacity(0.025), radius: 6, y: 3)
        .allowsHitTesting(!previewOnly)
        .contextMenu { if !previewOnly { contextActions } }
        .accessibilityValue(selected ? L10n.tr("已选中", "Selected") : L10n.tr("未选中", "Not selected"))
    }
    private var reviewLabel: some View {
        Label(L10n.tr("设计已更新 · 待复核", "Updated · Review needed"), systemImage: "arrow.triangle.branch")
    }
    @ViewBuilder private var contextActions: some View {
        if !contextModules.isEmpty {
            if contextModules.count == 1 && contextFolders.isEmpty {
                Button(L10n.tr("打开分区", "Open section")) {
                    if !model.browsableChildSections(for: module).isEmpty { model.enterSection(module) }
                    else { (onPreview ?? onOpen)(module) }
                }
                if !model.browsableChildSections(for: module).isEmpty, let onPreview {
                    Button(L10n.tr("查看整体预览", "Preview whole section")) { onPreview(module) }
                }
                Button(L10n.tr("编辑标题与简介…", "Edit title & summary…")) { model.presentSectionInfoEditor(module) }.disabled(model.isBusy)
                Divider()
            }
            WorkspaceSelectionContextActions(modules: contextModules, folders: contextFolders, presentation: presentation).disabled(detailInteractionDisabled)
        } else {
            SectionActionItems(module: module, presentation: presentation, onOpen: onOpen, onPreview: onPreview)
        }
    }
    @ViewBuilder private func pointerSurface(dragOnly: Bool = false) -> some View {
        if let coordinates, !previewOnly {
            SectionPointerSurface(coordinates: coordinates, enabled: !model.isBusy, dragOnly: dragOnly, contextClick: onContextSelection,
                click: { onPointerClick?($0) }, dragChanged: { onPointerDragChanged?($0, $1) },
                dragEnded: { onPointerDragEnded?($0) }, dragCancelled: { onPointerDragCancelled?() })
                .accessibilityHidden(true)
        }
    }
}

struct SectionActionItems: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var watch: WatchController
    let module: ModuleRecord
    let presentation: SectionPresentation
    let onOpen: (ModuleRecord) -> Void
    var onPreview: ((ModuleRecord) -> Void)?

    var body: some View {
        if !model.browsableChildSections(for: module).isEmpty, let onPreview {
            Button(L10n.tr("查看整体预览", "Preview whole section")) { onPreview(module) }
        }
        Button(L10n.tr("打开分区", "Open section")) { onOpen(module) }
        Button(L10n.tr("编辑标题与简介…", "Edit title & summary…")) { model.presentSectionInfoEditor(module) }.disabled(model.isBusy)
        MoveSectionsToFolderMenu(ids: [module.id])
        Button(L10n.tr("在 Figma 中打开", "Open in Figma")) { model.openSource(module) }
        WatchNodeActions(projectID: model.selectedProjectID, projectName: model.currentProjectName,
            fileKey: module.fileKey, nodeID: module.nodeID, title: module.name, kind: .section)
        Button(model.filter == .hidden ? L10n.tr("恢复显示", "Unhide") : L10n.tr("隐藏此分区", "Hide this section")) {
            watch.setHidden(modules: [module], projectID: model.selectedProjectID, hidden: model.filter != .hidden)
        }
            .disabled(model.isBusy)
        Divider()
        ForEach(sectionStatuses) { status in
            Button {
                model.moveModule(id: module.id, to: status, beforeID: nil)
            } label: {
                if model.status(for: module) == status {
                    Label(status.title, systemImage: "checkmark")
                } else { Text(L10n.tr("移至\(status.title)", "Move to \(status.title)")) }
            }
            .disabled(model.isBusy)
        }
        Divider()
        Button(presentation == .overview ? L10n.tr("在当前列表中上移", "Move up in this list") : L10n.tr("在当前状态中上移", "Move up in this status")) { reorder(down: false) }
            .disabled(model.isBusy || position == 0 || position == nil)
        Button(presentation == .overview ? L10n.tr("在当前列表中下移", "Move down in this list") : L10n.tr("在当前状态中下移", "Move down in this status")) { reorder(down: true) }
            .disabled(model.isBusy || position == ordered.count - 1 || position == nil)
        Divider()
        Button(model.progress(for: module).starred ? L10n.tr("取消关注", "Unstar") : L10n.tr("关注分区", "Star section")) { model.toggleStar(module) }
            .disabled(model.isBusy)
    }
    private var ordered: [ModuleRecord] { presentation == .overview ? model.modules : model.orderedModules(status: model.status(for: module)) }
    private var position: Int? { ordered.firstIndex { $0.id == module.id } }
    private func reorder(down: Bool) {
        guard let position else { return }
        let list = ordered
        if down {
            guard position < list.count - 1 else { return }
            let next = position + 2 < list.count ? list[position + 2].id : nil
            move(beforeID: next)
        } else {
            guard position > 0 else { return }
            move(beforeID: list[position - 1].id)
        }
    }
    private func move(beforeID: String?) {
        if presentation == .overview { model.reorderModules(ids: [module.id], beforeID: beforeID) }
        else { model.moveModule(id: module.id, to: model.status(for: module), beforeID: beforeID) }
    }
}

struct SectionThumbnail: View {
    @EnvironmentObject var model: AppModel
    let fileKey: String
    let nodeID: String
    let name: String
    let height: CGFloat
    @State private var previewConsumerID = UUID()

    private var key: String { model.previewKey(fileKey: fileKey, nodeID: nodeID, purpose: .thumbnail) }
    var body: some View {
        ZStack {
            FigmanStyle.previewBackground
            if let image = model.previewImageFor(fileKey: fileKey, nodeID: nodeID, purpose: .thumbnail) {
                Image(nsImage: image).resizable().scaledToFit().padding(8)
            } else if model.previewLoading.contains(key) {
                VStack(spacing: 10) { ProgressView().controlSize(.small); Text(L10n.tr("加载预览…", "Loading preview…")).font(FigmanStyle.detailFont).foregroundStyle(.secondary) }
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "rectangle.3.group").font(.system(size: 30, weight: .ultraLight))
                    Text(model.hasCredential ? L10n.tr("暂无预览", "No preview") : L10n.tr("连接 Figma 后加载预览", "Connect Figma to load previews"))
                        .font(FigmanStyle.detailFont)
                }
                .foregroundStyle(.secondary)
            }
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .clipped()
        .accessibilityLabel(L10n.tr("\(name) 的设计缩略图", "Design thumbnail for \(name)"))
        .task(id: model.previewRequestID(fileKey: fileKey, nodeID: nodeID, purpose: .thumbnail)) {
            model.retainPreview(fileKey: fileKey, nodeID: nodeID, purpose: .thumbnail, consumerID: previewConsumerID)
            await model.ensurePreview(fileKey: fileKey, nodeID: nodeID, purpose: .thumbnail)
        }
        .onDisappear { model.releasePreview(consumerID: previewConsumerID) }
    }
}

struct PlatformTagChips: View {
    @EnvironmentObject var model: AppModel
    let module: ModuleRecord
    let editable: Bool
    var singleLine = false
    var body: some View {
        let tags = model.platformTags(for: module)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 5) {
                ForEach(tags, id: \.self) { tag in tagChip(tag) }
                if tags.isEmpty { Text(L10n.tr("未标记平台", "No platform tag")).font(FigmanStyle.detailFont).foregroundStyle(.secondary) }
                if editable { tagMenu }
            }.fixedSize(horizontal: singleLine, vertical: false)
            HStack {
                Text(tags.map(platformTitle).joined(separator: " · "))
                    .font(FigmanStyle.detailFont).foregroundStyle(.secondary).lineLimit(singleLine ? 1 : 2)
                if editable { tagMenu }
            }
        }
        .frame(height: singleLine ? 24 : nil, alignment: .leading)
        .help(tags.isEmpty ? L10n.tr("未标记平台", "No platform tag") : tags.map(platformTitle).joined(separator: " · "))
    }
    private func tagChip(_ tag: String) -> some View {
        Text(platformTitle(tag)).font(FigmanStyle.detailFont.weight(.medium)).foregroundStyle(.secondary)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(Color.secondary.opacity(0.07), in: Capsule())
    }
    private var tagMenu: some View {
        Menu {
            ForEach(sectionPlatformTags, id: \.id) { option in
                Toggle(option.title, isOn: Binding(
                    get: { model.platformTags(for: module).contains(option.id) },
                    set: { _ in model.togglePlatformTag(option.id, for: module) }
                ))
            }
        } label: { Label(L10n.tr("平台标签", "Platforms"), systemImage: "plus") }
        .menuStyle(.borderlessButton).fixedSize().font(FigmanStyle.detailFont)
        .disabled(model.isBusy)
    }
}

struct SectionStatusBadge: View {
    let status: WorkStatus
    var filled = false
    var body: some View {
        Label(status.title, systemImage: sectionStatusIcon(status))
            .font(FigmanStyle.detailFont.weight(.medium))
            .foregroundStyle(sectionStatusColor(status))
            .padding(.horizontal, filled ? 8 : 0)
            .padding(.vertical, filled ? 5 : 0)
            .background {
                if filled { Capsule().fill(.regularMaterial) }
            }
    }
}

enum SectionDetailBackNavigation {
    static func perform(route: inout [ModuleRecord], close: () -> Void) {
        if route.count > 1 { route.removeLast() }
        else { close() }
    }
}

struct SectionDetailSheet: View {
    @Environment(\.openWindow) private var openWindow
    @State private var organizationSession: AIOrganizationSession?
    @State private var editingInfo: SectionInfoEditRequest?
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var watch: WatchController
    @Environment(\.dismiss) private var dismiss
    @State private var projectID: String
    @State private var route: [ModuleRecord]
    @State private var selectedTabs: [String: Int] = [:]
    @State private var notesEditing = false
    @State private var inspectedNode: SourceNode?
    @State private var otherExpanded = false
    @State private var shownOther = 60
    @State private var screenQuery = ""
    @State private var screenType: ScreenTypeFilter = .all
    @State private var screenVisibility: SourceVisibilityFilter = .all
    @State private var screenPreview: PreviewAvailabilityFilter = .all
    @State private var screenSort: ScreenSort = .visual
    @State private var annotationQuery = ""
    @State private var prdPresented = false
    @State private var editingAIInstructions = false
    @State private var codexPresented = false
    @FocusState private var closeFocused: Bool

    init(module: ModuleRecord, projectID: String) {
        _projectID = State(initialValue: projectID)
        _route = State(initialValue: [module])
    }
    private var module: ModuleRecord { model.allModules.first(where: { $0.id == route.last!.id }) ?? route.last! }
    private var group: SectionGroup? { model.sectionGroup(for: module) }
    // Choose from actual navigable content until the user explicitly chooses a tab.
    // Keep that choice per section so preview/metadata updates and nested navigation
    // do not send the user back to a different tab.
    private var tab: Int {
        selectedTabs[module.id] ?? (group?.screens.isEmpty == false || !model.childSections(for: module).isEmpty ? 0 : 1)
    }
    private var tabSelection: Binding<Int> {
        Binding(get: { tab }, set: { selectedTabs[module.id] = $0 })
    }

    private var visibleScreens: [SourceNode] {
        let items = group?.screens ?? []
        let availablePreviewIDs = screenPreview == .all ? Set<String>() :
            Set(items.filter { model.previewAvailable(fileKey: module.fileKey, nodeID: $0.id) }.map(\.id))
        let hiddenIDs = screenVisibility == .all ? Set<String>() :
            Set(items.filter { model.isSourceHidden(fileKey: module.fileKey, nodeID: $0.id) }.map(\.id))
        return SourceBrowser.screens(items, query: screenQuery, type: screenType, visibility: screenVisibility,
            preview: screenPreview, availablePreviewIDs: availablePreviewIDs, hiddenIDs: hiddenIDs,
            sort: screenSort)
    }
    private var hasScreenFilters: Bool {
        !screenQuery.isEmpty || screenType != .all || screenVisibility != .all || screenPreview != .all || screenSort != .visual
    }
    private var visibleAnnotations: [SourceNode] {
        let query = annotationQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return VisualOrder.sorted(group?.annotations ?? []).filter {
            query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) ||
                model.designDescription(fileKey: module.fileKey, nodeID: $0.id).localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
            Divider()
            HStack(alignment: .center, spacing: 18) {
                Picker(L10n.tr("分区内容", "Section content"), selection: tabSelection) {
                    Text(L10n.tr("子页面 \(group?.screens.count ?? 0)", "Screens \(group?.screens.count ?? 0)")).tag(0)
                    Text(L10n.tr("分区全图", "Full section")).tag(1)
                    Text(L10n.tr("说明与其他内容", "Notes & more")).tag(2)
                    Text(L10n.tr("开发记录", "Work log")).tag(3)
                }
                .pickerStyle(.segmented).frame(maxWidth: 570)
                Spacer(minLength: 0)
                if model.platformProgress(for: module).needsReview {
                    Button { tabSelection.wrappedValue = 3 } label: {
                        Label(L10n.tr("设计已更新 · 去复核", "Design updated · Review now"), systemImage: "arrow.triangle.branch")
                            .font(FigmanStyle.detailFont.weight(.semibold)).foregroundStyle(.orange)
                    }.buttonStyle(.bordered).disabled(model.isBusy)
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 14)
            .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
            Group {
                switch tab {
                case 1: fullSectionPreview
                case 2: annotationContent
                case 3: progressContent
                default: screenGallery
                }
            }
            .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            // Full-section preview owns horizontal panning. Header, tabs and
            // footer are not browsing viewports, even when native scrollers hide.
            .browseBackGesture(enabled: canBrowseBack && tab != 1, supportsDetailSheet: true, navigate: navigateBack)
            Divider()
            if let exportURL = model.lastAIExportURL, model.lastAIExportModuleID == module.id {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tr("最近一次 AI 资料已生成", "Latest AI package is ready"))
                            .font(FigmanStyle.bodyFont.weight(.medium))
                        Text(exportURL.path).font(FigmanStyle.detailFont.monospaced()).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(exportURL.path)
                    }
                    }
                    HStack(spacing: 12) {
                    Button(L10n.tr("复制文件夹", "Copy folder"), action: model.copyAIExportFolder)
                    Button(L10n.tr("编辑 AI 说明", "Edit instructions")) { editingAIInstructions = true }
                    Button(L10n.tr("复制 AI 说明", "Copy instructions"), action: model.copyAIExportPrompt)
                    Button(L10n.tr("查看导出", "Show export"), action: model.showAIExportInFinder)
                    Button(L10n.tr("交给 Codex", "Send to Codex")) { codexPresented = true }
                        .buttonStyle(FigmanPrimaryButtonStyle())
                    }
                }
                .padding(.horizontal, 24).padding(.vertical, 12)
                .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
                .background(FigmanStyle.lime.opacity(0.10))
                Divider()
            }
            HStack {
                Text("\(module.pageName) · \(module.nodeID)").font(FigmanStyle.detailFont.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                Spacer()
                if model.state.snapshots[module.fileKey]?.isComplete == false {
                    Label(L10n.tr("离线元数据 · 实例内部可能未展开", "Offline metadata · Instances may be incomplete"), systemImage: "externaldrive")
                        .font(FigmanStyle.detailFont).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 11)
            .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
        }
        .figmanSheetFrame(width: 1120, preferredHeight: 790)
        .background(Color(nsColor: .windowBackgroundColor))
        // Keep browsing readonly on presentation, while leaving search in the
        // normal click/Tab focus chain. Never resign another window's responder.
        .task {
            await Task.yield()
            if !notesEditing && !Task.isCancelled { closeFocused = true }
        }
        .sheet(item: $inspectedNode) { node in
            NodeImageSheet(fileKey: module.fileKey, node: node)
        }
        .sheet(item: $organizationSession) { session in AIOrganizationReviewHost(session: session) }
        .sheet(item: $editingInfo) { request in SectionInfoEditor(request: request) }
        .sheet(isPresented: $editingAIInstructions) { AIInstructionsEditor(editingDefaults: false) }
        .sheet(isPresented: $codexPresented) {
            if let export = model.lastAIExportURL {
                CodexExecutionSheet(projectDirectory: model.projectDirectory, exportDirectory: export,
                    onAuthorize: { await model.authorizeCodexHandoff() })
            }
        }
        .sheet(isPresented: $prdPresented) {
            PRDManagementView(projectDirectory: model.projectDirectory, sectionID: module.id,
                sectionName: module.name, automaticPDF: model.preferences.automaticPRDPDF, isBusy: model.isBusy) { item in
                model.generatePRDPDF(item, project: model.projectDirectory)
            }
        }
        .onChange(of: module.id) { _, _ in
            resetScreenFilters(); annotationQuery = ""; otherExpanded = false
            closeFocused = true
        }
    }

    private var canBrowseBack: Bool {
        !model.isBusy && !model.authorizingFeature && projectID == model.selectedProjectID &&
        inspectedNode == nil && organizationSession == nil && editingInfo == nil &&
        !editingAIInstructions && !codexPresented && !prdPresented &&
        !notesEditing
    }

    private func navigateBack() {
        guard canBrowseBack else { return }
        SectionDetailBackNavigation.perform(route: &route) { dismiss() }
        shownOther = 60
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 7) {
                Button(action: navigateBack) { Image(systemName: "chevron.left") }
                    .disabled(!canBrowseBack)
                    .help(L10n.tr("返回上一层", "Back one level"))
                    .accessibilityLabel(L10n.tr("返回上一层", "Back one level"))
                ForEach(Array(route.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { Image(systemName: "chevron.right").font(FigmanStyle.detailFont).foregroundStyle(.tertiary) }
                    Button(item.name) {
                        route = Array(route.prefix(index + 1)); shownOther = 60
                    }
                    .buttonStyle(.plain).foregroundStyle(index == route.count - 1 ? Color.primary : Color.secondary)
                    .lineLimit(1)
                }
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark").frame(width: 20, height: 20) }
                    .buttonStyle(.plain).help(L10n.tr("关闭分区详情", "Close section")).accessibilityLabel(L10n.tr("关闭分区详情", "Close section"))
                    .focusable().focused($closeFocused)
                    .keyboardShortcut(.cancelAction)
            }
            .font(FigmanStyle.detailFont)
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 9) {
                    Text(model.displayTitle(for: module)).font(.system(size: 26, weight: .semibold))
                        .lineLimit(model.exportPhase == nil ? 2 : 1).textSelection(.enabled).help(module.name)
                    if model.displayTitle(for: module) != module.name {
                        Text(L10n.tr("Figma 原标题：", "Figma source title: ") + module.name).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    PlatformTagChips(module: module, editable: true)
                }
                Spacer(minLength: 16)
                Menu {
                    Button(L10n.tr("整理这个分区…", "Organize this section…")) {
                        organizationSession = AIOrganizationSession(projectID: projectID, items: model.organizationItems(for: [module]), guidance: "")
                    }
                    Button(L10n.tr("打开 AI 聊天", "Open AI chat")) {
                        model.aiChatSection = model.organizationItems(for: [module]).first
                        openWindow(id: "ai-chat")
                    }
                } label: { Label("AI", systemImage: "sparkles") }.disabled(model.isBusy)
                Button { editingInfo = model.makeSectionInfoEditRequest(for: module) } label: { Label(L10n.tr("编辑", "Edit"), systemImage: "pencil") }.disabled(model.isBusy)
                Button(L10n.tr("关联 PRD", "Link PRD")) { prdPresented = true }.disabled(model.isBusy)
                Button { model.exportAIContext(for: module) } label: {
                    Label(model.authorizingFeature ? L10n.tr("正在验证…", "Checking access…") : model.exportPhase == nil ? L10n.tr("导出给 AI", "Export for AI") : (model.exportCancelling ? L10n.tr("正在取消…", "Cancelling…") : L10n.tr("导出中…", "Exporting…")), systemImage: "square.and.arrow.up")
                }
                .buttonStyle(FigmanPrimaryButtonStyle())
                .disabled(model.isBusy || model.exportPhase != nil || model.authorizingFeature)
                Menu {
                    WatchNodeActions(projectID: model.selectedProjectID, projectName: model.currentProjectName,
                        fileKey: module.fileKey, nodeID: module.nodeID, title: module.name, kind: .section)
                    Button(L10n.tr("隐藏此分区", "Hide this section")) { watch.hide(module, projectID: model.selectedProjectID); dismiss() }
                    Divider()
                    ForEach(sectionStatuses) { status in
                        Button(status.title) { model.setStatus(status, for: module) }
                    }
                } label: { SectionStatusBadge(status: model.status(for: module), filled: false) }
                    .disabled(model.isBusy)
                Button { model.openSource(module) } label: { Label("Figma", systemImage: "arrow.up.right.square") }
            }
            if model.authorizingFeature {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text(L10n.tr("正在确认导出权限…", "Checking export access…")).font(.callout) }
            } else if model.exportPhase != nil {
                ExportProgressCard()
            } else if model.isBusy {
                OperationBusyIndicator()
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, model.exportPhase == nil ? 24 : 14)
    }

    private var screenGallery: some View {
        let screens = visibleScreens
        return ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if !model.progress(for: module).materialSummary.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.tr("本地资料摘要", "Local material summary")).font(.headline)
                        Text(model.progress(for: module).materialSummary).font(.body).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.padding(16).background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                }
                let nested = model.childSections(for: module)
                if !nested.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(L10n.tr("子分区", "Subsections")).font(.headline)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 12)], spacing: 12) {
                            ForEach(nested) { child in
                                Button {
                                    route.append(child); shownOther = 60
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: "folder").font(.title3).foregroundStyle(Color.accentColor)
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(model.displayTitle(for: child)).font(FigmanStyle.bodyFont.weight(.medium)).lineLimit(2)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right").font(FigmanStyle.detailFont).foregroundStyle(.secondary)
                                    }
                                    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.13)))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                HStack {
                    Text(L10n.tr("子页面", "Screens")).font(.headline)
                    Text(L10n.tr("\(screens.count) / \(group?.screens.count ?? 0) 个结果", "\(screens.count) / \(group?.screens.count ?? 0) results")).font(FigmanStyle.detailFont).foregroundStyle(.secondary)
                    Spacer()
                    Label(L10n.tr("点击放大", "Click to enlarge"), systemImage: "arrow.up.left.and.arrow.down.right").font(FigmanStyle.detailFont).foregroundStyle(.secondary)
                }
                screenFilterBar
                if group?.screens.isEmpty != false {
                    ContentUnavailableView(L10n.tr("此层没有独立子页面", "No screens at this level"), systemImage: "rectangle.stack", description: Text(L10n.tr("可进入子分区，或在“说明与其他内容”中查看保留的零散来源。", "Open a subsection, or browse preserved sources in Notes & more.")))
                        .frame(minHeight: 180)
                } else if screens.isEmpty {
                    ContentUnavailableView(L10n.tr("没有匹配的子页面", "No matching screens"), systemImage: "line.3.horizontal.decrease.circle", description: Text(L10n.tr("可清除筛选，或切换类型、显示范围和预览条件。", "Clear filters or change the type, visibility or preview filter.")))
                        .frame(minHeight: 180)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 260, maximum: 390), spacing: 20)], alignment: .leading, spacing: 20) {
                        ForEach(screens) { screen in
                            Button { inspectedNode = screen } label: {
                                VStack(alignment: .leading, spacing: 0) {
                                    SectionThumbnail(fileKey: module.fileKey, nodeID: screen.id, name: screen.name, height: 360)
                                    VStack(alignment: .leading, spacing: 8) {
                                        Text(screen.name).font(.system(size: 15, weight: .medium)).lineLimit(2)
                                        HStack(spacing: 8) {
                                            Text(screen.type)
                                            if let width = SourceBrowser.dimension(screen, axis: "width"),
                                               let height = SourceBrowser.dimension(screen, axis: "height") {
                                                Text(String(format: "%.0f × %.0f", width, height)).monospacedDigit()
                                            }
                                            Spacer(minLength: 0)
                                            if model.isSourceHidden(fileKey: module.fileKey, nodeID: screen.id) {
                                                Image(systemName: "eye.slash").accessibilityLabel(L10n.tr("隐藏来源", "Hidden in source")).help(L10n.tr("隐藏来源", "Hidden in source"))
                                            }
                                        }.font(FigmanStyle.detailFont).foregroundStyle(.secondary)
                                    }.padding(13).frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.13)))
                            }
                            .buttonStyle(.plain)
                            .help("\(screen.name) · \(screen.id)")
                            .contextMenu {
                                WatchNodeActions(projectID: model.selectedProjectID, projectName: model.currentProjectName,
                                    fileKey: module.fileKey, nodeID: screen.id, title: screen.name, kind: .screen)
                            }
                        }
                    }
                }
            }
            .padding(24)
        }
    }

    private var fullSectionPreview: some View {
        SourceImageViewer(fileKey: module.fileKey, nodeID: module.nodeID, name: module.name)
            .id(module.id)
    }

    private var screenFilterBar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                TextField(L10n.tr("搜索子页面名称或节点标识", "Search screens or node IDs"), text: $screenQuery)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel(L10n.tr("搜索子页面名称或节点标识", "Search screens or node IDs"))
                Button(L10n.tr("清除筛选", "Clear filters"), action: resetScreenFilters).disabled(!hasScreenFilters)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 16)], alignment: .leading, spacing: 12) {
                Picker(L10n.tr("类型", "Type"), selection: $screenType) {
                    ForEach(ScreenTypeFilter.allCases) { Text($0.title).tag($0) }
                }.id("section.screenType.\(L10n.language.rawValue)")
                Picker(L10n.tr("显示范围", "Visibility"), selection: $screenVisibility) {
                    ForEach(SourceVisibilityFilter.allCases) { Text($0.title).tag($0) }
                }.id("section.screenVisibility.\(L10n.language.rawValue)")
                Picker(L10n.tr("预览", "Preview"), selection: $screenPreview) {
                    ForEach(PreviewAvailabilityFilter.allCases) { Text($0.title).tag($0) }
                }.id("section.screenPreview.\(L10n.language.rawValue)")
                Picker(L10n.tr("排序", "Sort"), selection: $screenSort) {
                    ForEach(ScreenSort.allCases) { Text($0.title).tag($0) }
                }.id("section.screenSort.\(L10n.language.rawValue)")
            }
            .pickerStyle(.menu).controlSize(.regular)
        }
        .padding(14)
        .background(Color.secondary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
    }

    private func resetScreenFilters() {
        screenQuery = ""; screenType = .all; screenVisibility = .all; screenPreview = .all; screenSort = .visual
    }

    private var annotationContent: some View {
        let annotations = visibleAnnotations
        return ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    Label(L10n.tr("设计说明", "Design notes"), systemImage: "text.bubble").font(.headline)
                    Text(L10n.tr("\(annotations.count) / \(group?.annotations.count ?? 0) 条结果", "\(annotations.count) / \(group?.annotations.count ?? 0) results")).font(FigmanStyle.detailFont).foregroundStyle(.secondary)
                }
                HStack {
                    TextField(L10n.tr("搜索说明名称或正文", "Search note titles or text"), text: $annotationQuery)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel(L10n.tr("搜索说明名称或正文", "Search note titles or text"))
                    Button(L10n.tr("清除搜索", "Clear search")) { annotationQuery = "" }.disabled(annotationQuery.isEmpty)
                }
                if group?.annotations.isEmpty != false {
                    Text(L10n.tr("没有识别到独立说明。完整来源仍保留在其他内容中。", "No separate notes found. Sources remain available under other content."))
                        .foregroundStyle(.secondary).font(FigmanStyle.bodyFont)
                } else if annotations.isEmpty {
                    Text(L10n.tr("没有匹配的说明，试试其他关键词。", "No matching notes. Try another search."))
                        .foregroundStyle(.secondary).font(FigmanStyle.bodyFont)
                }
                ForEach(annotations) { node in
                    let description = model.designDescription(fileKey: module.fileKey, nodeID: node.id)
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(node.name).font(FigmanStyle.bodyFont.weight(.semibold)).textSelection(.enabled)
                            Spacer()
                            Button(L10n.tr("查看说明原图", "View note image")) { inspectedNode = node }.font(FigmanStyle.detailFont)
                        }
                        if !description.isEmpty {
                            Text(description).font(FigmanStyle.bodyFont).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            Button(L10n.tr("复制正文", "Copy text")) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(description, forType: .string)
                            }.font(FigmanStyle.detailFont)
                        } else {
                            Text(L10n.tr("暂未读取到正文，可查看说明原图。", "Text is unavailable. View the original image."))
                                .font(FigmanStyle.detailFont).foregroundStyle(.secondary)
                        }
                        Text(node.id).font(FigmanStyle.detailFont.monospaced()).foregroundStyle(.secondary)
                    }
                    .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                }
                Divider()
                DisclosureGroup(isExpanded: $otherExpanded) {
                    let other = VisualOrder.sorted(group?.looseNodes ?? [])
                    VStack(alignment: .leading, spacing: 0) {
                        Text(L10n.tr("图形与零散内容，按来源层级保留。", "Graphics and other content retain their source hierarchy."))
                            .font(FigmanStyle.detailFont).foregroundStyle(.secondary).padding(.vertical, 12)
                        ForEach(Array(other.prefix(shownOther))) { node in
                            SourceTreeNode(fileKey: module.fileKey, node: node) { inspectedNode = $0 }
                            Divider()
                        }
                        if other.count > shownOther {
                            Button(L10n.tr("继续显示（剩余 \(other.count - shownOther)）", "Show more (\(other.count - shownOther) remaining)")) { shownOther += 100 }.padding(.top, 12)
                        }
                    }
                } label: {
                    Text(L10n.tr("其他来源 · \(group?.looseNodes.count ?? 0) 个入口", "Other sources · \(group?.looseNodes.count ?? 0) entries")).font(.headline)
                }
            }
            .padding(24)
        }
    }

    private var progressContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(L10n.tr("分区进度", "Section progress")).font(.headline)
                    Picker(L10n.tr("分区状态", "Status"), selection: Binding(get: { model.status(for: module) }, set: { model.setStatus($0, for: module) })) {
                        ForEach(sectionStatuses) { Text($0.title).tag($0) }
                    }.id("section.progress.\(module.id).\(L10n.language.rawValue)")
                    .pickerStyle(.segmented).disabled(model.isBusy)
                    Text(L10n.tr("进度按分区管理，平台作为标签。", "Track progress by section; use platforms as tags."))
                        .font(FigmanStyle.detailFont).foregroundStyle(.secondary)
                }
                if model.platformProgress(for: module).needsReview {
                    VStack(alignment: .leading, spacing: 12) {
                        Label(L10n.tr("设计已更新 · 待复核", "Design updated · Review needed"), systemImage: "arrow.triangle.branch").font(.headline)
                        Text(L10n.tr("原有进度与备注已保留。检查设计后再决定是否需要继续修改。", "Your progress and notes are preserved. Review the design before deciding whether more work is needed."))
                            .font(FigmanStyle.bodyFont).foregroundStyle(.secondary)
                        HStack {
                            Button(L10n.tr("需要修改", "Changes needed")) { model.acknowledge(module, needsWork: true) }
                            Button(L10n.tr("不影响当前实现", "No implementation changes")) { model.acknowledge(module, needsWork: false) }
                        }.disabled(model.isBusy)
                    }
                    .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text(L10n.tr("开发备注", "Development notes")).font(.headline)
                    SectionNotesEditor(session: model.notesEditingSession(for: module, projectID: projectID),
                                       currentNotes: model.notes(for: module), isBusy: model.isBusy,
                                       onEditingChange: { editing in notesEditing = editing; closeFocused = !editing }) { [editingModule = module, editingProjectID = projectID] text in
                        guard model.selectedProjectID == editingProjectID else { return false }
                        return model.setNotes(text, for: editingModule)
                    }.id(projectID + ":" + module.id)
                }
                VStack(alignment: .leading, spacing: 9) {
                    Text(L10n.tr("来源位置", "Source location")).font(.headline)
                    Text(module.path).font(FigmanStyle.bodyFont).foregroundStyle(.secondary).textSelection(.enabled)
                    Text(module.sourceURL.absoluteString).font(FigmanStyle.detailFont.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            .padding(24).frame(maxWidth: 800, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct SourceNodeRow: View {
    let fileKey: String
    let node: SourceNode
    let onPreview: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: sourceIcon(node.type)).foregroundStyle(.secondary).frame(width: 20)
            VStack(alignment: .leading, spacing: 4) {
                Text(node.name).font(FigmanStyle.bodyFont).lineLimit(2)
                Text("\(node.type) · \(node.id)\(node.isHidden ? L10n.tr(" · 隐藏来源", " · Hidden in source") : "")")
                    .font(FigmanStyle.detailFont.monospaced()).foregroundStyle(.secondary)
            }
            Spacer()
            Button(L10n.tr("查看", "View"), action: onPreview).font(FigmanStyle.detailFont)
            if let url = nodeURL(fileKey: fileKey, nodeID: node.id) {
                Link(destination: url) { Image(systemName: "arrow.up.right.square") }
                    .help(L10n.tr("在 Figma 中打开 \(node.name)", "Open \(node.name) in Figma"))
            }
        }.padding(.vertical, 10)
    }
}

struct SourceTreeNode: View {
    @EnvironmentObject var model: AppModel
    let fileKey: String
    let node: SourceNode
    let onInspect: (SourceNode) -> Void
    @State private var expanded = false
    @State private var limit = 50
    var body: some View {
        if node.children.isEmpty {
            SourceNodeRow(fileKey: fileKey, node: node) { onInspect(node) }
        } else {
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(node.children.prefix(limit)), id: \.self) { childID in
                        if let child = model.sourceNode(fileKey: fileKey, nodeID: childID) {
                            SourceTreeNode(fileKey: fileKey, node: child, onInspect: onInspect)
                        } else {
                            Text(L10n.tr("未返回的子节点：\(childID)", "Child node not returned: \(childID)")).font(FigmanStyle.detailFont).foregroundStyle(.secondary)
                        }
                    }
                    if node.children.count > limit {
                        Button(L10n.tr("继续展开本层（剩余 \(node.children.count - limit)）", "Show more children (\(node.children.count - limit) remaining)")) { limit += 50 }
                            .font(FigmanStyle.detailFont).padding(.vertical, 8)
                    }
                }
                .padding(.leading, 12)
            } label: {
                SourceNodeRow(fileKey: fileKey, node: node) { onInspect(node) }
            }
        }
    }
}

struct NodeImageSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let fileKey: String
    let node: SourceNode
    @State private var tab = 0
    @State private var descendants: [SourceNode] = []
    private var activeNode: SourceNode { descendants.last ?? node }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if !descendants.isEmpty {
                    Button { descendants.removeLast(); tab = 1 } label: { Image(systemName: "chevron.left") }
                        .help(L10n.tr("返回上一级来源", "Back to parent source")).accessibilityLabel(L10n.tr("返回上一级来源", "Back to parent source"))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(activeNode.name).font(.headline).lineLimit(2).help(activeNode.name)
                    Text("\(activeNode.type) · \(activeNode.id)").font(FigmanStyle.detailFont.monospaced()).foregroundStyle(.secondary)
                }
                Spacer()
                if let url = nodeURL(fileKey: fileKey, nodeID: activeNode.id) { Link(L10n.tr("在 Figma 中打开 ↗", "Open in Figma ↗"), destination: url) }
                Button(L10n.tr("关闭", "Close")) { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(20)
                .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
            Divider()
            Picker(L10n.tr("子页面内容", "Screen content"), selection: $tab) {
                Text(L10n.tr("设计图", "Design")).tag(0)
                Text(L10n.tr("规格与文本", "Specs & text")).tag(1)
            }.pickerStyle(.segmented).frame(width: 250).padding(12)
                .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
            if model.exportPhase != nil {
                ExportProgressCard()
                    .padding(.horizontal, 20).padding(.bottom, 12)
                    .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
            } else if model.isBusy {
                OperationBusyIndicator()
                    .padding(.horizontal, 20).padding(.bottom, 12)
                    .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
            }
            Group {
                if tab == 0 {
                    SourceImageViewer(fileKey: fileKey, nodeID: activeNode.id, name: activeNode.name).id(activeNode.id)
                } else {
                    SourcePropertiesView(fileKey: fileKey, node: activeNode) { child in
                        if child.id != activeNode.id { descendants.append(child) }
                        tab = 0
                    }.id(activeNode.id)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        }.figmanSheetFrame(width: 1060, preferredHeight: 760)
    }
}

struct SourcePropertiesView: View {
    @EnvironmentObject var model: AppModel
    let fileKey: String
    let node: SourceNode
    let onInspect: (SourceNode) -> Void
    @State private var childLimit = 50
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(spacing: 32) {
                    specification(L10n.tr("类型", "Type"), node.type)
                    specification(L10n.tr("宽", "Width"), metric("width"))
                    specification(L10n.tr("高", "Height"), metric("height"))
                    specification("X", metric("x"))
                    specification("Y", metric("y"))
                }
                VStack(alignment: .leading, spacing: 10) {
                    let text = model.designDescription(fileKey: fileKey, nodeID: node.id)
                    HStack {
                        Text(L10n.tr("设计文本", "Design text")).font(.headline)
                        Spacer()
                        if !text.isEmpty {
                            Button(L10n.tr("复制正文", "Copy text")) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(text, forType: .string)
                            }
                        }
                    }
                    if !text.isEmpty {
                        Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text(L10n.tr("此节点的元数据未返回设计正文。可能是容器、图形或未展开的实例；不根据节点名称补写正文。", "No design text was returned for this node. It may be a container, graphic or unexpanded instance. Node names are not used to invent text."))
                            .font(FigmanStyle.bodyFont).foregroundStyle(.secondary)
                    }
                }
                Divider()
                if !node.children.isEmpty {
                    DisclosureGroup(L10n.tr("完整来源结构 · \(node.children.count) 个直属节点", "Source structure · \(node.children.count) direct children")) {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(node.children.prefix(childLimit)), id: \.self) { id in
                                if let child = model.sourceNode(fileKey: fileKey, nodeID: id) {
                                    SourceTreeNode(fileKey: fileKey, node: child, onInspect: onInspect)
                                }
                            }
                            if node.children.count > childLimit {
                                Button(L10n.tr("继续显示本层（剩余 \(node.children.count - childLimit)）", "Show more (\(node.children.count - childLimit) remaining)")) { childLimit += 50 }.padding(.vertical, 8)
                            }
                        }.padding(.top, 12)
                    }
                }
                VStack(alignment: .leading, spacing: 14) {
                    Text(L10n.tr("已读取的设计字段", "Retrieved design fields")).font(.headline)
                    Text(L10n.tr("保留实际返回的字段；没有返回的样式、文本与交互不视为已验证。", "Only returned fields are shown. Missing styles, text and interactions are unverified."))
                        .font(FigmanStyle.detailFont).foregroundStyle(.secondary)
                    ForEach(node.properties.keys.sorted(), id: \.self) { key in
                        DisclosureGroup {
                            VStack(alignment: .leading, spacing: 9) {
                                Text(String((node.properties[key] ?? "").prefix(6000)))
                                    .font(FigmanStyle.detailFont.monospaced()).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Button(L10n.tr("复制完整字段", "Copy all fields")) {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(node.properties[key] ?? "", forType: .string)
                                }.font(FigmanStyle.detailFont)
                            }.padding(.vertical, 10)
                        } label: { Text(key).font(FigmanStyle.bodyFont.monospaced()) }
                    }
                }
            }
            .padding(26).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private func specification(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(FigmanStyle.detailFont).foregroundStyle(.secondary)
            Text(value).font(FigmanStyle.bodyFont.monospaced()).textSelection(.enabled)
        }
    }
    private func metric(_ name: String) -> String {
        if let value = node.properties[name] { return value }
        if let raw = node.properties["absoluteBoundingBox"], let data = raw.data(using: .utf8),
           let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let value = object[name] {
            return String(describing: value)
        }
        return L10n.tr("未返回", "Not returned")
    }
}

struct SourceImageViewer: View {
    @EnvironmentObject var model: AppModel
    let fileKey: String
    let nodeID: String
    let name: String
    private enum ScaleMode: Equatable { case automatic, width, full, actual, custom }
    @State private var scaleMode: ScaleMode = .automatic
    @State private var zoom: CGFloat = 1
    @State private var previewConsumerID = UUID()
    @State private var connectionPresented = false
    @State private var viewportSize = CGSize(width: 800, height: 600)
    @GestureState private var magnification: CGFloat = 1
    private var key: String { model.previewKey(fileKey: fileKey, nodeID: nodeID, purpose: .detail) }
    private var isSection: Bool { model.sourceNode(fileKey: fileKey, nodeID: nodeID)?.type.uppercased() == "SECTION" }
    private var effectiveMode: ScaleMode {
        guard scaleMode == .automatic else { return scaleMode }
        // A portrait screenshot should be readable immediately, rather than compressed
        // into a thin strip. Wide sections still open as an overview for navigation.
        if !isSection || (image.map { $0.size.height > $0.size.width } ?? false) { return .width }
        return .full
    }
    private var originalDesignWidth: CGFloat? {
        guard let node = model.sourceNode(fileKey: fileKey, nodeID: nodeID) else { return nil }
        if let raw = node.properties["width"], let value = numericValue(raw), value > 0 { return CGFloat(value) }
        if let raw = node.properties["absoluteBoundingBox"], let data = raw.data(using: .utf8),
           let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let value = object["width"] as? NSNumber, value.doubleValue > 0 {
            return CGFloat(value.doubleValue)
        }
        return nil
    }

    private var isLoading: Bool { model.previewLoading.contains(key) }
    private var image: NSImage? { model.previewImageFor(fileKey: fileKey, nodeID: nodeID, purpose: .detail) }
    private var needsHD: Bool { model.previewNeedsHigherResolution(fileKey: fileKey, nodeID: nodeID) }

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { zoomControls; Spacer(minLength: 12); imageActions }
                VStack(alignment: .leading, spacing: 10) {
                    zoomControls
                    HStack { Spacer(minLength: 0); imageActions }
                }
            }
            .controlSize(.small).padding(.horizontal, 20).padding(.vertical, 12)
            Divider()
            GeometryReader { geometry in
                let viewport = geometry.size
                let naturalSize = image.map(baseSize) ?? CGSize(width: 1, height: 1)
                let baseScale = resolvedScale(naturalSize: naturalSize, viewport: viewport)
                let displayScale = clampedScale(baseScale * magnification)
                Group {
                    if let image, image.size.width > 0, image.size.height > 0 {
                        ScrollView([.horizontal, .vertical]) {
                            Image(nsImage: image).resizable()
                                .frame(width: naturalSize.width * displayScale, height: naturalSize.height * displayScale)
                                .padding(20)
                                .frame(minWidth: viewport.width, minHeight: viewport.height, alignment: .top)
                                .accessibilityLabel(L10n.tr("\(name) 的设计图，\(modeTitle)，\(percentLabel(displayScale))", "Design for \(name), \(modeTitle), \(percentLabel(displayScale))"))
                        }
                        .gesture(MagnificationGesture().updating($magnification) { value, state, _ in state = value }
                            .onEnded { value in setCustomScale(baseScale * value) })
                    } else if isLoading {
                        VStack(spacing: 12) {
                            ProgressView()
                            Text(L10n.tr("正在读取设计预览…", "Loading design preview…")).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ContentUnavailableView(L10n.tr("暂未加载设计图", "Design image not loaded"), systemImage: "photo.on.rectangle",
                            description: Text(model.hasCredential
                                ? L10n.tr("点击「重新加载」获取图片，详细状态见下方。", "Click Reload to fetch the image. See the status below for details.")
                                : L10n.tr("点击「连接 Figma」授权。已有缓存仍可离线查看。", "Connect Figma to authorize access. Existing cached previews remain available offline.")))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .underPageBackgroundColor))
                .onAppear { viewportSize = viewport }
                .onChange(of: viewport) { _, value in viewportSize = value }
            }
            previewStatus
        }
        .task(id: model.previewRequestID(fileKey: fileKey, nodeID: nodeID, purpose: .detail)) {
            model.retainPreview(fileKey: fileKey, nodeID: nodeID, purpose: .detail, consumerID: previewConsumerID)
            await model.ensurePreview(fileKey: fileKey, nodeID: nodeID, purpose: .detail)
        }
        .onDisappear { model.releasePreview(consumerID: previewConsumerID) }
        .sheet(isPresented: $connectionPresented) { ConnectionSheet().environmentObject(model) }
    }

    private var zoomControls: some View {
        let naturalSize = image.map(baseSize) ?? CGSize(width: 1, height: 1)
        let baseScale = resolvedScale(naturalSize: naturalSize, viewport: viewportSize)
        return HStack(spacing: 9) {
            Button(L10n.tr("适应宽度", "Fit width")) { scaleMode = .width }
                .help(L10n.tr("按窗口宽度查看，可上下滚动", "Fit to the window width; scroll vertically"))
            Button(L10n.tr("适应全图", "Fit image")) { scaleMode = .full }
                .help(L10n.tr("把整张图完整放入窗口", "Fit the entire image in the window"))
            Button(originalDesignWidth == nil ? L10n.tr("原图100%", "Image 100%") : L10n.tr("设计100%", "Design 100%")) { zoom = 1; scaleMode = .actual }
                .help(L10n.tr("按来源原始尺寸显示；清晰度取决于当前图片的像素尺寸", "Display at the source size; sharpness depends on the current image resolution"))
            Divider().frame(height: 17)
            Button { setCustomScale(baseScale / 1.25) } label: { Image(systemName: "minus.magnifyingglass") }
                .help(L10n.tr("缩小", "Zoom out")).accessibilityLabel(L10n.tr("缩小", "Zoom out"))
            Slider(value: Binding(
                get: { log2(Double(clampedScale(baseScale))) },
                set: { setCustomScale(CGFloat(pow(2, $0))) }
            ), in: log2(0.001)...log2(8.0))
                .frame(width: 104).accessibilityLabel(L10n.tr("按原始尺寸缩放", "Zoom relative to original size"))
            Button { setCustomScale(baseScale * 1.25) } label: { Image(systemName: "plus.magnifyingglass") }
                .help(L10n.tr("放大", "Zoom in")).accessibilityLabel(L10n.tr("放大", "Zoom in"))
            Text(percentLabel(clampedScale(baseScale * magnification)))
                .font(FigmanStyle.detailFont.monospacedDigit()).frame(width: 53)
        }.fixedSize(horizontal: true, vertical: false)
    }

    private var imageActions: some View {
        HStack(spacing: 10) {
            Button(model.exportPhase == nil ? L10n.tr("导出 PNG", "Export PNG") : (model.exportCancelling ? L10n.tr("正在取消…", "Cancelling…") : L10n.tr("导出中…", "Exporting…"))) {
                model.exportScreenshot(fileKey: fileKey, nodeID: nodeID)
            }.disabled(model.isBusy || model.exportPhase != nil)
            if !model.hasCredential {
                Button { connectionPresented = true } label: {
                    Label(L10n.tr("连接 Figma", "Connect Figma"), systemImage: "person.crop.circle.badge.checkmark")
                }
            }
            Button {
                Task { await model.ensurePreview(fileKey: fileKey, nodeID: nodeID, force: true, purpose: .detail) }
            } label: {
                if isLoading {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(L10n.tr("加载中…", "Loading…"))
                    }
                } else {
                    Label(L10n.tr("重新加载", "Reload"), systemImage: "arrow.clockwise")
                }
            }
            .disabled(isLoading)
            .help(L10n.tr("重新向 Figma 请求图片，保留当前图片直至成功；需要已连接 Figma", "Fetch the image again from Figma and retain the current image until it succeeds; requires a Figma connection"))
        }.fixedSize(horizontal: true, vertical: false)
    }

    private var previewStatus: some View {
        let naturalSize = image.map(baseSize) ?? CGSize(width: 1, height: 1)
        let displayScale = clampedScale(resolvedScale(naturalSize: naturalSize, viewport: viewportSize) * magnification)
        return VStack(alignment: .leading, spacing: 6) {
            if isLoading || model.previewMessages[key] != nil {
                HStack(alignment: .top, spacing: 8) {
                    if isLoading { ProgressView().controlSize(.small) }
                    else { Image(systemName: needsHD ? "arrow.down.circle" : "info.circle").foregroundStyle(.secondary) }
                    Text(isLoading ? L10n.tr("正在获取高清预览…当前图片仍可浏览。", "Fetching the detailed preview… You can keep viewing the current image.") : (model.previewMessages[key] ?? ""))
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.foregroundStyle(.primary)
            }
            if isSection && effectiveMode == .full {
                Text(L10n.tr("全图用于定位；阅读文字请选「适应宽度」或放大查看局部。", "Use the overview to navigate. Choose Fit width or zoom into an area to read text."))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                Text(modeTitle)
                if let image {
                    Text("\(Int(image.size.width)) × \(Int(image.size.height)) px").monospacedDigit()
                    if naturalSize.height * displayScale > viewportSize.height - 40 {
                        Label(L10n.tr("向下滚动查看完整长图", "Scroll down for the full image"), systemImage: "arrow.down")
                    }
                }
                Spacer(minLength: 0)
            }.foregroundStyle(.secondary)
        }
        .font(FigmanStyle.detailFont)
        .padding(.horizontal, 20).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial)
    }

    private var modeTitle: String {
        switch effectiveMode {
        case .width: return L10n.tr("适应宽度", "Fit width")
        case .full: return L10n.tr("适应全图", "Fit image")
        case .actual: return originalDesignWidth == nil ? L10n.tr("原图100%", "Image 100%") : L10n.tr("设计100%", "Design 100%")
        case .custom: return L10n.tr("自定义缩放", "Custom zoom")
        case .automatic: return L10n.tr("自动", "Auto")
        }
    }
    private func baseSize(_ image: NSImage) -> CGSize {
        let pixelWidth = image.representations.map(\.pixelsWide).filter { $0 > 0 }.max().map { CGFloat($0) } ?? image.size.width
        let width = originalDesignWidth ?? pixelWidth
        return CGSize(width: max(1, width), height: max(1, width * image.size.height / max(1, image.size.width)))
    }
    private func resolvedScale(naturalSize: CGSize, viewport: CGSize) -> CGFloat {
        let availableWidth = max(1, viewport.width - 40)
        let availableHeight = max(1, viewport.height - 40)
        switch effectiveMode {
        case .width:
            let readableWidth = isSection ? availableWidth : min(availableWidth, min(500, naturalSize.width))
            return clampedScale(readableWidth / naturalSize.width)
        case .full: return clampedScale(min(availableWidth / naturalSize.width, availableHeight / naturalSize.height))
        case .actual: return 1
        case .automatic, .custom: return clampedScale(zoom)
        }
    }
    private func clampedScale(_ value: CGFloat) -> CGFloat { min(8, max(0.001, value)) }
    private func setCustomScale(_ value: CGFloat) { zoom = clampedScale(value); scaleMode = .custom }
    private func percentLabel(_ scale: CGFloat) -> String {
        scale < 0.1 ? String(format: "%.1f%%", Double(scale * 100)) : "\(Int((scale * 100).rounded()))%"
    }
    private func numericValue(_ raw: String) -> Double? {
        if let value = Double(raw) { return value }
        guard let data = raw.data(using: .utf8), let decoded = try? JSONDecoder().decode(String.self, from: data) else { return nil }
        return Double(decoded)
    }
}

/// A compact, fixed sibling of the scrolling design content keeps cancellation visible.
struct ExportProgressCard: View {
    @EnvironmentObject var model: AppModel
    private var total: Int { max(0, model.exportTotal) }
    private var completed: Int { min(total, max(0, model.exportCompleted)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                ProgressView().controlSize(.small).accessibilityHidden(true)
                Text(model.exportCancelling ? L10n.tr("正在取消导出", "Cancelling export") : L10n.tr("正在导出", "Exporting"))
                    .font(FigmanStyle.bodyFont.weight(.semibold))
                Spacer(minLength: 8)
                Button(model.exportCancelling ? L10n.tr("正在取消…", "Cancelling…") : L10n.tr("取消导出", "Cancel export"), action: model.cancelExport)
                    .controlSize(.small).disabled(model.exportCancelling)
                    .accessibilityLabel(model.exportCancelling ? L10n.tr("正在取消导出", "Cancelling export") : L10n.tr("取消当前导出", "Cancel current export"))
            }
            Text(model.exportPhase ?? model.activityText)
                .font(FigmanStyle.bodyFont).lineLimit(2).help(model.exportPhase ?? model.activityText)
                .frame(maxWidth: .infinity, alignment: .leading)
            if total > 0 {
                ProgressView(value: Double(completed), total: Double(total))
                    .tint(Color.accentColor)
                    .accessibilityLabel(L10n.tr("导出项目进度", "Export progress"))
                    .accessibilityValue(L10n.tr("\(completed) / \(total) 项", "\(completed) / \(total) items"))
            }
            HStack {
                Text(total > 0 ? L10n.tr("已完成 \(completed) / \(total) 项", "Completed \(completed) / \(total) items") : L10n.tr("处理中", "Working"))
                    .font(FigmanStyle.detailFont.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                if let startedAt = model.exportStartedAt { ExportElapsedTime(startedAt: startedAt) }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: 134, alignment: .leading)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.accentColor.opacity(0.22)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.tr("导出进度", "Export progress"))
    }
}

struct ExportElapsedTime: View {
    let startedAt: Date
    var body: some View {
        TimelineView(.periodic(from: startedAt, by: 1)) { context in
            let seconds = max(0, Int(context.date.timeIntervalSince(startedAt)))
            Text(L10n.tr("已用时 \(seconds / 60) 分 \(seconds % 60) 秒", "Elapsed \(seconds / 60)m \(seconds % 60)s"))
                .font(FigmanStyle.detailFont.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}

private struct OperationBusyIndicator: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        HStack(spacing: 9) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Text(model.activityText).font(FigmanStyle.bodyFont).lineLimit(2).help(model.activityText)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct SectionNotesEditor: View {
    @ObservedObject var session: NotesEditingSession
    let currentNotes: String
    let isBusy: Bool
    let onEditingChange: (Bool) -> Void
    let onSave: (String) -> Bool
    @FocusState private var notesFocused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if session.editing {
                TextEditor(text: $session.draft).font(FigmanStyle.bodyFont).scrollContentBackground(.hidden)
                    .focused($notesFocused).task {
                        await Task.yield()
                        if session.editing && !Task.isCancelled { notesFocused = true }
                    }.padding(10).frame(minHeight: 155)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.18)))
                    .accessibilityLabel(L10n.tr("分区开发备注", "Section development notes")).disabled(isBusy)
                if session.saveFailed {
                    Text(L10n.tr("未能保存，或备注已有新修改。草稿已保留，请核对后重试。", "Could not save, or notes changed elsewhere. Your draft is retained; check and retry."))
                        .foregroundStyle(.red).font(FigmanStyle.detailFont)
                }
            } else {
                Text(currentNotes.isEmpty ? L10n.tr("暂无开发备注", "No development notes") : currentNotes)
                    .font(FigmanStyle.bodyFont).textSelection(.enabled)
                    .frame(maxWidth: .infinity, minHeight: 80, alignment: .topLeading).padding(10)
            }
            HStack {
                Text(session.isDirty ? L10n.tr("未保存的草稿保留到本次应用关闭", "Unsaved draft retained until app quits") : L10n.tr("备注已保存在本机", "Notes saved locally"))
                    .font(FigmanStyle.detailFont).foregroundStyle(.secondary)
                Spacer()
                if session.editing {
                    Button(L10n.tr("取消", "Cancel")) { session.cancel(); notesFocused = false }
                    Button(L10n.tr("保存备注", "Save notes")) {
                        if session.save(currentNotes: currentNotes, write: onSave) { notesFocused = false }
                    }.keyboardShortcut("s", modifiers: .command).disabled(isBusy)
                } else {
                    if session.isDirty { Button(L10n.tr("丢弃草稿", "Discard draft")) { session.discard() } }
                    Button(session.isDirty ? L10n.tr("继续编辑", "Resume editing") : L10n.tr("编辑备注", "Edit notes")) {
                        session.refresh(notes: currentNotes); session.begin()
                    }.disabled(isBusy)
                }
            }
        }
        .onChange(of: session.editing, initial: true) { _, editing in onEditingChange(editing) }
        .onDisappear { session.cancel(); onEditingChange(false) }
        .onChange(of: currentNotes) { _, notes in session.refresh(notes: notes) }
    }
}

func sectionStatusColor(_ status: WorkStatus) -> Color {
    switch status { case .notStarted: return .secondary; case .planned: return .purple; case .inProgress: return .blue; case .blocked: return .orange; case .done: return .green }
}
func sectionStatusIcon(_ status: WorkStatus) -> String {
    switch status { case .notStarted: return "circle.dashed"; case .planned: return "calendar.badge.clock"; case .inProgress: return "circle.lefthalf.filled"; case .blocked: return "pause.circle"; case .done: return "checkmark.circle.fill" }
}
func platformTitle(_ value: String) -> String { sectionPlatformTags.first { $0.id == value }?.title ?? value }
private enum SectionDragDiagnostics {
    private static let lock = NSLock()
    static func record(_ event: String, _ details: [String: String] = [:]) {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        let offlineQA = args.contains("--offline-test") || (Bundle.main.object(forInfoDictionaryKey: "FigmaWorkbenchOfflineTest") as? Bool == true)
        guard offlineQA else { return }
        let directory: URL
        if let index = args.firstIndex(of: "--workspace"), args.indices.contains(index + 1) {
            directory = URL(fileURLWithPath: args[index + 1], isDirectory: true)
        } else if let path = Bundle.main.object(forInfoDictionaryKey: "FigmaWorkbenchWorkspace") as? String {
            directory = URL(fileURLWithPath: path, isDirectory: true)
        } else { return }
        var row = details
        row["event"] = event
        row["time"] = String(Date().timeIntervalSince1970)
        guard var data = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]) else { return }
        data.append(0x0A)
        let url = directory.appendingPathComponent("drag-drop-diagnostics.log")
        lock.lock()
        defer { lock.unlock() }
        do {
            if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } catch { /* Diagnostics never affect a user's drag or store. */ }
        #endif
    }
}
func nodeURL(fileKey: String, nodeID: String) -> URL? {
    var components = URLComponents(string: "https://www.figma.com/design/\(fileKey)/")
    components?.queryItems = [URLQueryItem(name: "node-id", value: nodeID)]
    return components?.url
}
func sourceIcon(_ type: String) -> String {
    switch type.lowercased() { case "section": return "rectangle.3.group"; case "frame": return "rectangle"; case "instance", "component", "symbol": return "diamond"; case "text": return "text.alignleft"; default: return "square.dashed" }
}
private func sourceCharacters(_ node: SourceNode) -> String? {
    guard let raw = node.properties["characters"] ?? node.properties["text"] else { return nil }
    if let data = raw.data(using: .utf8), let decoded = try? JSONDecoder().decode(String.self, from: data) { return decoded }
    return raw
}
