import AppKit
import Combine
import CryptoKit
import Foundation
import FigmaWorkbenchCore
import UniformTypeIdentifiers

enum ModuleFilter: String, CaseIterable, Identifiable {
    case all, starred, needsReview, notStarted, inProgress, done, unclassified, hidden
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return L10n.tr("全部模块", "All sections")
        case .hidden: return L10n.tr("已隐藏", "Hidden")
        case .starred: return L10n.tr("已关注", "Starred")
        case .needsReview: return L10n.tr("待复核", "Needs review")
        case .notStarted: return L10n.tr("未开始", "Not started")
        case .inProgress: return L10n.tr("进行中", "In progress")
        case .done: return L10n.tr("已完成", "Completed")
        case .unclassified: return L10n.tr("未分类来源", "Unclassified sources")
        }
    }
}

enum PRDAssociationFilter: String, CaseIterable, Identifiable {
    case all, linked, unlinked, projectWide
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return L10n.tr("全部 PRD 关联", "All PRD links")
        case .linked: return L10n.tr("已关联 PRD", "PRD linked")
        case .unlinked: return L10n.tr("未关联 PRD", "No PRD linked")
        case .projectWide: return L10n.tr("有项目共用 PRD", "Has project-wide PRDs")
        }
    }
}

private struct LocalSettings: Codable, Sendable {
    var sourceLinks: [String] = []
    var automaticSync = false
    var requestSettings: FigmaRequestSettings?
    var boardLayout = BoardLayout()
    var sectionSort: String?
    var seenChangeIDs: Set<String> = []
    var pendingNotes: [String: String] = [:]
    var focusScopes: [String: FileFocusScope] = [:]
    var focusOutlines: [String: FileFocusOutline] = [:]
    var loadingGroups: [LoadingGroup] = []
    var activeLoadingGroupID: String?
    var remoteVersions: [String: String] = [:]
    var syncRecord: DesignSyncRecord?

    init() {}
    enum CodingKeys: String, CodingKey { case sourceLinks, automaticSync, requestSettings, boardLayout, sectionSort, seenChangeIDs, pendingNotes, focusScopes, focusOutlines, loadingGroups, activeLoadingGroupID, remoteVersions, syncRecord }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        sourceLinks = try values.decodeIfPresent([String].self, forKey: .sourceLinks) ?? []
        automaticSync = try values.decodeIfPresent(Bool.self, forKey: .automaticSync) ?? false
        requestSettings = try values.decodeIfPresent(FigmaRequestSettings.self, forKey: .requestSettings)
        boardLayout = try values.decodeIfPresent(BoardLayout.self, forKey: .boardLayout) ?? BoardLayout()
        sectionSort = try values.decodeIfPresent(String.self, forKey: .sectionSort)
        seenChangeIDs = try values.decodeIfPresent(Set<String>.self, forKey: .seenChangeIDs) ?? []
        pendingNotes = try values.decodeIfPresent([String: String].self, forKey: .pendingNotes) ?? [:]
        focusScopes = try values.decodeIfPresent([String: FileFocusScope].self, forKey: .focusScopes) ?? [:]
        focusOutlines = try values.decodeIfPresent([String: FileFocusOutline].self, forKey: .focusOutlines) ?? [:]
        loadingGroups = try values.decodeIfPresent([LoadingGroup].self, forKey: .loadingGroups) ?? []
        activeLoadingGroupID = try values.decodeIfPresent(String.self, forKey: .activeLoadingGroupID)
        remoteVersions = try values.decodeIfPresent([String: String].self, forKey: .remoteVersions) ?? [:]
        syncRecord = try values.decodeIfPresent(DesignSyncRecord.self, forKey: .syncRecord)
    }
}

struct LooseSourceGroup: Identifiable, Sendable {
    var id: String
    var fileKey: String
    var pageID: String
    var pageName: String
    var nodes: [SourceNode]
}

private struct ModuleCaches: Sendable {
    var allModules: [ModuleRecord] = []
    var unclassifiedModules: [ModuleRecord] = []
    var looseSourceGroups: [LooseSourceGroup] = []
    var moduleLookup: [String: ModuleRecord] = [:]
    var sectionLookup: [String: SectionGroup] = [:]
    var nodeLookup: [String: SourceNode] = [:]
    var sourceOrder: [String: Int] = [:]
    var visualOrder: [String: Int] = [:]
}

private struct LocalWriteContext: Sendable {
    let id: UUID
    let generation: UUID
    let projectID: String
    let directory: URL
}

private enum LocalImportPayload: Sendable {
    case backup(WorkspaceState)
    case snapshot(FileSnapshot)
}

/// Small query identity only. Large snapshots are invalidated by assignment,
/// never compared or hashed on the rendering path.
private struct SectionBrowseQuery: Equatable {
    let projectID: String
    let query: String
    let filter: ModuleFilter
    let platform: String?
    let status: WorkStatus?
    let prd: PRDAssociationFilter
    let visibility: SourceVisibilityFilter
    let userEdit: SectionUserEditFilter
    let sort: SectionSort
    let file: String?
    let page: String?
    let parent: String?
    let folder: String?
    let unfiled: Bool
    let changes: Bool
}

/// Counters measure cache work deterministically without recording project data.
struct DerivedDataCacheStatistics: Equatable {
    var folderOwnershipBuilds = 0
    var filteredModulesBuilds = 0
    var syncScopeBuilds = 0
    var syncCompletenessBuilds = 0
    var unreadChangeCountBuilds = 0
    var removedReviewChangesBuilds = 0
    var reviewPendingCountBuilds = 0
}

@MainActor
final class AppModel: ObservableObject {
    let aiOrganization = AIOrganizationController()
    @Published var organizationSession: AIOrganizationSession?
    @Published var sectionInfoEditor: SectionInfoEditRequest?
    @Published var aiChatSection: AIOrganizationItem?
    lazy var aiChat = AIChatController(send: { [weak self] request in
        guard let self else { throw AIOrganizationError.invalidInput }
        return try await self.aiOrganization.chat(request)
    })
    @Published private(set) var aiUndoAvailable = false
    private var lastAIChanges: (projectID: String, suggestions: [AIOrganizationSuggestion])?
    @Published private(set) var sectionBatchUndoAvailable = false
    @Published private(set) var folderBatchUndoAvailable = false
    private var lastFolderBatch: (projectID: String, undo: SectionFolderBatchUndo)?
    private var lastSectionBatch: (projectID: String, undo: SectionBatchUndo, previousSort: SectionSort, previousSortSetting: String?, changedSort: Bool)?
    private var suppressSectionSortPersistence = false
    @Published var state = WorkspaceState() { didSet { exportReviewRevision = UUID(); invalidateDerivedData(); invalidateChangeStatistics() } }
    private var exportReviewRevision = UUID()
    @Published var folderAIExportReview: FolderAIExportReview?
    @Published var selectedModuleID: String? { didSet { if oldValue != selectedModuleID { previewImage = nil; previewMessage = nil } } }
    @Published var selectedFileKey: String?
    @Published var selectedPageID: String?
    @Published var query = ""
    @Published var filter: ModuleFilter = .all
    @Published var platform: DevPlatform = .general
    @Published var platformFilter: String?
    @Published var statusFilter: WorkStatus?
    @Published var prdAssociationFilter: PRDAssociationFilter = .all
    @Published private(set) var prdAttachments: [PRDAttachment] = [] { didSet { invalidateBrowsingData() } }
    @Published var visibilityFilter: SourceVisibilityFilter = .all
    @Published var userEditFilter: SectionUserEditFilter = .all
    @Published var sectionSort: SectionSort = .visual {
        didSet {
            guard oldValue != sectionSort, !loadingSettings, !suppressSectionSortPersistence, !selectedProjectID.isEmpty else { return }
            let previous = settings.sectionSort
            settings.sectionSort = sectionSort.rawValue
            if !saveSettings() { settings.sectionSort = previous }
        }
    }
    @Published var selectedSectionParentID: String?
    @Published var showChanges = false
    @Published var isBusy = false {
        didSet { if oldValue && !isBusy { flushPendingNotes() } }
    }
    @Published var activityText = L10n.tr("准备工作台", "Preparing workspace")
    @Published private(set) var syncStartedAt: Date?
    @Published private(set) var activeSyncOperation: DesignSyncOperation?
    @Published private(set) var nextAutomaticSyncAt: Date?
    @Published private(set) var syncDetail = ""
    @Published private(set) var syncCancelling = false
    @Published private(set) var syncDownloadBytes: Int64?
    @Published private(set) var syncDownloadTotal: Int64?
    @Published private(set) var syncCompletedBatches = 0
    @Published private(set) var syncTotalBatches: Int?
    private var syncActiveNames: [String] = []
    private var syncProgressRevision = 0
    private var syncParsingID: UUID?
    private var syncParsePhase = 0
    private var syncProcessedNodes = 0
    @Published private(set) var exportPhase: String?
    @Published private(set) var exportCompleted = 0
    @Published private(set) var exportTotal = 0
    @Published private(set) var exportStartedAt: Date?
    @Published private(set) var exportCancelling = false
    private var exportTask: Task<Void, Never>?
    @Published var errorMessage: String?
    @Published var infoMessage: String?
    @Published var connectedUser: String?
    @Published var hasCredential = false
    @Published private(set) var credentialNeedsUnlock = false
    @Published private(set) var checkingSavedCredential = false
    @Published private(set) var webSignInBusy = false
    @Published private(set) var webSignInCommitting = false
    @Published private(set) var webSignInStatus = ""
    @Published var connectionPresented = false
    @Published var importPresented = false
    @Published var focusPresented = false
    @Published var focusOutlines: [FileFocusOutline] = []
    @Published var focusDraftScopes: [String: FileFocusScope] = [:]
    @Published var focusLoadingKeys: Set<String> = []
    @Published var loadingGroups: [LoadingGroup] = []
    @Published var activeLoadingGroupID: String?
    @Published var language: FigmanLanguage = L10n.language { didSet { L10n.language = language } }
    @Published var excludedModuleIDs: Set<String> = [] { didSet { invalidateBrowsingData() } }
    @Published var authorizingFeature = false
    var protectedActionAuthorizer: ((String) async -> Bool)?

    func authorizeCodexHandoff() async -> Bool {
        guard let protectedActionAuthorizer else { errorMessage = L10n.tr("服务尚未配置，请先打开账号与试用。", "Service is not configured. Open Account & trial first."); return false }
        return await protectedActionAuthorizer("codex_handoff")
    }
    @Published var pendingSyncCheckpoints: [SyncCheckpoint] = []
    @Published var focusIsNewImport = false
    private var focusSourceLink: String?
    private var focusExpectedOutlines: [String: FileFocusOutline] = [:]
    @Published var projects: [WorkspaceProject] = []
    @Published var selectedProjectID = "" {
        didSet { if oldValue != selectedProjectID { invalidateDerivedData(); invalidateChangeStatistics(); organizationSession = nil; sectionInfoEditor = nil; aiOrganization.cancel(); lastAIChanges = nil; aiUndoAvailable = false; aiChatSection = nil } }
    }
    @Published var projectManagementPresented = false
    @Published var settingsPresented = false
    @Published var projectPRDPresented = false
    @Published var sectionFolders: [SectionFolder] = [] { didSet { folderOwnershipCache = nil; invalidateBrowsingData() } }
    @Published var selectedFolderID: String?
    @Published var showsUnfiledSections = false
    @Published var folderSheet: SectionFolderSheetRequest?
    var selectedFolder: SectionFolder? { sectionFolders.first { $0.id == selectedFolderID } }
    var hasFolderScope: Bool { selectedFolderID != nil || showsUnfiledSections }

    @Published var preferences = AppPreferences()
    @Published var requestSettings = FigmaRequestSettings.recommended(seat: .unknown, plan: .unknown)
    @Published var requestDiagnostics: FigmaRequestDiagnostics?
    @Published var designAlertMessage: String?
    @Published var feishuStatus = L10n.tr("尚未检查文档授权", "Document authorization has not been checked")
    @Published var documentStatuses: [DocumentServiceBrand: FeishuConnectionStatus] = [:]
    @Published var documentAuthorizationURL: URL?
    @Published var documentAuthorizationBrand: DocumentServiceBrand?
    private var documentAuthorizationTask: Task<Void, Never>?
    private var documentAuthorizationID: UUID?
    private var documentAuthorizationCancelled = false
    @Published var feishuBusy = false
    @Published var lastProjectBackupURL: URL?
    @Published var automaticSync = false {
        didSet {
            guard started, !loadingSettings else { return }
            settings.automaticSync = automaticSync
            if automaticSync && requestSettings.backgroundMode == .manual { requestSettings.backgroundMode = .checkOnly }
            if !automaticSync { requestSettings.backgroundMode = .manual }
            settings.requestSettings = requestSettings
            saveSettings()
            configureTimer()
        }
    }
    @Published var previewImage: NSImage?
    @Published var previewBusy = false
    @Published var previewMessage: String?
    @Published private(set) var allModules: [ModuleRecord] = [] { didSet { folderOwnershipCache = nil; reviewPendingCountCache = nil; invalidateBrowsingData() } }
    @Published private(set) var unclassifiedModules: [ModuleRecord] = []
    @Published private(set) var looseSourceGroups: [LooseSourceGroup] = []
    @Published var previewImages: [String: NSImage] = [:]
    @Published var previewMessages: [String: String] = [:]
    @Published var previewLoading: Set<String> = []
    @Published var selectedPreviewNodeID: String?
    @Published var lastAIExportURL: URL?
    @Published var lastAIExportModuleID: String?

    private var directory: URL
    private var store: WorkspaceStore
    private let projectStore: ProjectStore
    private let credentials = KeychainCredentialStore()
    // Kept only in this process after a successful Keychain read or an explicit connection.
    // Browsing cached content must never trigger a system authorization prompt.
    private var sessionToken: String?
    private var credentialReadID = UUID()
    private let authenticationSession = FigmaAuthenticationSession()
    private let oauthVault = FigmaOAuthCredentialVault()
    private let browserSignIn = FigmaBrowserSignIn()
    private var webSignInTask: Task<Void, Never>?
    private let api = FigmaAPIClient()
    private let offlineTest: Bool
    private var settings = LocalSettings() {
        didSet {
            invalidateDerivedData()
            if oldValue.seenChangeIDs != settings.seenChangeIDs { unreadChangeCountCache = nil }
        }
    }
    private var timer: Timer?
    private var automaticTimerGeneration = UUID()
    private var prdObserver: AnyCancellable?
    private var started = false
    private var storageFailure = false
    private var loadingSettings = false
    private var workspaceGeneration = UUID()
    private var cacheBuildID = UUID()
    private var workspaceWriteID: UUID?
    private var workspaceWriteTask: Task<Void, Never>?
    private var notesFlushInFlight = false
    private var notesFlushRetryBlocked = false
    private var moduleLookup: [String: ModuleRecord] = [:]
    private var sectionLookup: [String: SectionGroup] = [:] { didSet { folderOwnershipCache = nil; invalidateBrowsingData() } }
    private var nodeLookup: [String: SourceNode] = [:] { didSet { invalidateDerivedData(); invalidateChangeStatistics() } }
    private var sourceOrder: [String: Int] = [:] { didSet { invalidateBrowsingData() } }
    private var visualOrder: [String: Int] = [:] { didSet { invalidateBrowsingData() } }
    private var previewQueue: [String: (fileKey: String, nodeID: String, scale: Double, requestID: String)] = [:]
    private var previewIdentities: [String: (sourceKey: String, purpose: PreviewImagePurpose)] = [:]
    private var previewConsumers: [UUID: String] = [:]
    private var previewMemoryBudget = PreviewMemoryBudget()
    private var previewLoadingVersions: [String: String] = [:]
    private var previewLoadingBases: [String: String] = [:]
    private var previewWorker: Task<Void, Never>?
    private var previewWorkerID: UUID?
    private var previewRequestGeneration = UUID()
    private var pendingImport: String?
    private var syncRunKeys: Set<String> = []
    private var announcedSyncRun = false
    private var syncTask: Task<DesignSyncOutcome, Never>?
    private var syncOperationID: UUID?
    private var syncTransferID: UUID?
    private var receivingDesign = false
    private var lastAIExportPrompt: String?
    @Published var lastAIExportMainPrompt = ""
    @Published var lastAIExportAdditional = ""
    private let feishu = FeishuPDFService()

    // These caches intentionally do not publish. Loading a thumbnail, updating
    // transfer progress or moving a drag ghost must not rebuild the source graph.
    private var folderOwnershipCache: [String: String]?
    private var folderReviewCountsCache: (query: SectionBrowseQuery, counts: [String: Int])?
    private var filteredModulesCache: [Bool: (query: SectionBrowseQuery, modules: [ModuleRecord])] = [:]
    private var visibleFoldersCache: (query: SectionBrowseQuery, folders: [SectionFolder])?
    private var modulesCache: (query: SectionBrowseQuery, modules: [ModuleRecord])?
    private var syncScopesCache: [String: FileFocusScope]?
    private var syncScopeIdentityCache: String?
    private var syncIncompleteCountCache: Int?
    private var unreadChangeCountCache: Int?
    private var removedReviewChangesCache: [DesignChange]?
    private var reviewPendingCountCache: Int?
    private(set) var derivedDataCacheStatistics = DerivedDataCacheStatistics()

    private var browseQuery: SectionBrowseQuery {
        SectionBrowseQuery(projectID: selectedProjectID, query: query, filter: filter,
            platform: platformFilter, status: statusFilter, prd: prdAssociationFilter,
            visibility: visibilityFilter, userEdit: userEditFilter, sort: sectionSort,
            file: selectedFileKey, page: selectedPageID, parent: selectedSectionParentID,
            folder: selectedFolderID, unfiled: showsUnfiledSections, changes: showChanges)
    }

    private func invalidateBrowsingData() {
        filteredModulesCache.removeAll(keepingCapacity: true)
        visibleFoldersCache = nil; modulesCache = nil; folderReviewCountsCache = nil
    }

    private func invalidateDerivedData() {
        invalidateBrowsingData()
        syncScopesCache = nil; syncScopeIdentityCache = nil; syncIncompleteCountCache = nil
    }

    private func invalidateChangeStatistics() {
        unreadChangeCountCache = nil; removedReviewChangesCache = nil; reviewPendingCountCache = nil
    }

    var canCancelSync: Bool { syncStartedAt != nil && !syncCancelling }
    var isTestWorkspace: Bool {
        offlineTest || ProcessInfo.processInfo.arguments.contains("--workspace") ||
        Bundle.main.object(forInfoDictionaryKey: "FigmaWorkbenchWorkspace") != nil
    }
    var windowTitle: String { isTestWorkspace ? L10n.tr("Layrune · 测试工作区", "Layrune · Test workspace") : "Layrune" }

    init(arguments args: [String] = ProcessInfo.processInfo.arguments) {
        offlineTest = args.contains("--offline-test") || (Bundle.main.object(forInfoDictionaryKey: "FigmaWorkbenchOfflineTest") as? Bool == true)
        if let i = args.firstIndex(of: "--workspace"), args.indices.contains(i + 1) {
            directory = URL(fileURLWithPath: args[i + 1], isDirectory: true)
        } else if let sandbox = Bundle.main.object(forInfoDictionaryKey: "FigmaWorkbenchWorkspace") as? String {
            directory = URL(fileURLWithPath: sandbox, isDirectory: true)
        } else {
            directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("FigmaWorkbench", isDirectory: true)
        }
        store = WorkspaceStore(directory: directory)
        projectStore = ProjectStore(root: directory)
    }

    func start() async {
        guard !started else { return }
        started = true
        prdObserver = NotificationCenter.default.publisher(for: .init("FigmanPRDUpdated"))
            .sink { [weak self] _ in Task { @MainActor in await self?.refreshPRDAssociations() } }
        isBusy = true
        activityText = L10n.tr("读取本地项目…", "Reading local projects…")
        let preferencesURL = projectStore.root.appendingPathComponent("preferences.json")
        if FileManager.default.fileExists(atPath: preferencesURL.path) {
            do {
                preferences = try await Task.detached(priority: .userInitiated) {
                    try JSONDecoder().decode(AppPreferences.self, from: Data(contentsOf: preferencesURL))
                }.value
            }
            catch { errorMessage = L10n.tr("应用设置未能读取，原文件保留。当前使用默认设置。", "App settings could not be read. The original file is retained; defaults are in use.") }
        }
        do {
            let root = projectStore.root
            let catalog = try await Self.background { try ProjectStore(root: root).bootstrap() }
            try await loadProject(catalog)
        } catch {
            storageFailure = true
            errorMessage = L10n.tr("工作台未能安全读取。原文件已保留，请先检查或恢复备份。\n\(error.localizedDescription)", "The workspace could not be safely read. The original file is retained; check or restore a backup.\n\(error.localizedDescription)")
            activityText = L10n.tr("本地读取失败，已停止写入", "Local read failed; writes stopped")
        }
        if !offlineTest {
            await api.configureAuthenticationSession(authenticationSession)
            do { try await api.configurePolicy(directory: projectStore.root.appendingPathComponent("NetworkPolicy")) }
            catch { errorMessage = L10n.tr("网络请求记录无法读取，已保留原记录：\(error.localizedDescription)", "Network request history could not be read. Original records are retained: \(error.localizedDescription)") }
            checkSavedCredentialInBackground()
        }
        if state.snapshots.isEmpty && !storageFailure {
            activityText = L10n.tr("准备导入设计", "Ready to import designs")
            infoMessage = L10n.tr("点击「导入设计」，从一个 Figma 文件或项目文件夹链接开始。", "Click Import designs to start with a Figma file or project folder link.")
        }
        isBusy = false
        configureTimer()
        refreshDockBadge()
        await waitForLocalWrites()
    }

    var projectDirectory: URL { directory }
    var dataRootDirectory: URL { projectStore.root }
    var canPresentWelcomeTutorial: Bool { started && !isBusy && !storageFailure }
    var aiExportDirectory: URL { preferences.aiExportDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? directory.appendingPathComponent("AIExports", isDirectory: true) }
    var screenshotDirectory: URL { preferences.screenshotDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? directory.appendingPathComponent("Screenshots", isDirectory: true) }
    func savePreferences() {
        do {
            try FileManager.default.createDirectory(at: projectStore.root, withIntermediateDirectories: true)
            try JSONEncoder().encode(preferences).write(to: projectStore.root.appendingPathComponent("preferences.json"), options: .atomic)
        } catch { errorMessage = L10n.tr("应用设置保存失败：\(error.localizedDescription)", "Could not save app settings: \(error.localizedDescription)") }
    }
    var automaticSyncDescription: String {
        switch requestSettings.backgroundMode {
        case .manual: return L10n.tr("手动同步", "Manual sync")
        case .checkOnly: return L10n.tr("每 \(requestSettings.syncIntervalMinutes) 分钟仅检查，需手动同步", "Check every \(requestSettings.syncIntervalMinutes) minutes; sync manually")
        case .fullSync: return L10n.tr("每 \(requestSettings.syncIntervalMinutes) 分钟自动同步", "Automatically sync every \(requestSettings.syncIntervalMinutes) minutes")
        }
    }

    private var activeSyncScopes: [String: FileFocusScope] {
        if let cached = syncScopesCache { return cached }
        let keys = Set(state.snapshots.keys).union(settings.focusScopes.keys)
        let result: [String: FileFocusScope] = Dictionary(uniqueKeysWithValues: keys.compactMap { key in
            let scope = settings.focusScopes[key] ?? state.snapshots[key]?.focusScope ?? .all
            return scope.isEmpty ? nil : (key, scope)
        })
        syncScopesCache = result
        return result
    }

    /// A failed first import still has a saved source/scope and must remain retryable.
    var hasDesignSyncSources: Bool {
        !activeSyncScopes.isEmpty || !settings.sourceLinks.isEmpty || !sources.isEmpty
    }

    private var syncScopeIdentity: String {
        if let cached = syncScopeIdentityCache { return cached }
        derivedDataCacheStatistics.syncScopeBuilds += 1
        let scopes = activeSyncScopes
        let entries = scopes.keys.sorted().map { key -> [String] in
            let scope = scopes[key]!
            return [key, scope.isAll ? "all" : "selected", scope.selectedPageIDs.sorted().joined(separator: ","), scope.selectedRootIDs.sorted().joined(separator: ",")]
        }
        let encoded = (try? JSONEncoder().encode([selectedProjectID] + entries.map { $0.joined(separator: "|") })) ?? Data()
        let result = SHA256.hash(data: encoded).map { String(format: "%02x", $0) }.joined()
        syncScopeIdentityCache = result
        return result
    }

    var syncStatusRecord: DesignSyncRecord {
        guard let record = settings.syncRecord, record.scopeIdentity == syncScopeIdentity else { return DesignSyncRecord() }
        return record
    }

    var incompleteSyncFileCount: Int {
        if let cached = syncIncompleteCountCache { return cached }
        derivedDataCacheStatistics.syncCompletenessBuilds += 1
        let result = activeSyncScopes.filter { key, scope in
            guard let snapshot = state.snapshots[key] else { return true }
            return !snapshot.isCompleteForScope || !snapshot.canRestrict(to: scope) || state.incompleteSnapshots[key] != nil
        }.count
        syncIncompleteCountCache = result
        return result
    }

    func saveRequestSettings() {
        guard !loadingSettings, !storageFailure else { return }
        let automaticPreviewsWereEnabled = settings.requestSettings?.automaticPreviews ?? true
        requestSettings = requestSettings.normalized()
        if automaticPreviewsWereEnabled && !requestSettings.automaticPreviews { cancelPendingPreviews() }
        settings.requestSettings = requestSettings
        loadingSettings = true
        automaticSync = !offlineTest && requestSettings.backgroundMode != .manual
        loadingSettings = false
        settings.automaticSync = automaticSync
        guard saveSettings() else { return }
        configureTimer()
        // Apply the newest selection; never clear the server's persisted cooldown.
        Task { await api.configureRequestSettings(requestSettings); await refreshRequestDiagnostics() }
        previewMessages = previewMessages.filter { !$0.value.hasPrefix(L10n.tr("按需加载已开启", "On-demand loading is enabled")) }
    }

    func refreshPRDAssociations() async {
        let project = directory, generation = workspaceGeneration
        do {
            let records = try await Self.background { try PRDStore(directory: project).list() }
            guard directory == project, workspaceGeneration == generation else { return }
            prdAttachments = records
        } catch {
            // Do not overwrite a damaged PRD index or silently claim that there are no links.
            errorMessage = L10n.tr("PRD 关联未能读取：\(error.localizedDescription)", "Could not read PRD links: \(error.localizedDescription)")
        }
    }

    func refreshSectionFolders() async {
        let project = directory, generation = workspaceGeneration
        do {
            let folders = try await Self.background { try SectionFolderStore(directory: project).list() }
            guard directory == project, workspaceGeneration == generation else { return }
            sectionFolders = folders
        } catch {
            guard directory == project, workspaceGeneration == generation else { return }
            errorMessage = L10n.tr("文件夹读取失败，原文件已保留：", "Could not read folders; originals preserved: ") + error.localizedDescription
        }
    }

    func selectFolder(_ id: String?, unfiled: Bool = false, preservingFilters: Bool = false) {
        let enteringFolderFromOverview = id != nil && isFolderOverview
        selectFile(nil)
        selectedFolderID = id; showsUnfiledSections = unfiled
        filter = .all
        // At the overview, status belongs to the folder itself. Once inside,
        // it belongs to member sections, so do not reuse that outer-level filter.
        if preservingFilters && enteringFolderFromOverview { statusFilter = nil }
        if !preservingFilters {
            query = ""; platformFilter = nil; statusFilter = nil
            visibilityFilter = .all; prdAssociationFilter = .all; userEditFilter = .all
        }
    }

    func setFolderStatus(_ status: WorkStatus, folderID: String) {
        guard !isBusy, !storageFailure else { return }
        do {
            let updated = try SectionFolderStore(directory: directory).setStatus(id: folderID, status: status)
            if let index = sectionFolders.firstIndex(where: { $0.id == folderID }) { sectionFolders[index] = updated }
            infoMessage = L10n.tr("文件夹状态已更新为「\(status.title)」，成员进度保留。", "Folder status is now ‘\(status.title)’. Member progress is unchanged.")
        } catch { errorMessage = error.localizedDescription }
    }

    func batchSetFolderStatus(ids: [String], status: WorkStatus) {
        guard !ids.isEmpty, !isBusy, !storageFailure else { return }
        do {
            let result = try SectionFolderStore(directory: directory).setStatus(ids: ids, status: status)
            sectionFolders = result.folders
            if let undo = result.undo {
                lastFolderBatch = (selectedProjectID, undo); folderBatchUndoAvailable = true
            }
            infoMessage = L10n.tr("已更新 \(Set(ids).count) 个文件夹的状态，内部成员进度保留。", "Updated \(Set(ids).count) folder statuses; member progress is unchanged.")
        } catch { errorMessage = error.localizedDescription }
    }

    func reorderFolders(ids: [String], beforeID: String?) {
        guard !ids.isEmpty, !isBusy, !storageFailure else { return }
        do {
            let result = try SectionFolderStore(directory: directory).reorder(ids: ids, beforeID: beforeID)
            sectionFolders = result.folders
            if let undo = result.undo {
                lastFolderBatch = (selectedProjectID, undo); folderBatchUndoAvailable = true
                infoMessage = L10n.tr("文件夹顺序已保存，可撤销。", "Folder order saved. Undo is available.")
            }
        } catch { errorMessage = error.localizedDescription }
    }

    func undoFolderBatch() {
        guard !isBusy, !storageFailure, let batch = lastFolderBatch, batch.projectID == selectedProjectID else { return }
        do {
            sectionFolders = try SectionFolderStore(directory: directory).undo(batch.undo)
            lastFolderBatch = nil; folderBatchUndoAvailable = false
            infoMessage = L10n.tr("已撤销文件夹操作，内部成员保持不变。", "Folder action undone; members are unchanged.")
        } catch { errorMessage = error.localizedDescription }
    }

    @discardableResult
    func moveToFolder(ids: [String], folderID: String?) -> Bool {
        guard !isBusy, !storageFailure else { return false }
        if folderID == nil {
            let selected = Set(ids)
            let proposedFolders = sectionFolders.map { folder -> SectionFolder in
                var next = folder; next.sectionIDs.removeAll { selected.contains($0) }; return next
            }
            let remainingOwners = SectionFolderBrowsing.ownership(folders: proposedFolders,
                parentByID: sectionLookup.compactMapValues(\.parentSectionID), moduleIDs: Set(allModules.map(\.id)))
            guard selected.allSatisfy({ remainingOwners[$0] == nil }) else {
                errorMessage = L10n.tr("部分分区仍随上级归档。请将上级一同移出，或移入另一个文件夹。", "Some sections still belong to a folder through their parent. Move the parent out as well, or move these sections to another folder.")
                return false
            }
        }
        do {
            sectionFolders = try SectionFolderStore(directory: directory).assign(sectionIDs: ids, to: folderID)
            let title = sectionFolders.first { $0.id == folderID }?.title ?? ""
            infoMessage = folderID == nil ? L10n.tr("已移出文件夹，可在全部分区查看。", "Moved out; available in All sections.") : L10n.tr("已移入「\(title)」，打开文件夹查看。", "Moved into ‘\(title)’. Open the folder to view.")
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }

    func saveFolderName(id: String?, title: String, members: [String], projectID: String) throws {
        guard projectID == selectedProjectID, !isBusy, !storageFailure else { throw CancellationError() }
        let disk = SectionFolderStore(directory: directory)
        if let id { _ = try disk.rename(id: id, title: title) }
        else { _ = try disk.create(title: title, sectionIDs: members) }
        sectionFolders = try disk.list()
        infoMessage = id == nil ? L10n.tr("文件夹已创建，打开文件夹查看成员。", "Folder created. Open it to view its sections.") : L10n.tr("文件夹名称已更新。", "Folder renamed.")
    }

    func saveFolderMembers(id: String, members: [String], projectID: String) throws {
        guard projectID == selectedProjectID, !isBusy, !storageFailure else { throw CancellationError() }
        sectionFolders = try SectionFolderStore(directory: directory).setMembers(id: id, sectionIDs: members)
    }

    func dissolveFolder(_ id: String) {
        guard !isBusy, !storageFailure else { return }
        do {
            _ = try SectionFolderStore(directory: directory).remove(id: id)
            sectionFolders = try SectionFolderStore(directory: directory).list()
            if selectedFolderID == id { selectFolder(nil) }
            infoMessage = L10n.tr("文件夹已解散，分区、进度和需求关联全部保留。", "Folder dissolved; sections, progress and requirement links preserved.")
        } catch { errorMessage = error.localizedDescription }
    }

    func restoreRecommendedRequests() {
        requestSettings = .recommended(seat: requestSettings.seat, plan: requestSettings.plan)
        saveRequestSettings()
    }

    func refreshRequestDiagnostics() async { requestDiagnostics = await api.requestDiagnostics() }

    /// The low-cost background mode reads metadata only. It must never fall back to
    /// downloading design contents when a token lacks file_metadata:read.
    func checkRemoteUpdates(allowAuthorizationPrompt: Bool = true) async {
        guard !isBusy, !storageFailure, !sources.isEmpty else { return }
        do {
            guard let token = try tokenForSync(allowAuthorizationPrompt: allowAuthorizationPrompt) else {
                if allowAuthorizationPrompt { connectionPresented = true }; return
            }
            await checkRemoteUpdates(using: { [api] key in try await api.fetchMetadata(key: key, token: token) })
        } catch { errorMessage = L10n.tr("版本检查未完成：\(error.localizedDescription)", "Version check did not finish: \(error.localizedDescription)") }
    }

    /// The injected read function keeps this operation independently verifiable without credentials.
    /// All version changes are staged until every selected file has been checked successfully.
    func checkRemoteUpdates(using fetchMetadata: @escaping @Sendable (String) async throws -> FigmaFileMetadata) async {
        guard !isBusy, !storageFailure, !sources.isEmpty else { return }
        let requestedSources = sources.filter { settings.focusScopes[$0.fileKey]?.isEmpty != true }
        guard !requestedSources.isEmpty else { return }
        let generation = workspaceGeneration
        await runSyncOperation(kind: .checking, started: L10n.tr("检查远端设计版本…", "Checking remote design versions…"), detail: L10n.tr("只读取版本信息，可随时取消。", "Reading version metadata only. You can cancel anytime."),
            cancelled: L10n.tr("版本检查已取消", "Version check cancelled"), cancellationInfo: L10n.tr("检查已取消，之前确认的更新、设计和开发进度保留。", "Check cancelled. Previously confirmed updates, designs and progress are retained."),
            failure: L10n.tr("版本检查未完成", "Version check did not finish")) { operationID in
                var pending = self.settings.remoteVersions
                var missingVersions = 0
                self.syncTotalBatches = requestedSources.count
                for (index, source) in requestedSources.enumerated() {
                    try Task.checkCancellation()
                    self.syncDetail = L10n.tr("检查 \(index + 1)/\(requestedSources.count)：\(source.name)；可随时取消。", "Checking \(index + 1)/\(requestedSources.count): \(source.name). You can cancel anytime.")
                    let metadata = try await fetchMetadata(source.fileKey)
                    try Task.checkCancellation()
                    guard generation == self.workspaceGeneration, operationID == self.syncOperationID else { throw CancellationError() }
                    if let version = metadata.version, !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        if version != source.version || !source.isCompleteForScope || self.state.incompleteSnapshots[source.fileKey] != nil {
                            pending[source.fileKey] = version
                        } else { pending.removeValue(forKey: source.fileKey) }
                    } else { missingVersions += 1 }
                    self.syncCompletedBatches = index + 1
                }
                try Task.checkCancellation()
                let previous = self.settings.remoteVersions
                self.settings.remoteVersions = pending
                guard self.saveSettings() else { self.settings.remoteVersions = previous; return .failed }
                self.objectWillChange.send()
                if missingVersions > 0 {
                    self.activityText = L10n.tr("版本检查未全部完成", "Version check incomplete")
                    self.infoMessage = L10n.tr("\(missingVersions) 个文件未返回有效版本，尚不能确认最新状态；此前的更新提示和本机设计已保留。", "\(missingVersions) files returned no usable version. Their latest state is unconfirmed; previous update indicators and local designs are retained.")
                    return .incomplete
                }
                self.activityText = L10n.tr("版本检查完成", "Version check complete")
                self.infoMessage = self.pendingRemoteUpdateCount > 0 ? L10n.tr("远端文件有更新，点击同步读取所选范围；原开发进度保留。", "Remote files have updates. Sync to read the selected scope; existing progress is retained.") : L10n.tr("未发现新的文件版本。", "No new file versions found.")
                // Persistent update indicators remain visible. External interruption is
                // handled only by the subscription policy (merge, cooldown and quiet hours).
                return .succeeded
            }
        await refreshRequestDiagnostics()
    }

    func chooseExportDirectory(screenshots: Bool) {
        let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true
        panel.canCreateDirectories = true; panel.allowsMultipleSelection = false
        panel.prompt = L10n.tr("使用此目录", "Use this folder")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if screenshots { preferences.screenshotDirectory = url.path } else { preferences.aiExportDirectory = url.path }
        savePreferences()
    }
    func openDirectory(_ url: URL) {
        do { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true); NSWorkspace.shared.open(url) }
        catch { errorMessage = L10n.tr("无法打开目录：\(error.localizedDescription)", "Could not open folder: \(error.localizedDescription)") }
    }
    func previewCacheSummary(age: PreviewCacheAge) -> PreviewCacheSummary? { try? projectStore.cacheSummary(id: selectedProjectID, age: age) }
    func refreshDockBadge() {
        let count = max(unreadChangeCount, reviewPendingCount)
        NSApp?.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
    }

    var currentProjectName: String { projects.first { $0.id == selectedProjectID }?.name ?? L10n.tr("我的项目", "My project") }

    private func cancelPendingPreviews() {
        for key in previewLoading { markPreviewCancelled(key: key) }
        previewRequestGeneration = UUID()
        previewWorker?.cancel(); previewWorker = nil
        previewWorkerID = nil
        previewQueue.removeAll(); previewLoadingVersions.removeAll(); previewLoadingBases.removeAll()
        previewLoading = []
    }

    private func invalidatePreviews() {
        workspaceGeneration = UUID()
        cancelPendingPreviews()
        previewMemoryBudget.removeAll(); previewConsumers.removeAll(); previewIdentities.removeAll()
        previewImages = [:]; previewMessages = [:]
        previewImage = nil; previewMessage = nil; previewBusy = false
    }

    /// Call only with isBusy held. Invalidate pending UI/network work before changing the store.
    private func loadProject(_ catalog: ProjectCatalog) async throws {
        let nextDirectory = try projectStore.directory(for: catalog.selectedProjectID)
        timer?.invalidate(); timer = nil; automaticTimerGeneration = UUID(); nextAutomaticSyncAt = nil; activeSyncOperation = nil
        invalidatePreviews()
        let generation = workspaceGeneration
        let buildID = UUID()
        cacheBuildID = buildID
        notesFlushRetryBlocked = false
        storageFailure = false
        loadingSettings = true
        defer { loadingSettings = false }
        projects = catalog.projects
        selectedProjectID = catalog.selectedProjectID
        directory = nextDirectory; store = WorkspaceStore(directory: nextDirectory)
        let disk = store
        state = WorkspaceState(); settings = LocalSettings(); automaticSync = false
        selectedFileKey = nil; selectedPageID = nil; selectedSectionParentID = nil
        selectedModuleID = nil; selectedPreviewNodeID = nil
        sectionFolders = []; selectedFolderID = nil; showsUnfiledSections = false; folderSheet = nil
        query = ""; filter = .all; platformFilter = nil; showChanges = false
        statusFilter = nil; prdAssociationFilter = .all; prdAttachments = []; visibilityFilter = .all; userEditFilter = .all; sectionSort = .visual
        lastSectionBatch = nil; sectionBatchUndoAvailable = false
        lastFolderBatch = nil; folderBatchUndoAvailable = false
        lastAIExportURL = nil; lastAIExportModuleID = nil; pendingImport = nil; infoMessage = nil; errorMessage = nil
        lastAIExportPrompt = nil; lastAIExportMainPrompt = ""; lastAIExportAdditional = ""; designAlertMessage = nil
        applyModuleCaches(ModuleCaches())
        activityText = L10n.tr("读取「\(currentProjectName)」的本地设计并整理分区…", "Reading local designs and organizing sections in \(currentProjectName)…")
        do {
            let loaded = try await Self.background {
                let workspace = try disk.load()
                let settingsURL = nextDirectory.appendingPathComponent("settings.json")
                let localSettings: LocalSettings
                if FileManager.default.fileExists(atPath: settingsURL.path) {
                    localSettings = try JSONDecoder().decode(LocalSettings.self, from: Data(contentsOf: settingsURL))
                } else {
                    localSettings = LocalSettings()
                }
                return (workspace, localSettings, Self.makeModuleCaches(workspace))
            }
            guard workspaceGeneration == generation, cacheBuildID == buildID,
                  directory == nextDirectory, selectedProjectID == catalog.selectedProjectID else { throw CancellationError() }
            state = loaded.0
            settings = loaded.1
            sectionSort = settings.sectionSort.flatMap(SectionSort.init(rawValue:)) ?? (state.sectionOrganization?.manualOrder.isEmpty == false ? .manual : .visual)
            if settings.loadingGroups.isEmpty && (!settings.focusScopes.isEmpty || !state.snapshots.isEmpty) {
                let scopes = settings.focusScopes.isEmpty ? state.snapshots.mapValues(\.focusScope) : settings.focusScopes
                let legacy = LoadingGroup(name: L10n.tr("原有工作范围", "Existing work"), scopes: scopes)
                settings.loadingGroups = [legacy]; settings.activeLoadingGroupID = legacy.id
            }
            loadingGroups = settings.loadingGroups; activeLoadingGroupID = settings.activeLoadingGroupID
            if let saved = settings.requestSettings {
                requestSettings = saved.normalized()
            } else if FileManager.default.fileExists(atPath: nextDirectory.appendingPathComponent("settings.json").path) {
                // Preserve the existing project's chosen behavior during migration.
                var migrated = FigmaRequestSettings.recommended(seat: .unknown, plan: .unknown)
                migrated.concurrency = preferences.syncConcurrency
                migrated.automaticPreviews = true
                migrated.syncIntervalMinutes = 30
                migrated.previewBatchSize = 24
                migrated.backgroundMode = settings.automaticSync ? .fullSync : .manual
                requestSettings = migrated
            } else {
                requestSettings = .recommended(seat: .unknown, plan: .unknown)
            }
            settings.requestSettings = requestSettings
            automaticSync = !offlineTest && requestSettings.backgroundMode != .manual
            await api.configureRequestSettings(requestSettings)
            await refreshPRDAssociations()
            await refreshSectionFolders()
            applyModuleCaches(loaded.2)
            refreshDockBadge()
            refreshSyncCheckpoints()
            activityText = state.snapshots.isEmpty ? L10n.tr("准备导入设计", "Ready to import designs") : L10n.tr("「\(currentProjectName)」已加载", "\(currentProjectName) loaded")
        } catch {
            guard workspaceGeneration == generation, directory == nextDirectory else { throw error }
            storageFailure = true
            automaticSync = false
            applyModuleCaches(ModuleCaches())
            activityText = L10n.tr("项目读取失败，已停止写入", "Project read failed; writes stopped")
            throw error
        }
    }

    func createProject(name: String) async -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        defer { isBusy = false; configureTimer() }
        do {
            try await loadProject(projectStore.create(name: name))
            infoMessage = L10n.tr("新项目已创建，点击「导入设计」开始。", "Project created. Click Import designs to start.")
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }

    func renameProject(id: String, name: String) -> Bool {
        guard !isBusy else { return false }
        do {
            projects = try projectStore.rename(id: id, name: name).projects
            infoMessage = L10n.tr("项目名称已保存", "Project name saved")
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }

    func switchProject(id: String) async {
        guard !isBusy, id != selectedProjectID else { return }
        isBusy = true
        defer { isBusy = false; configureTimer() }
        do { try await loadProject(projectStore.select(id: id)) }
        catch { errorMessage = L10n.tr("无法读取项目，原文件已保留。\n\(error.localizedDescription)", "Could not read the project. The original file is retained.\n\(error.localizedDescription)") }
    }

    func resetProject(id: String) async -> Bool {
        guard !isBusy else { return false }
        isBusy = true; activityText = L10n.tr("备份并清空项目…", "Backing up and clearing project…")
        defer { isBusy = false; configureTimer() }
        do {
            if id == selectedProjectID { invalidatePreviews() }
            let projectDisk = projectStore
            lastProjectBackupURL = try await Self.background { try projectDisk.reset(id: id) }
            if id == selectedProjectID { try await loadProject(projectStore.bootstrap()) }
            infoMessage = L10n.tr("项目已清空，原数据保存在本机备份中。", "Project cleared. Original data is saved in a local backup.")
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }

    func removeProject(id: String) async -> Bool {
        guard !isBusy else { return false }
        isBusy = true; activityText = L10n.tr("备份并移除项目…", "Backing up and removing project…")
        defer { isBusy = false; configureTimer() }
        do {
            if id == selectedProjectID { invalidatePreviews() }
            let projectDisk = projectStore
            let result = try await Self.background { try projectDisk.remove(id: id) }
            lastProjectBackupURL = result.backupURL
            if id == selectedProjectID { try await loadProject(result.catalog) }
            else { projects = result.catalog.projects }
            infoMessage = L10n.tr("项目已移除，原数据保存在本机备份中。", "Project removed. Original data is saved in a local backup.")
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }

    func clearPreviewCache(id: String, age: PreviewCacheAge = .all) async -> Bool {
        guard !isBusy else { return false }
        isBusy = true; activityText = L10n.tr("清理预览缓存…", "Clearing preview cache…")
        defer { isBusy = false }
        do {
            if id == selectedProjectID { invalidatePreviews() }
            let projectDisk = projectStore
            if let backup = try await Self.background({ try projectDisk.clearPreviews(id: id, age: age) }) { lastProjectBackupURL = backup }
            activityText = L10n.tr("已清理\(age.title)的预览缓存", "Preview cache cleared: \(age.title)")
            infoMessage = L10n.tr("匹配的预览已移入备份；设计、进度、备注、PRD 和导出文件保留。备份仍占磁盘空间。", "Matching previews were moved to a backup. Designs, progress, notes, PRDs and exports are retained. The backup still uses disk space.")
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }

    func showProjectBackupInFinder() {
        if let url = lastProjectBackupURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        else { NSWorkspace.shared.open(projectStore.root.appendingPathComponent("backups", isDirectory: true)) }
    }

    var sources: [FileSnapshot] { state.snapshots.values.filter { !$0.focusScope.isEmpty }.sorted(by: Self.fileOrder) }

    nonisolated private static func fileOrder(_ a: FileSnapshot, _ b: FileSnapshot) -> Bool {
        let result = a.name.localizedStandardCompare(b.name)
        return result == .orderedSame ? a.fileKey < b.fileKey : result == .orderedAscending
    }
    var selectedModule: ModuleRecord? { selectedModuleID.flatMap { moduleLookup[$0] } }
    var changes: [DesignChange] {
        state.changes.filter { isActiveChange($0) && (selectedFileKey == nil || $0.fileKey == selectedFileKey) }
            .sorted { $0.date > $1.date }
    }
    private func isActiveChange(_ change: DesignChange) -> Bool {
        sourceNode(fileKey: change.fileKey, nodeID: change.nodeID) != nil ||
            (change.kind == .removed && state.snapshots[change.fileKey]?.focusScope.isAll == true)
    }
    var unreadChangeCount: Int {
        if let cached = unreadChangeCountCache { return cached }
        derivedDataCacheStatistics.unreadChangeCountBuilds += 1
        let result = state.changes.reduce(into: 0) { count, change in
            if isActiveChange(change) && !settings.seenChangeIDs.contains(change.id) { count += 1 }
        }
        unreadChangeCountCache = result
        return result
    }
    var pendingRemoteUpdateCount: Int {
        settings.remoteVersions.filter { key, version in
            state.snapshots[key] != nil && (state.snapshots[key]?.version != version || state.snapshots[key]?.isCompleteForScope != true || state.incompleteSnapshots[key] != nil) && settings.focusScopes[key]?.isEmpty != true
        }.count
    }
    var removedReviewChanges: [DesignChange] {
        if let cached = removedReviewChangesCache { return cached }
        derivedDataCacheStatistics.removedReviewChangesBuilds += 1
        var seen: Set<String> = []
        let result = state.changes.sorted { $0.date > $1.date }.filter { change in
            let id = "\(change.fileKey):\(change.nodeID)"
            return isActiveChange(change) && change.kind == .removed && sourceNode(fileKey: change.fileKey, nodeID: change.nodeID) == nil &&
                state.progress[id]?.platforms[DevPlatform.general.rawValue]?.needsReview == true && seen.insert(id).inserted
        }
        removedReviewChangesCache = result
        return result
    }
    var removedReviewCount: Int { removedReviewChanges.count }
    var reviewPendingCount: Int {
        if let cached = reviewPendingCountCache { return cached }
        derivedDataCacheStatistics.reviewPendingCountBuilds += 1
        // Count loaded sections in the active source scope, including local and
        // source-hidden sections, plus proven removals. Retained progress for
        // unloaded/out-of-scope sources is not an actionable review item here.
        let result = allModules.reduce(into: 0) { count, module in
            if platformProgress(for: module).needsReview { count += 1 }
        } + removedReviewCount
        reviewPendingCountCache = result
        return result
    }

    func showDesignUpdates() {
        selectFile(nil); query = ""; platformFilter = nil; statusFilter = nil; prdAssociationFilter = .all; userEditFilter = .all
        visibilityFilter = .all; filter = .all; showChanges = true
    }
    func showReviewQueue() {
        selectFile(nil); query = ""; platformFilter = nil; statusFilter = nil; prdAssociationFilter = .all; userEditFilter = .all
        visibilityFilter = .all; filter = .needsReview; showChanges = false
        if modules.isEmpty && removedReviewCount > 0 { showChanges = true }
    }
    func markChangesRead() {
        guard !isBusy, !storageFailure else { return }
        let previous = settings.seenChangeIDs
        settings.seenChangeIDs = Set(state.changes.map(\.id))
        guard saveSettings() else { settings.seenChangeIDs = previous; return }
        refreshDockBadge()
        infoMessage = L10n.tr("当前项目的更新已标为已读；分区的待复核标记仍保留，需逐项确认。", "Project updates marked as read. Section review flags remain and need individual confirmation.")
    }
    /// Root browsing keeps filed designs inside folders, including search results.
    var isFolderOverview: Bool {
        filter == .all && !showChanges && !hasFolderScope && selectedFileKey == nil && selectedPageID == nil && selectedSectionParentID == nil
    }
    var hasSectionCriteria: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || platformFilter != nil || statusFilter != nil || visibilityFilter != .all || prdAssociationFilter != .all || userEditFilter != .all
    }
    var folderOwnership: [String: String] {
        if let cached = folderOwnershipCache { return cached }
        derivedDataCacheStatistics.folderOwnershipBuilds += 1
        let result = SectionFolderBrowsing.ownership(folders: sectionFolders,
            parentByID: sectionLookup.compactMapValues(\.parentSectionID), moduleIDs: Set(allModules.map(\.id)))
        folderOwnershipCache = result
        return result
    }
    func folderContaining(_ module: ModuleRecord) -> SectionFolder? {
        let owner = folderOwnership[module.id]
        return sectionFolders.first { $0.id == owner }
    }
    private func visibleFolderRoots(_ folder: SectionFolder, owners: [String: String]) -> Set<String> {
        let visible = Set(allModules.filter { !isUserHidden($0) }.map(\.id))
        let direct = Set(folder.sectionIDs).intersection(visible)
        return Set(direct.filter { id in
            var current = sectionLookup[id]?.parentSectionID
            var seen: Set<String> = [id]
            while let parent = current, seen.insert(parent).inserted, owners[parent] == folder.id {
                if direct.contains(parent) { return false }
                current = sectionLookup[parent]?.parentSectionID
            }
            return true
        })
    }
    var folderReviewCounts: [String: Int] {
        let identity = browseQuery
        if let cached = folderReviewCountsCache, cached.query == identity { return cached.counts }
        let ownership = folderOwnership
        var counts: [String: Int] = [:]
        for module in folderReviewModules where platformProgress(for: module).needsReview && !isUserHidden(module) {
            if let folderID = ownership[module.id] { counts[folderID, default: 0] += 1 }
        }
        folderReviewCountsCache = (identity, counts)
        return counts
    }
    // Default folder review includes loaded descendants. With browse criteria, use
    // exactly that scope so a compact count cannot acknowledge filtered-out designs.
    private var folderReviewModules: [ModuleRecord] {
        if hasSectionCriteria || filter != .all || selectedFileKey != nil || selectedPageID != nil || selectedSectionParentID != nil || showsUnfiledSections {
            return folderMatchingModules
        }
        return allModules
    }
    func folderPendingReviewIDs(_ folder: SectionFolder) -> [String] {
        guard sectionFolders.contains(where: { $0.id == folder.id }),
              selectedFolderID == nil || selectedFolderID == folder.id else { return [] }
        if isFolderOverview {
            guard visibleFolders.contains(where: { $0.id == folder.id }) else { return [] }
        } else {
            guard selectedFolderID == folder.id else { return [] }
        }
        let owners = folderOwnership
        return folderReviewModules.filter {
            owners[$0.id] == folder.id && !isUserHidden($0) && platformProgress(for: $0).needsReview
        }.map(\.id)
    }
    func folderReviewCount(_ folder: SectionFolder) -> Int { folderReviewCounts[folder.id, default: 0] }
    func showFolderReview(_ folder: SectionFolder) {
        selectFolder(folder.id)
        filter = .needsReview
    }
    var folderMatchingModules: [ModuleRecord] { filteredModules(ignoreStatus: isFolderOverview) }
    var visibleFolders: [SectionFolder] {
        guard isFolderOverview else { return [] }
        let identity = browseQuery
        if let cached = visibleFoldersCache, cached.query == identity { return cached.folders }
        let owners = folderOwnership
        let matchingIDs = Set(folderMatchingModules.compactMap { owners[$0.id] })
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let folders = sectionFolders.filter { folder in
            guard statusFilter == nil || folder.status == statusFilter else { return false }
            if !hasSectionCriteria { return true }
            let onlyFolderCriteria = platformFilter == nil && visibilityFilter == .all && prdAssociationFilter == .all && userEditFilter == .all
            return matchingIDs.contains(folder.id) || (onlyFolderCriteria && (term.isEmpty || folder.title.localizedCaseInsensitiveContains(term)))
        }
        // Local folders have their own persistent manual order. Section sorting
        // must not silently replace a folder order the user just dragged.
        visibleFoldersCache = (identity, folders)
        return folders
    }
    var modules: [ModuleRecord] {
        let identity = browseQuery
        if let cached = modulesCache, cached.query == identity { return cached.modules }
        let matching = matchingModules
        let result: [ModuleRecord]
        if isFolderOverview {
            let owners = folderOwnership
            result = matching.filter { owners[$0.id] == nil }
        } else { result = matching }
        modulesCache = (identity, result)
        return result
    }
    var matchingModules: [ModuleRecord] { filteredModules() }
    private func filteredModules(ignoreStatus: Bool = false) -> [ModuleRecord] {
        let identity = browseQuery
        if let cached = filteredModulesCache[ignoreStatus], cached.query == identity { return cached.modules }
        derivedDataCacheStatistics.filteredModulesBuilds += 1
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasSharedPRD = prdAttachments.contains { $0.isProjectWide }
        let linkedSections = Set(prdAttachments.flatMap(\.sectionIDs))
        let owners = folderOwnership
        let folderIDs = selectedFolder.map { visibleFolderRoots($0, owners: owners) }
        let folderTitles = Dictionary(sectionFolders.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        let matching = allModules.filter { m in
            // The project review entry must expose every loaded pending item
            // counted by its badge without changing persistent hidden records.
            // Folder review keeps its existing explicitly scoped visible queue.
            if filter == .hidden {
                guard excludedModuleIDs.contains(m.id) else { return false }
            } else if filter != .needsReview || hasFolderScope {
                guard !isUserHidden(m) else { return false }
            }
            if let selectedFolderID {
                guard hasSectionCriteria || filter != .all || selectedSectionParentID != nil ? owners[m.id] == selectedFolderID : folderIDs?.contains(m.id) == true else { return false }
            }
            guard !showsUnfiledSections || owners[m.id] == nil else { return false }
            guard selectedFileKey == nil || m.fileKey == selectedFileKey else { return false }
            guard selectedPageID == nil || m.pageID == selectedPageID else { return false }
            guard platformFilter == nil || platformTags(for: m).contains(platformFilter!) else { return false }
            guard ignoreStatus || statusFilter == nil || status(for: m) == statusFilter else { return false }
            guard visibilityFilter == .all || (visibilityFilter == .hidden ? m.isHidden : !m.isHidden) else { return false }
            guard userEditFilter.includes(progress(for: m), pendingNotes: settings.pendingNotes[m.id]) else { return false }
            let hasPRD = hasSharedPRD || linkedSections.contains(m.id)
            switch prdAssociationFilter {
            case .all: break
            case .linked: guard hasPRD else { return false }
            case .unlinked: guard !hasPRD else { return false }
            case .projectWide: guard hasSharedPRD else { return false }
            }
            // Search and focused work queues include nested sections. The default overview preserves hierarchy.
            if selectedSectionParentID != nil || (selectedFolderID == nil && term.isEmpty && filter == .all && platformFilter == nil && statusFilter == nil && visibilityFilter == .all && prdAssociationFilter == .all && userEditFilter == .all) {
                guard sectionLookup[m.id]?.parentSectionID == selectedSectionParentID else { return false }
            }
            guard term.isEmpty || displayTitle(for: m).localizedCaseInsensitiveContains(term) || progress(for: m).materialSummary.localizedCaseInsensitiveContains(term) || m.name.localizedCaseInsensitiveContains(term) || m.path.localizedCaseInsensitiveContains(term) || m.nodeID.contains(term) || owners[m.id].flatMap({ folderTitles[$0] })?.localizedCaseInsensitiveContains(term) == true else { return false }
            switch filter {
            case .all, .unclassified, .hidden: return true
            case .starred: return progress(for: m).starred
            case .needsReview: return platformProgress(for: m).needsReview
            case .notStarted: return status(for: m) == .notStarted
            case .inProgress: return status(for: m) == .inProgress
            case .done: return status(for: m) == .done
            }
        }
        let latest = sectionSort == .recentChanges
            ? Dictionary(state.changes.map { ("\($0.fileKey):\($0.nodeID)", $0.date) }, uniquingKeysWith: max) : [:]
        let statusOrder = WorkStatus.allCases
        let manualIDs = sectionSort == .manual ? (state.sectionOrganization?.orderedIDs(fallback: visualModuleIDs) ?? visualModuleIDs) : []
        let manualRank = Dictionary(manualIDs.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { a, _ in a })
        let result = matching.sorted { a, b in
            switch sectionSort {
            case .manual:
                let first = manualRank[a.id] ?? Int.max, second = manualRank[b.id] ?? Int.max
                if first != second { return first < second }
            case .visual:
                let first = visualOrder[a.id] ?? Int.max, second = visualOrder[b.id] ?? Int.max
                if first != second { return first < second }
            case .original: break
            case .name:
                let order = displayTitle(for: a).localizedStandardCompare(displayTitle(for: b))
                if order != .orderedSame { return order == .orderedAscending }
            case .recentChanges:
                let first = latest[a.id] ?? .distantPast, second = latest[b.id] ?? .distantPast
                if first != second { return first > second }
            case .status:
                let first = statusOrder.firstIndex(of: status(for: a)) ?? 0
                let second = statusOrder.firstIndex(of: status(for: b)) ?? 0
                if first != second { return first < second }
            }
            return (sourceOrder[a.id] ?? Int.max) < (sourceOrder[b.id] ?? Int.max)
        }
        filteredModulesCache[ignoreStatus] = (identity, result)
        return result
    }

    func presentAIOrganization(modules: [ModuleRecord], guidance: String = "", preselectAll: Bool = false) {
        organizationSession = AIOrganizationSession(projectID: selectedProjectID, items: organizationItems(for: Array(modules.prefix(20))), guidance: guidance, initiallySelectedIDs: preselectAll ? Set(modules.prefix(20).map(\.id)) : [])
        if modules.count > 20 { infoMessage = L10n.tr("本次候选为当前列表前 20 个分区。需要其他分区时请先筛选，或从分区详情打开 AI。", "This batch contains the first 20 sections in the current list. Filter the list or open AI from a section for other items.") }
    }

    func displayTitle(for module: ModuleRecord) -> String {
        let title = progress(for: module).localTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? module.name : title
    }

    func presentSectionInfoEditor(_ module: ModuleRecord) {
        sectionInfoEditor = makeSectionInfoEditRequest(for: module)
    }

    func makeSectionInfoEditRequest(for module: ModuleRecord) -> SectionInfoEditRequest? {
        guard !isBusy, !storageFailure, module.type == "SECTION",
              let current = allModules.first(where: { $0.id == module.id }), !selectedProjectID.isEmpty,
              state.snapshots[current.fileKey]?.nodes.contains(where: { $0.id == current.nodeID && $0.type == "SECTION" }) == true else { return nil }
        let value = progress(for: current)
        return SectionInfoEditRequest(moduleID: current.id, projectID: selectedProjectID,
            sourceTitle: current.name, localTitle: value.localTitle, materialSummary: value.materialSummary)
    }

    /// Developer-owned metadata only. A draft owns these two fields, not the whole
    /// progress record; status, notes, tags, and newer unrelated edits are retained.
    func saveSectionInfo(_ request: SectionInfoEditRequest, title: String, summary: String) async -> Bool {
        let values: (title: String, summary: String)
        do { values = try SectionInfoEditRequest.validated(title: title, summary: summary) }
        catch { errorMessage = error.localizedDescription; return false }
        guard selectedProjectID == request.projectID else {
            errorMessage = SectionInfoEditingError.projectChanged.localizedDescription; return false
        }
        await waitForLocalWrites()
        guard selectedProjectID == request.projectID else {
            errorMessage = SectionInfoEditingError.projectChanged.localizedDescription; return false
        }
        guard let module = allModules.first(where: { $0.id == request.moduleID }),
              state.snapshots[module.fileKey]?.nodes.contains(where: { $0.id == module.nodeID && $0.type == "SECTION" }) == true else {
            errorMessage = SectionInfoEditingError.unavailable.localizedDescription; return false
        }
        let current = progress(for: module)
        guard current.localTitle == request.localTitle, current.materialSummary == request.materialSummary else {
            errorMessage = SectionInfoEditingError.conflict.localizedDescription; return false
        }
        guard let context = beginLocalWrite(L10n.tr("保存分区资料…", "Saving section details…")) else { return false }
        defer { finishLocalWrite(context) }
        let saved = await update({ next in
            var value = next.progress[request.moduleID] ?? ModuleProgress()
            value.localTitle = values.title; value.materialSummary = values.summary
            next.progress[request.moduleID] = value
        }, context: context)
        if saved, matches(context) {
            if sectionInfoEditor?.id == request.id { sectionInfoEditor = nil }
            infoMessage = L10n.tr("分区标题与简介已保存。", "Section title and summary saved.")
        }
        return saved
    }

    func organizationItems(for modules: [ModuleRecord]) -> [AIOrganizationItem] {
        modules.filter { $0.type == "SECTION" }.map { module in
            let record = progress(for: module)
            var lines = ["Source title: " + module.name, "Page: " + module.pageName, "Snapshot digest: " + (sourceNode(fileKey: module.fileKey, nodeID: module.nodeID)?.subtreeHash ?? "unknown"), "This is a bounded text excerpt, not complete design or PRD content."]
            let group = sectionLookup[module.id]
            let roots = (group?.annotations ?? []) + (group?.screens ?? []) + (group?.looseNodes ?? [])
            let excerpt = AIOrganizationEvidence.extract(roots: roots) {
                sourceNode(fileKey: module.fileKey, nodeID: $0)
            }
            lines.append("Text sampling: \(excerpt.visitedNodes) nodes inspected; \(excerpt.includedTextBlocks) distinct text blocks included. \(excerpt.truncated ? "Limits reached; content omitted." : "Available text within these roots inspected; images and unexpanded instances are not interpreted.")")
            lines.append(excerpt.text)
            let documents = prdAttachments.filter { $0.removedAt == nil && $0.applies(to: module.id) }
            for document in documents.prefix(20) { lines.append("Associated PRD title only (body not supplied): " + document.title) }
            if excerpt.truncated || documents.count > 20 { lines.append("Evidence is a bounded excerpt; do not assume completeness.") }
            let joined = lines.joined(separator: "\n")
            let clipped = joined.unicodeScalars.count > 10_000
            let text = clipped
                ? String(String.UnicodeScalarView(joined.unicodeScalars.prefix(9_850))) + "\n[Final input limit reached: additional source content was omitted. Do not assume completeness.]"
                : joined
            return AIOrganizationItem(id: module.id, sourceTitle: module.name, localTitle: record.localTitle,
                summary: record.materialSummary, platformTags: record.platformTags, notes: notes(for: module), sourceText: text)
        }
    }

    func applyOrganization(_ suggestions: [AIOrganizationSuggestion], projectID: String, baseline: [AIOrganizationItem]) async -> Bool {
        guard selectedProjectID == projectID, !suggestions.isEmpty else {
            errorMessage = L10n.tr("项目已切换或没有选择建议，请重新打开整理预览。", "The project changed or no suggestions are selected. Reopen the review."); return false
        }
        await waitForLocalWrites()
        guard selectedProjectID == projectID, settings.pendingNotes.isEmpty,
              let context = beginLocalWrite(L10n.tr("保存已确认的 AI 整理…", "Saving reviewed AI changes…")) else { return false }
        defer { finishLocalWrite(context) }
        do {
            let ids = Set(baseline.map(\.id))
            let current = organizationItems(for: allModules.filter { ids.contains($0.id) })
            let patches = try AIOrganizationApplication.patches(suggestions: suggestions, baseline: baseline, current: current, progress: state.progress)
            let result = await update({ next in for (id, value) in patches { next.progress[id] = value } }, context: context)
            if result, matches(context) {
                lastAIChanges = (projectID, suggestions); aiUndoAvailable = true
                infoMessage = L10n.tr("已应用 \(suggestions.count) 项审核后的整理；可撤销本次整理。", "Applied \(suggestions.count) reviewed changes. You can undo this batch.")
            }
            return result
        } catch {
            errorMessage = error.localizedDescription; return false
        }
    }

    func undoAIOrganization() async {
        guard let batch = lastAIChanges, batch.projectID == selectedProjectID else { return }
        await waitForLocalWrites()
        guard batch.projectID == selectedProjectID, settings.pendingNotes.isEmpty,
              let context = beginLocalWrite(L10n.tr("撤销本次 AI 整理…", "Undoing AI changes…")) else { return }
        defer { finishLocalWrite(context) }
        do {
            let patches = try AIOrganizationApplication.undo(suggestions: batch.suggestions, progress: state.progress)
            if await update({ next in for (id, value) in patches { next.progress[id] = value } }, context: context), matches(context) {
                lastAIChanges = nil; aiUndoAvailable = false
                infoMessage = L10n.tr("本次 AI 整理已撤销。", "This AI organization batch was undone.")
            }
        } catch { errorMessage = error.localizedDescription }
    }

    func progress(for module: ModuleRecord) -> ModuleProgress { state.progress[module.id] ?? ModuleProgress() }
    func platformProgress(for module: ModuleRecord) -> PlatformProgress { progress(for: module).platforms[DevPlatform.general.rawValue] ?? PlatformProgress() }
    func status(for module: ModuleRecord) -> WorkStatus { platformProgress(for: module).status }

    func selectFile(_ key: String?) { selectedFolderID = nil; showsUnfiledSections = false; selectedFileKey = key; selectedPageID = nil; selectedSectionParentID = nil; showChanges = false; selectedModuleID = nil }
    func selectPage(_ pageID: String?, fileKey: String) { selectedFolderID = nil; showsUnfiledSections = false; selectedFileKey = fileKey; selectedPageID = pageID; selectedSectionParentID = nil; filter = .all; showChanges = false; selectedModuleID = nil }
    func clearError() { errorMessage = nil }
    func setStatus(_ status: WorkStatus, for module: ModuleRecord) {
        // A details window may show a child section outside the overview's current
        // filters. Its explicit single-item command remains valid; bulk gestures
        // still validate against only the current displayed list.
        guard moduleLookup[module.id] != nil else { return }
        performSectionBatch(.status(status), ids: [module.id], explicitSingleID: module.id)
    }
    private var notesEditingSessions: [String: NotesEditingSession] = [:]
    func notesEditingSession(for module: ModuleRecord, projectID: String) -> NotesEditingSession {
        let key = projectID + ":" + module.id
        if let session = notesEditingSessions[key] { session.refresh(notes: notes(for: module)); return session }
        let session = NotesEditingSession(notes: notes(for: module))
        notesEditingSessions[key] = session
        return session
    }
    func notes(for module: ModuleRecord) -> String { settings.pendingNotes[module.id] ?? progress(for: module).notes }
    @discardableResult
    func setNotes(_ text: String, for module: ModuleRecord) -> Bool {
        // Persist small drafts separately while a detached snapshot write is in flight.
        // They are replayed after synchronization (or on the next launch), never into another project.
        guard !storageFailure, !loadingSettings else { return false }
        let previous = settings.pendingNotes
        settings.pendingNotes[module.id] = text
        guard saveSettings() else { settings.pendingNotes = previous; return false }
        notesFlushRetryBlocked = false
        if !isBusy { flushPendingNotes() }
        infoMessage = L10n.tr("备注草稿已保存到本机，后台合并完成后更新开发记录。", "Note draft saved locally. Progress records will update after the background merge.")
        return true
    }
    private func flushPendingNotes() {
        guard started, !isBusy, !loadingSettings, !storageFailure, !notesFlushInFlight,
              !notesFlushRetryBlocked, !settings.pendingNotes.isEmpty,
              let context = beginLocalWrite(L10n.tr("保存备注到工作台…", "Saving notes to workspace…")) else { return }
        let drafts = settings.pendingNotes
        notesFlushInFlight = true
        workspaceWriteTask = Task {
            defer { notesFlushInFlight = false; finishLocalWrite(context) }
            let saved = await update({ next in
                for (id, text) in drafts { next.setNotes(moduleID: id, notes: text) }
            }, context: context)
            guard matches(context) else { return }
            guard saved else {
                notesFlushRetryBlocked = true // Keep drafts, but do not spin on an unwritable disk.
                errorMessage = L10n.tr("备注草稿已保留，暂未合并到工作台。\n\(errorMessage ?? "请稍后重试。")", "The note draft is retained but has not been merged into the workspace.\n\(errorMessage ?? "Please try again later.")")
                return
            }
            let previous = settings.pendingNotes
            for (id, text) in drafts where settings.pendingNotes[id] == text {
                settings.pendingNotes.removeValue(forKey: id)
            }
            if saveSettings() {
                infoMessage = settings.pendingNotes.isEmpty ? L10n.tr("备注已保存到本机工作台。", "Notes saved to the local workspace.") : L10n.tr("本批备注已保存，新的草稿将继续合并。", "This batch of notes was saved. New drafts will continue merging.")
            } else {
                settings.pendingNotes = previous
                notesFlushRetryBlocked = true
                infoMessage = L10n.tr("备注已写入工作台；草稿副本仍保留，未能完成清理。", "Notes were written to the workspace. Draft copies remain because cleanup did not finish.")
            }
        }
    }
    func toggleStar(_ module: ModuleRecord) {
        scheduleUpdate(L10n.tr("保存关注状态…", "Saving star status…"), mutation: { $0.toggleStar(moduleID: module.id) })
    }
    func acknowledge(_ module: ModuleRecord, needsWork: Bool) {
        performSectionBatch(.acknowledge(needsWork: needsWork), ids: [module.id], explicitSingleID: module.id)
    }
    func acknowledgeRemoval(_ change: DesignChange) {
        guard canAcknowledgeRemoval(change) else { return }
        scheduleUpdate(L10n.tr("保存来源移除复核…", "Saving source removal review…"), mutation: { $0.acknowledge(moduleID: "\(change.fileKey):\(change.nodeID)", platform: .general, needsWork: false) }, onSuccess: {
            self.infoMessage = L10n.tr("已确认来源移除；原有开发状态和备注仍保留。", "Source removal confirmed. Existing progress and notes are retained.")
        })
    }
    func canAcknowledgeRemoval(_ change: DesignChange) -> Bool { removedReviewChanges.contains { $0.id == change.id } }
    func openSource(_ module: ModuleRecord) { NSWorkspace.shared.open(module.sourceURL) }

    func sectionGroup(for module: ModuleRecord) -> SectionGroup? { sectionLookup[module.id] }
    func groupForID(_ id: String) -> SectionGroup? { sectionLookup[id] }
    func isUserHidden(_ module: ModuleRecord) -> Bool {
        var id: String? = module.id, visited: Set<String> = []
        while let current = id, visited.insert(current).inserted {
            if excludedModuleIDs.contains(current) { return true }
            id = sectionLookup[current]?.parentSectionID
        }
        return false
    }
    func childSections(for module: ModuleRecord) -> [ModuleRecord] {
        (sectionLookup[module.id]?.childSectionIDs ?? []).compactMap { moduleLookup[$0] }.filter { !isUserHidden($0) }.sorted {
            (visualOrder[$0.id] ?? Int.max) < (visualOrder[$1.id] ?? Int.max)
        }
    }
    func openSection(_ module: ModuleRecord) { selectedModuleID = module.id }
    func browsableChildSections(for module: ModuleRecord) -> [ModuleRecord] {
        let children = childSections(for: module)
        guard selectedFolderID != nil || showsUnfiledSections else { return children }
        let owners = folderOwnership
        if let selectedFolderID { return children.filter { owners[$0.id] == selectedFolderID } }
        if showsUnfiledSections { return children.filter { owners[$0.id] == nil } }
        return children
    }
    func enterSection(_ module: ModuleRecord) {
        selectedSectionParentID = module.id; selectedModuleID = nil
        query = ""; platformFilter = nil; statusFilter = nil
        visibilityFilter = .all; prdAssociationFilter = .all; userEditFilter = .all
        filter = .all; showChanges = false
    }
    func leaveSection() {
        if let current = selectedSectionParentID, selectedFolder?.sectionIDs.contains(current) == true { selectedSectionParentID = nil }
        else { selectedSectionParentID = selectedSectionParentID.flatMap { sectionLookup[$0]?.parentSectionID } }
        selectedModuleID = nil
    }
    var canNavigateUp: Bool { selectedSectionParentID != nil || hasFolderScope }
    func navigateUp() {
        guard !isBusy else { return }
        if selectedSectionParentID != nil { leaveSection() }
        else if hasFolderScope { selectFolder(nil, preservingFilters: true) }
    }

    func platformTags(for module: ModuleRecord) -> [String] { progress(for: module).platformTags }
    func togglePlatformTag(_ tag: String, for module: ModuleRecord) {
        guard DevPlatform.tagCases.contains(where: { $0.rawValue == tag }) else { return }
        var tags = platformTags(for: module)
        if tags.contains(tag) { tags.removeAll { $0 == tag } } else { tags.append(tag) }
        let savedTags = tags
        scheduleUpdate(L10n.tr("保存平台标签…", "Saving platform tags…"), mutation: { $0.setPlatformTags(moduleID: module.id, tags: savedTags) })
    }
    func orderedModules(status: WorkStatus) -> [ModuleRecord] {
        orderedModules(modules, status: status)
    }
    func orderedModules(_ modules: [ModuleRecord], status: WorkStatus) -> [ModuleRecord] {
        let items = modules.filter { self.status(for: $0) == status }
        let layout = state.sectionOrganization?.boardLayout ?? settings.boardLayout
        let rank = Dictionary(layout.orderedIDs(for: status).enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { a, _ in a })
        return items.sorted {
            let a = rank[$0.id] ?? Int.max, b = rank[$1.id] ?? Int.max
            return a == b ? (visualOrder[$0.id] ?? Int.max) < (visualOrder[$1.id] ?? Int.max) : a < b
        }
    }
    func moveModule(id: String, to status: WorkStatus, beforeID: String?) {
        moveModules(ids: [id], to: status, beforeID: beforeID)
    }

    private var visualModuleIDs: [String] {
        // The source cache already establishes this order off the main thread.
        allModules.map(\.id)
    }

    /// Selection commands remain restricted to the current visible list.
    func pendingReviewIDs(in ids: [String]) -> [String] {
        var seen: Set<String> = []
        return ids.filter { moduleLookup[$0] != nil && state.progress[$0]?.platforms[DevPlatform.general.rawValue]?.needsReview == true && seen.insert($0).inserted }
    }
    func batchAcknowledge(ids: [String], needsWork: Bool) {
        performSectionBatch(.acknowledge(needsWork: needsWork), ids: ids)
    }
    func acknowledgeFolder(_ folder: SectionFolder, needsWork: Bool) {
        let ids = folderPendingReviewIDs(folder)
        performSectionBatch(.acknowledge(needsWork: needsWork), ids: ids, explicitReviewIDs: ids)
    }
    func batchSetStatus(ids: [String], status: WorkStatus) { performSectionBatch(.status(status), ids: ids) }
    func batchSetStarred(ids: [String], starred: Bool) { performSectionBatch(.starred(starred), ids: ids) }
    func batchSetPlatformTag(ids: [String], tag: String, enabled: Bool) { performSectionBatch(.platformTag(tag, enabled), ids: ids) }
    func reorderModules(ids: [String], beforeID: String?) { performSectionBatch(.reorder(beforeID: beforeID), ids: ids, changeToManual: true) }
    func moveModules(ids: [String], to status: WorkStatus, beforeID: String?) { performSectionBatch(.move(status, beforeID: beforeID), ids: ids) }

    private func performSectionBatch(_ operation: SectionBatchOperation, ids: [String], changeToManual: Bool = false, explicitSingleID: String? = nil, explicitReviewIDs: [String]? = nil) {
        let visibleIDs: [String]
        if let explicitSingleID { visibleIDs = moduleLookup[explicitSingleID] == nil ? [] : [explicitSingleID] }
        else if let explicitReviewIDs, case .acknowledge = operation { visibleIDs = explicitReviewIDs }
        else if case .move = operation {
            let displayed = modules
            visibleIDs = WorkStatus.allCases.flatMap { orderedModules(displayed, status: $0).map(\.id) }
        }
        else { visibleIDs = modules.map(\.id) }
        let requested = Set(ids)
        let candidates = visibleIDs.filter { requested.contains($0) }
        let selected: [String]
        if case .acknowledge = operation { selected = pendingReviewIDs(in: candidates) }
        else { selected = candidates }
        guard !selected.isEmpty,
              let context = beginLocalWrite(L10n.tr("保存 \(selected.count) 个分区…", "Saving \(selected.count) sections…")) else { return }
        let previous = state, disk = store, fallbackOrder = visualModuleIDs, legacyBoard = settings.boardLayout
        let previousSort = sectionSort, previousSortSetting = settings.sectionSort
        workspaceWriteTask = Task {
            defer { finishLocalWrite(context) }
            do {
                let result = try await Self.background { () -> (WorkspaceState, SectionBatchUndo?) in
                    var next = previous
                    let undo = try SectionBatchOrganization.apply(operation, ids: selected, visibleIDs: visibleIDs,
                                                                  fallbackOrder: fallbackOrder, legacyBoard: legacyBoard, to: &next)
                    guard undo != nil else { return (previous, nil) }
                    try Task.checkCancellation()
                    try disk.save(next)
                    return (next, undo)
                }
                guard matches(context) else { return }
                guard let undo = result.1 else { infoMessage = L10n.tr("所选分区已是当前设置。", "The selected sections already use these settings."); return }
                state = result.0
                if changeToManual { sectionSort = .manual }
                lastSectionBatch = (context.projectID, undo, previousSort, previousSortSetting, changeToManual)
                sectionBatchUndoAvailable = true
                refreshDockBadge()
                activityText = L10n.tr("本地记录已保存", "Local records saved")
                infoMessage = L10n.tr("已更新 \(selected.count) 个分区，可撤销本次操作。", "Updated \(selected.count) sections. You can undo this operation.")
            } catch {
                guard matches(context) else { return }
                errorMessage = L10n.tr("批量操作未完成，原记录已保留。\n\(error.localizedDescription)", "Batch operation failed. Original records are retained.\n\(error.localizedDescription)")
            }
        }
    }

    func undoSectionBatch() {
        guard let batch = lastSectionBatch, batch.projectID == selectedProjectID,
              let context = beginLocalWrite(L10n.tr("撤销本次分区操作…", "Undoing section operation…")) else { return }
        let previous = state, disk = store
        workspaceWriteTask = Task {
            defer { finishLocalWrite(context) }
            do {
                let next = try await Self.background {
                    var next = previous
                    try SectionBatchOrganization.undo(batch.undo, in: &next)
                    try Task.checkCancellation()
                    try disk.save(next)
                    return next
                }
                guard matches(context) else { return }
                state = next
                if batch.changedSort && sectionSort == .manual {
                    suppressSectionSortPersistence = true
                    sectionSort = batch.previousSort
                    suppressSectionSortPersistence = false
                    let previous = settings.sectionSort
                    settings.sectionSort = batch.previousSortSetting
                    if !saveSettings() { settings.sectionSort = previous }
                }
                lastSectionBatch = nil; sectionBatchUndoAvailable = false
                refreshDockBadge()
                activityText = L10n.tr("本次分区操作已撤销", "Section operation undone")
                infoMessage = L10n.tr("已恢复这次操作前的本地记录。", "Local records were restored to before this operation.")
            } catch {
                guard matches(context) else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    private func beginLocalWrite(_ message: String) -> LocalWriteContext? {
        guard !isBusy, !loadingSettings else { infoMessage = L10n.tr("当前操作完成后即可继续管理。", "You can continue managing after the current operation finishes."); return nil }
        guard !storageFailure else { errorMessage = L10n.tr("本地工作台读取失败，已保护原文件。请先恢复备份。", "Local workspace read failed. The original file is protected; restore a backup first."); return nil }
        let context = LocalWriteContext(id: UUID(), generation: workspaceGeneration, projectID: selectedProjectID, directory: directory)
        workspaceWriteID = context.id
        isBusy = true // Acquire before creating a Task, so rapid UI actions cannot capture the same old state.
        activityText = message
        errorMessage = nil
        infoMessage = nil
        return context
    }

    private func matches(_ context: LocalWriteContext) -> Bool {
        workspaceWriteID == context.id && workspaceGeneration == context.generation &&
            selectedProjectID == context.projectID && directory == context.directory
    }

    private func finishLocalWrite(_ context: LocalWriteContext) {
        guard workspaceWriteID == context.id else { return }
        workspaceWriteID = nil
        workspaceWriteTask = nil
        isBusy = false
    }

    private func scheduleUpdate(_ message: String, mutation: @escaping @Sendable (inout WorkspaceState) -> Void, onSuccess: (() -> Void)? = nil) {
        guard let context = beginLocalWrite(message) else { return }
        workspaceWriteTask = Task {
            defer { finishLocalWrite(context) }
            if await update(mutation, context: context), matches(context) { onSuccess?() }
        }
    }

    /// Test/coordination hook: waits for both the current save and any subsequent draft merge.
    func waitForLocalWrites() async {
        while let task = workspaceWriteTask { await task.value }
    }

    @discardableResult
    private func update(_ mutation: @escaping @Sendable (inout WorkspaceState) -> Void, context: LocalWriteContext) async -> Bool {
        guard matches(context), isBusy, !storageFailure else { return false }
        let previous = state
        let disk = store
        do {
            let next = try await Self.background {
                var next = previous
                mutation(&next)
                try Task.checkCancellation()
                try disk.save(next)
                // No cancellation check after the atomic save: publish exactly what reached disk.
                return next
            }
            guard matches(context) else { return false }
            state = next
            refreshDockBadge()
            activityText = L10n.tr("本地记录已保存", "Local records saved")
            return true
        } catch {
            guard matches(context) else { return false }
            activityText = L10n.tr("本地保存未完成", "Local save did not finish")
            errorMessage = L10n.tr("保存失败，改动未写入。\n\(error.localizedDescription)", "Save failed; changes were not written.\n\(error.localizedDescription)")
            return false
        }
    }

    nonisolated private static func makeModuleCaches(_ state: WorkspaceState) -> ModuleCaches {
        let sources = state.snapshots.values.sorted(by: fileOrder)
        let catalogs = sources.map { ($0, SectionCatalog(snapshot: $0)) }
        let groups = catalogs.flatMap { $0.1.groups }
        var caches = ModuleCaches()
        caches.sectionLookup = Dictionary(groups.map { ($0.module.id, $0) }, uniquingKeysWith: { a, _ in a })
        caches.allModules = groups.map(\.module).sorted { ($0.pageName, $0.name, $0.nodeID) < ($1.pageName, $1.name, $1.nodeID) }
        caches.unclassifiedModules = state.unclassifiedRecords
        caches.moduleLookup = Dictionary(caches.allModules.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        caches.looseSourceGroups = catalogs.flatMap { snapshot, catalog in
            snapshot.pages.compactMap { page in
                let nodes = VisualOrder.sorted(catalog.looseByPage[page.id] ?? [])
                return nodes.isEmpty ? nil : LooseSourceGroup(id: "\(snapshot.fileKey):\(page.id)", fileKey: snapshot.fileKey, pageID: page.id, pageName: page.name, nodes: nodes)
            }
        }
        let count = sources.reduce(0) { $0 + $1.nodes.count }
        caches.nodeLookup.reserveCapacity(count)
        caches.sourceOrder.reserveCapacity(count)
        var offset = 0
        for source in sources {
            for node in source.nodes {
                let key = "\(source.fileKey):\(node.id)"
                if caches.nodeLookup[key] == nil {
                    caches.nodeLookup[key] = node
                    caches.sourceOrder[key] = offset
                }
                offset += 1
            }
        }
        // Rank only section candidates, once per snapshot rebuild, off the main thread.
        // Figma pages have independent coordinate spaces; nested sections stay under
        // their parent, even when a search also includes descendants.
        for (source, catalog) in catalogs {
            let byPage = Dictionary(grouping: catalog.groups, by: { $0.module.pageID })
            func siblingOrder(_ ids: [String]) -> [String] {
                let nodes = ids.compactMap { caches.moduleLookup[$0] }.compactMap {
                    caches.nodeLookup["\($0.fileKey):\($0.nodeID)"]
                }
                let ordered = VisualOrder.sorted(nodes).map { "\(source.fileKey):\($0.id)" }
                let known = Set(ordered)
                return ordered + ids.filter { !known.contains($0) }
            }
            for page in source.pages {
                let pageGroups = byPage[page.id] ?? []
                var pending = Array(siblingOrder(pageGroups.filter { $0.parentSectionID == nil }.map(\.id)).reversed())
                var visited: Set<String> = []
                while let id = pending.popLast() {
                    guard visited.insert(id).inserted else { continue }
                    caches.visualOrder[id] = caches.visualOrder.count
                    let children = caches.sectionLookup[id]?.childSectionIDs ?? []
                    pending.append(contentsOf: siblingOrder(children).reversed())
                }
                for group in pageGroups where caches.visualOrder[group.id] == nil {
                    caches.visualOrder[group.id] = caches.visualOrder.count
                }
            }
        }
        let visualRanks = caches.visualOrder
        caches.allModules.sort { (visualRanks[$0.id] ?? Int.max) < (visualRanks[$1.id] ?? Int.max) }
        return caches
    }

    private func applyModuleCaches(_ caches: ModuleCaches) {
        sectionLookup = caches.sectionLookup
        allModules = caches.allModules
        unclassifiedModules = caches.unclassifiedModules
        moduleLookup = caches.moduleLookup
        looseSourceGroups = caches.looseSourceGroups
        let previewKeys = Set(previewImages.keys).union(previewMessages.keys).union(previewLoading).union(previewQueue.keys)
        for key in previewKeys {
            let sourceKey = previewIdentities[key]?.sourceKey ?? key
            guard nodeLookup[sourceKey]?.subtreeHash != caches.nodeLookup[sourceKey]?.subtreeHash else { continue }
            previewMemoryBudget.remove(key)
            previewImages.removeValue(forKey: key); previewMessages.removeValue(forKey: key)
            previewLoading.remove(key); previewLoadingVersions.removeValue(forKey: key); previewLoadingBases.removeValue(forKey: key)
            previewQueue.removeValue(forKey: key)
        }
        nodeLookup = caches.nodeLookup
        sourceOrder = caches.sourceOrder
        visualOrder = caches.visualOrder
        settings.boardLayout.reconcile(statusByID: Dictionary(allModules.map { ($0.id, status(for: $0)) }, uniquingKeysWith: { a, _ in a }), preferredOrder: allModules.map(\.id))
        if let id = selectedModuleID, moduleLookup[id] == nil { selectedModuleID = nil }
    }

    private func rebuildModules() async {
        let snapshotState = state
        let generation = workspaceGeneration
        let projectID = selectedProjectID
        let projectDirectory = directory
        let buildID = UUID()
        cacheBuildID = buildID
        activityText = L10n.tr("整理分区与来源索引…", "Organizing sections and source index…")
        // A preceding atomic save may already have completed. Finish its caches even if the
        // import was cancelled, so the visible graph remains consistent with the saved state.
        let caches = await Task.detached(priority: .userInitiated) { Self.makeModuleCaches(snapshotState) }.value
        guard workspaceGeneration == generation, selectedProjectID == projectID,
              directory == projectDirectory, cacheBuildID == buildID else { return }
        applyModuleCaches(caches)
    }

    var oauthConfiguration: FigmaOAuthConfiguration? {
        try? FigmaOAuthDeployment.configuration(values: Bundle.main.infoDictionary ?? [:])
    }
    var webSignInAvailable: Bool { oauthConfiguration != nil && !offlineTest }
    var webSignInSetupMessage: String {
        if let configuration = oauthConfiguration {
            return configuration.appKind == .publicApp
                ? L10n.tr("浏览器授权后可读取文件链接。整项目目录需使用个人令牌或团队私有授权。", "Browser authorization supports file links. Full project directories require a personal token or private team authorization.")
                : L10n.tr("团队私有授权：可读取有权限的文件；目录读取还需 folders:read。", "Private team authorization can read accessible files. Directory discovery also requires folders:read.")
        }
        return L10n.tr("此安装包尚未接入网页登录服务：缺少已登记的 OAuth 应用、HTTPS 回调与安全换票服务。不是确认钥匙串就能启用。当前可使用下方 PAT。", "Browser sign-in is not configured in this build: a registered OAuth app, HTTPS callback and secure exchange service are missing. Keychain confirmation alone cannot enable it. You can use a PAT below.")
    }
    var currentAuthenticationTitle: String {
        preferences.useFigmaWebSignIn ? L10n.tr("网页登录 OAuth", "Browser sign-in · OAuth") : L10n.tr("个人访问令牌 PAT", "Personal access token · PAT")
    }

    func connect(token: String) async -> Bool {
        guard !isBusy else { return false }
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { errorMessage = L10n.tr("请输入 Figma 个人访问 Token。", "Enter a Figma personal access token."); return false }
        isBusy = true; cancelPendingPreviews()
        let id = UUID(); credentialReadID = id; checkingSavedCredential = false
        activityText = L10n.tr("验证 Figma 只读连接…", "Verifying the read-only Figma connection…")
        defer { isBusy = false }
        do {
            let user = try await api.validateAuthentication(.personalAccessToken(value))
            let credentialStore = credentials
            try await Self.background { try credentialStore.save(value) }
            try await authenticationSession.configurePAT(token: value)
            await oauthVault.select(generation: id)
            sessionToken = value; credentialNeedsUnlock = false
            preferences.useFigmaWebSignIn = false; savePreferences()
            hasCredential = true; connectedUser = user.handle; previewMessages = [:]
            activityText = L10n.tr("Figma 已连接", "Figma connected")
            infoMessage = L10n.tr("连接成功，凭据保存在 macOS 钥匙串中。", "Connected. Credentials are saved in macOS Keychain.")
            resumePendingImport()
            return true
        } catch { errorMessage = error.localizedDescription; activityText = L10n.tr("连接失败，可重试", "Connection failed; retry available"); return false }
    }

    func beginWebSignIn() {
        guard !isBusy, webSignInTask == nil else { return }
        webSignInTask = Task { [weak self] in await self?.performWebSignIn() }
    }

    private func performWebSignIn() async {
        guard let configuration = oauthConfiguration, !offlineTest else {
            errorMessage = webSignInSetupMessage; webSignInTask = nil; return
        }
        isBusy = true; webSignInBusy = true; errorMessage = nil; cancelPendingPreviews()
        let id = UUID(); credentialReadID = id; checkingSavedCredential = false
        defer { isBusy = false; webSignInBusy = false; webSignInCommitting = false; webSignInTask = nil }
        do {
            let attempt = try FigmaOAuthAttempt(configuration: configuration)
            webSignInStatus = L10n.tr("请在系统浏览器中完成 Figma 授权…", "Complete Figma authorization in your system browser…")
            activityText = webSignInStatus
            let callback = try await browserSignIn.authenticate(attempt)
            try Task.checkCancellation()
            let ticket = try attempt.validateCallback(callback)
            webSignInStatus = L10n.tr("正在安全验证登录…", "Securely verifying sign-in…"); activityText = webSignInStatus
            let broker = FigmaOAuthBrokerClient(configuration: configuration)
            let tokens = try await broker.exchange(ticket: ticket, attempt: attempt)
            try Task.checkCancellation()
            let user = try await api.validateAuthentication(.oauth(accessToken: tokens.accessToken, appKind: configuration.appKind))
            try Task.checkCancellation()
            // Keychain replacement is the commit boundary. Cancellation before it preserves
            // the previous connection; once persistence starts the UI no longer offers cancel.
            webSignInCommitting = true
            webSignInStatus = L10n.tr("正在保存已验证的授权…", "Saving verified authorization…"); activityText = webSignInStatus
            try await oauthVault.replace(FigmaOAuthCredentialRecord(tokens: tokens, configuration: configuration), generation: id)
            try await configureOAuthSession(tokens: tokens, configuration: configuration, generation: id)
            preferences.useFigmaWebSignIn = true; savePreferences()
            sessionToken = "oauth-session"; credentialNeedsUnlock = false
            hasCredential = true; connectedUser = user.handle; previewMessages = [:]
            activityText = L10n.tr("Figma 网页登录已连接", "Figma browser sign-in connected"); webSignInStatus = L10n.tr("授权已保存", "Authorization saved")
            infoMessage = configuration.appKind == .publicApp
                ? L10n.tr("网页登录成功，可导入 Figma 文件链接；整个目录请使用 PAT 或团队私有授权。", "Browser sign-in succeeded. Import Figma file links; full directories require a PAT or private team authorization.")
                : L10n.tr("网页登录成功，可粘贴有访问权的文件或团队目录链接。", "Browser sign-in succeeded. Paste an accessible file or team directory link.")
            connectionPresented = false
            resumePendingImport()
        } catch is CancellationError {
            activityText = L10n.tr("已取消网页登录", "Browser sign-in cancelled"); webSignInStatus = L10n.tr("已取消，现有授权与本地数据保留。", "Cancelled. Existing authorization and local data are retained.")
        } catch {
            errorMessage = error.localizedDescription
            activityText = L10n.tr("网页登录未完成", "Browser sign-in did not finish"); webSignInStatus = L10n.tr("未完成，可重试。", "Not completed; retry available.")
        }
    }

    func cancelWebSignIn() {
        guard !webSignInCommitting else { return }
        webSignInTask?.cancel()
        browserSignIn.cancel()
    }

    private func configureOAuthSession(tokens: FigmaOAuthTokens, configuration: FigmaOAuthConfiguration, generation: UUID) async throws {
        let vault = oauthVault, broker = FigmaOAuthBrokerClient(configuration: configuration)
        try await authenticationSession.configureOAuth(tokens: tokens, appKind: configuration.appKind) { oldTokens in
            let updated = try await broker.refresh(refreshToken: oldTokens.refreshToken)
            try Task.checkCancellation()
            try await vault.save(FigmaOAuthCredentialRecord(tokens: updated, configuration: configuration), generation: generation)
            return updated
        }
    }

    private func resumePendingImport() {
        if let link = pendingImport {
            pendingImport = nil
            Task { await importURL(link) }
        }
    }

    func unlockSavedCredential() async -> Bool {
        guard !isBusy, !offlineTest else { return false }
        isBusy = true; errorMessage = nil; cancelPendingPreviews()
        let id = UUID(); credentialReadID = id; checkingSavedCredential = false
        activityText = L10n.tr("请在 macOS 系统窗口确认已有 Figma 授权…", "Confirm existing Figma access in the macOS system window…")
        defer { isBusy = false }
        do {
            let user: FigmaUser
            if preferences.useFigmaWebSignIn {
                guard let configuration = oauthConfiguration else { throw FigmaOAuthPersistenceError.invalidDeployment }
                guard let record = try await oauthVault.read(allowInteraction: true) else {
                    credentialNeedsUnlock = false; infoMessage = L10n.tr("没有找到已保存的网页授权，请重新登录。", "No saved browser authorization found. Sign in again."); return false
                }
                var tokens = try record.validated(for: configuration)
                let requiresRefresh = tokens.expiresAt.timeIntervalSinceNow <= 60
                if requiresRefresh {
                    tokens = try await FigmaOAuthBrokerClient(configuration: configuration).refresh(refreshToken: tokens.refreshToken)
                }
                user = try await api.validateAuthentication(.oauth(accessToken: tokens.accessToken, appKind: configuration.appKind))
                if requiresRefresh {
                    try await oauthVault.replace(FigmaOAuthCredentialRecord(tokens: tokens, configuration: configuration), generation: id)
                } else { await oauthVault.select(generation: id) }
                try await configureOAuthSession(tokens: tokens, configuration: configuration, generation: id)
                sessionToken = "oauth-session"
            } else {
                let credentialStore = credentials
                guard let value = try await Self.background({ try credentialStore.read(allowInteraction: true) }) else {
                    credentialNeedsUnlock = false; infoMessage = L10n.tr("没有找到已保存的授权，请输入新的 PAT。", "No saved authorization found. Enter a new PAT."); return false
                }
                user = try await api.validateAuthentication(.personalAccessToken(value))
                try await authenticationSession.configurePAT(token: value)
                await oauthVault.select(generation: id)
                sessionToken = value
            }
            credentialNeedsUnlock = false; hasCredential = true; connectedUser = user.handle; previewMessages = [:]
            activityText = L10n.tr("Figma 授权已恢复", "Figma authorization restored"); infoMessage = L10n.tr("已有授权已确认。", "Existing authorization confirmed.")
            resumePendingImport()
            return true
        } catch { errorMessage = error.localizedDescription; activityText = L10n.tr("授权未完成，本地内容仍可使用", "Authorization did not finish; local content remains available"); return false }
    }

    func disconnect() async {
        guard !isBusy else { return }
        isBusy = true; cancelPendingPreviews()
        let id = UUID(); credentialReadID = id; checkingSavedCredential = false
        defer { isBusy = false }
        do {
            if preferences.useFigmaWebSignIn { try await oauthVault.removeAndInvalidate(nextGeneration: id) }
            else {
                let credentialStore = credentials
                try await Self.background { try credentialStore.delete() }
            }
            await authenticationSession.clear()
            sessionToken = nil; credentialNeedsUnlock = false
            hasCredential = false; connectedUser = nil; automaticSync = false
            infoMessage = L10n.tr("已移除当前方式的本机授权，设计和进度保留。网页授权可另在 Figma 账号设置中撤销。", "Local authorization for the selected method was removed. Designs and progress are retained. Browser authorization can also be revoked in Figma account settings.")
        } catch { errorMessage = error.localizedDescription }
    }

    private func tokenForSync(allowAuthorizationPrompt: Bool = true) throws -> String? {
        guard !offlineTest else { return nil }
        if credentialNeedsUnlock { if allowAuthorizationPrompt { connectionPresented = true }; return nil }
        // With the configured authentication provider this is only a presence marker;
        // every HTTP request obtains its current PAT/Bearer header from the session actor.
        return sessionToken
    }

    private func checkSavedCredentialInBackground() {
        let id = UUID(), credentialStore = credentials
        credentialReadID = id; checkingSavedCredential = true
        Task { [weak self] in
            guard let self, self.credentialReadID == id else { return }
            defer { if self.credentialReadID == id { self.checkingSavedCredential = false } }
            do {
                await self.oauthVault.select(generation: id)
                if self.preferences.useFigmaWebSignIn {
                    guard let configuration = self.oauthConfiguration else { throw FigmaOAuthPersistenceError.invalidDeployment }
                    let record = try await self.oauthVault.read()
                    guard self.credentialReadID == id else { return }
                    if let record {
                        let tokens = try record.validated(for: configuration)
                        try await self.configureOAuthSession(tokens: tokens, configuration: configuration, generation: id)
                        guard self.credentialReadID == id else { return }
                        self.sessionToken = "oauth-session"; self.hasCredential = true
                    }
                } else {
                    let value = try await Self.background { try credentialStore.read() }
                    guard self.credentialReadID == id else { return }
                    if let value { try await self.authenticationSession.configurePAT(token: value) }
                    guard self.credentialReadID == id else { return }
                    self.sessionToken = value; self.hasCredential = value != nil
                }
                self.credentialNeedsUnlock = false
            } catch {
                guard self.credentialReadID == id else { return }
                self.credentialNeedsUnlock = error as? CredentialStoreError == .interactionRequired
                self.infoMessage = self.credentialNeedsUnlock
                    ? L10n.tr("已有 Figma 授权需要系统确认。可先浏览本地内容，需要联网时点击「确认 Figma 授权」。", "Existing Figma authorization needs system confirmation. Browse local content first, then click Confirm Figma access when a network connection is needed.")
                    : L10n.tr("暂时无法恢复 Figma 授权：\(error.localizedDescription) 本地内容仍可使用。", "Could not restore Figma authorization: \(error.localizedDescription) Local content remains available.")
            }
        }
    }

    func importURL(_ input: String) async {
        guard !isBusy, !storageFailure else { return }
        let link = input.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let location = try FigmaLocation.parse(link)
            guard let token = try tokenForSync() else { pendingImport = link; connectionPresented = true; return }
            isBusy = true; errorMessage = nil; activityText = L10n.tr("读取可选文件目录…", "Reading available file directory…")
            defer { isBusy = false }
            let files = try await api.files(in: location, token: token)
            guard !files.isEmpty else { infoMessage = L10n.tr("此来源没有可读取的文件。", "This source has no accessible files."); return }
            var outlines: [FileFocusOutline] = []
            for file in files {
                if let cached = settings.focusOutlines[file.key] { outlines.append(cached) }
                else if files.count == 1 {
                    activityText = L10n.tr("读取页面与直属分区目录…", "Reading pages and direct section directory…")
                    outlines.append(try await FigmaFileLoader.discover(key: file.key, token: token, api: api))
                } else {
                    outlines.append(FileFocusOutline(fileKey: file.key, name: file.name, version: "", pages: []))
                }
            }
            focusOutlines = outlines; focusSourceLink = link; focusIsNewImport = true
            focusDraftScopes = Dictionary(uniqueKeysWithValues: outlines.map {
                ($0.fileKey, settings.focusScopes[$0.fileKey] ?? state.snapshots[$0.fileKey]?.focusScope ?? .selected(pageIDs: [], rootIDs: []))
            })
            importPresented = false
            try? await Task.sleep(for: .milliseconds(250))
            focusPresented = true; activityText = L10n.tr("选择项目需要的设计范围", "Choose the design scope for this project")
        } catch { errorMessage = error.localizedDescription; activityText = L10n.tr("目录读取未完成，已有数据保留", "Directory read did not finish; existing data is retained") }
    }

    func manageFocusScopes() async {
        guard !isBusy, !storageFailure else { return }
        isBusy = true; errorMessage = nil; activityText = L10n.tr("准备当前项目加载范围…", "Preparing the project loading scope…")
        defer { isBusy = false }
        let snapshots = sources, cached = settings.focusOutlines
        do {
            let outlines = try await Self.background {
                var result = cached
                for snapshot in snapshots where result[snapshot.fileKey] == nil {
                    try Task.checkCancellation()
                    let byID = Dictionary(snapshot.nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                    let pages = snapshot.pages.map { page in
                        FileFocusOutline.Page(id: page.id, name: page.name, roots: (byID[page.id]?.children ?? []).compactMap {
                            guard let node = byID[$0] else { return nil }
                            return FileFocusOutline.Root(id: node.id, name: node.name, type: node.type)
                        })
                    }
                    result[snapshot.fileKey] = FileFocusOutline(fileKey: snapshot.fileKey, name: snapshot.name, version: snapshot.version ?? "", pages: pages)
                }
                return result.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            }
            guard !outlines.isEmpty else { importPresented = true; return }
            focusOutlines = outlines; focusSourceLink = nil; focusIsNewImport = false
            focusDraftScopes = Dictionary(uniqueKeysWithValues: outlines.map { ($0.fileKey, settings.focusScopes[$0.fileKey] ?? state.snapshots[$0.fileKey]?.focusScope ?? .selected(pageIDs: [], rootIDs: [])) })
            focusPresented = true; activityText = L10n.tr("管理项目加载范围", "Manage project loading scope")
        } catch { errorMessage = error.localizedDescription }
    }

    func loadFocusOutline(fileKey: String) async {
        guard !focusLoadingKeys.contains(fileKey), !isBusy else { return }
        focusLoadingKeys.insert(fileKey)
        let generation = workspaceGeneration
        defer { focusLoadingKeys.remove(fileKey) }
        do {
            guard let token = try tokenForSync() else { throw FigmaAPIError(kind: .unauthorized) }
            let outline = try await FigmaFileLoader.discover(key: fileKey, token: token, api: api)
            guard generation == workspaceGeneration else { return }
            if let index = focusOutlines.firstIndex(where: { $0.fileKey == fileKey }) { focusOutlines[index] = outline }
            settings.focusOutlines[fileKey] = outline; saveSettings()
        } catch { errorMessage = error.localizedDescription }
    }

    func switchLoadingGroup(_ id: String) async {
        guard !isBusy, id != activeLoadingGroupID, let group = loadingGroups.first(where: { $0.id == id }) else { return }
        await manageFocusScopes()
        focusPresented = false
        await applyFocusScopes(group.scopes, groupID: id, groupName: group.name)
    }

    func applyFocusScopes(_ choices: [String: FileFocusScope], groupID: String? = nil, groupName: String? = nil) async {
        guard !isBusy, !storageFailure, focusLoadingKeys.isEmpty else { return }
        isBusy = true; errorMessage = nil; activityText = L10n.tr("整理项目加载范围…", "Organizing project loading scope…")
        var ownsBusy = true
        defer { if ownsBusy { isBusy = false }; focusExpectedOutlines = [:] }
        let id = groupID ?? activeLoadingGroupID ?? UUID().uuidString
        let choices = focusIsNewImport ? (loadingGroups.first(where: { $0.id == id })?.scopes ?? [:]).merging(choices, uniquingKeysWith: { _, new in new }) : choices
        let keys = Array(Set(focusOutlines.map(\.fileKey)).union(choices.keys)), disk = store, previous = state
        let previousSettings = settings
        let name = (groupName ?? loadingGroups.first(where: { $0.id == id })?.name ?? L10n.tr("工作范围", "Work group")).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 80 else { errorMessage = L10n.tr("分组名称需为 1–80 个字符。", "Use a group name of 1–80 characters."); return }
        let group = LoadingGroup(id: id, name: name, scopes: choices)
        let cache = LoadingGroupCache(directory: directory), oldGroupID = activeLoadingGroupID
        do {
            let updated = try await Self.background {
                if let oldGroupID { try cache.save(previous, groupID: oldGroupID) }
                var next = oldGroupID == id ? previous : try cache.selecting(group, from: previous)
                var needsNetwork: [String] = []
                for key in keys {
                    try Task.checkCancellation()
                    let scope = choices[key] ?? .selected(pageIDs: [], rootIDs: [])
                    if let snapshot = next.snapshots[key] {
                        let available = snapshot.availableFocusScope(for: scope)
                        let complete = snapshot.isCompleteForScope && snapshot.canRestrict(to: scope)
                        // Remove excluded trees before attempting any expansion. A network
                        // failure must not leave unwanted content active in this project.
                        if available != snapshot.focusScope { try next.restrict(to: available, fileKey: key) }
                        if !scope.isEmpty && !complete { needsNetwork.append(key) }
                    } else if !scope.isEmpty { needsNetwork.append(key) }
                }
                try disk.save(next)
                return (next, needsNetwork)
            }
            state = updated.0
            settings.focusScopes = Dictionary(uniqueKeysWithValues: keys.map { ($0, choices[$0] ?? .selected(pageIDs: [], rootIDs: [])) })
            if let index = settings.loadingGroups.firstIndex(where: { $0.id == id }) { settings.loadingGroups[index] = group }
            else { settings.loadingGroups.append(group) }
            settings.activeLoadingGroupID = id
            for outline in focusOutlines where !outline.version.isEmpty { settings.focusOutlines[outline.fileKey] = outline }
            if let link = focusSourceLink, !settings.sourceLinks.contains(link) { settings.sourceLinks.append(link) }
            guard saveSettings() else {
                settings = previousSettings; state = previous
                try disk.save(previous)
                await rebuildModules(); return
            }
            loadingGroups = settings.loadingGroups; activeLoadingGroupID = id
            invalidatePreviews()
            await rebuildModules()
            selectedModuleID = nil; selectFile(nil); filter = .all; query = ""
            focusPresented = false
            if updated.1.isEmpty {
                activityText = L10n.tr("加载范围已保存", "Loading scope saved"); infoMessage = L10n.tr("范围外内容已停止加载，开发状态与备注保留。可从「更多操作 → 管理加载范围」恢复。", "Content outside the scope will no longer load. Progress and notes are retained. Restore it from More actions → Manage loading scope.")
            } else {
                guard let token = try tokenForSync() else { connectionPresented = true; return }
                focusExpectedOutlines = Dictionary(uniqueKeysWithValues: focusOutlines.filter { !$0.version.isEmpty }.map { ($0.fileKey, $0) })
                try? await Task.sleep(for: .milliseconds(250))
                importPresented = true
                ownsBusy = false // runRemoteSync releases once, then pending note saves may acquire it.
                await runRemoteSync(links: updated.1.map { "https://www.figma.com/design/\($0)/" }, token: token)
                if errorMessage == nil { importPresented = false }
            }
        } catch { errorMessage = L10n.tr("加载范围未能保存：\(error.localizedDescription)", "Could not save loading scope: \(error.localizedDescription)") }
    }

    func cancelSync() {
        guard canCancelSync else { return }
        syncCancelling = true
        syncParsingID = nil
        receivingDesign = false
        activityText = L10n.tr("正在取消…", "Cancelling…")
        syncDetail = L10n.tr("已完成的文件和原有开发进度会保留。", "Completed files and existing development progress will be retained.")
        syncTask?.cancel()
    }

    private struct SyncRunSummary {
        var requested: Set<String> = []
        var completed: Set<String> = []
        var failures: [String] = []
        var hasPartial = false
        var shouldStop = false
        mutating func merge(_ other: Self) {
            requested.formUnion(other.requested); completed.formUnion(other.completed)
            failures.append(contentsOf: other.failures)
            hasPartial = hasPartial || other.hasPartial
            shouldStop = shouldStop || other.shouldStop
        }
        var outcome: DesignSyncOutcome {
            if failures.isEmpty && !requested.isEmpty && requested.isSubset(of: completed) { return .succeeded }
            return hasPartial || !completed.isEmpty ? .incomplete : .failed
        }
    }

    private func publishSyncSummary(_ summary: SyncRunSummary) -> DesignSyncOutcome {
        let outcome = summary.outcome
        if outcome == .succeeded {
            activityText = L10n.tr("同步完成 · \(summary.completed.count) 个文件", "Sync complete · \(summary.completed.count) files")
            infoMessage = L10n.tr("设计内容已同步到本机，无需再次同步。未变版本复用本机数据；截图在浏览时按需加载。", "Design content is synced locally; no additional sync is needed. Unchanged versions reuse local data; previews load as you browse.")
        } else {
            activityText = L10n.tr("同步未全部完成 · \(summary.completed.count)/\(summary.requested.count) 个文件", "Sync incomplete · \(summary.completed.count)/\(summary.requested.count) files")
            infoMessage = L10n.tr("已完成的文件已保存；其余文件保留上次快照，可点击「继续同步」。", "Completed files are saved. Other files retain their previous snapshots; choose Resume sync to retry.")
            if summary.failures.isEmpty && !summary.completed.isEmpty {
                let unchecked = summary.requested.subtracting(summary.completed).count
                infoMessage = L10n.tr("本次来源已同步；当前范围另有 \(unchecked) 个文件未在本轮核验，可同步整个项目确认最新内容。", "These sources are synced. Another \(unchecked) files in the active scope were not verified in this run; sync the project to confirm their latest content.")
                errorMessage = nil
            } else {
                errorMessage = summary.failures.isEmpty
                    ? L10n.tr("没有完成可验证的设计同步，请检查加载范围后重试。", "No verifiable design sync completed. Check the loading scope and try again.")
                    : summary.failures.prefix(12).joined(separator: "\n")
            }
        }
        return outcome
    }

    private func runRemoteSync(links: [String], token: String) async {
        syncRunKeys = []; announcedSyncRun = false
        await runContentSync(links: links) { link, operationID in
            try await self.importRemote(link: link, token: token, operationID: operationID)
        }
    }

    private func runContentSync(links: [String], load: @escaping @MainActor (String, UUID) async throws -> SyncRunSummary) async {
        await runSyncOperation(kind: .syncing, started: L10n.tr("正在同步设计…", "Syncing designs…"), detail: L10n.tr("读取设计目录，随后按页面同步完整内容。", "Reading the design directory, then syncing full content by page."),
            cancelled: L10n.tr("同步已取消", "Sync cancelled"), cancellationInfo: L10n.tr("已取消。已完成的文件、原有设计和开发进度均已保留，可继续同步。", "Cancelled. Completed files, existing designs and progress are retained. You can resume sync."),
            failure: L10n.tr("同步未完成，已有数据已保留", "Sync did not finish; existing data is retained")) { operationID in
                var summary = SyncRunSummary()
                for link in links {
                    try Task.checkCancellation()
                    do { summary.merge(try await load(link, operationID)) }
                    catch is CancellationError { throw CancellationError() }
                    catch {
                        // A source that failed before returning its summary still counts as attempted.
                        if let location = try? FigmaLocation.parse(link), case .file(let key) = location { summary.requested.insert(key) }
                        else if !link.contains("://") { summary.requested.insert(link) }
                        summary.failures.append(error.localizedDescription)
                        if let apiError = error as? FigmaAPIError, [.rateLimited, .unauthorized, .forbidden].contains(apiError.kind) { break }
                    }
                    if summary.shouldStop { break }
                }
                // The receipt describes the entire active scope, not just the last imported link.
                // Importing a new source may add keys during this operation; those final keys
                // are valid only when every active source was actually verified in this run.
                let finalScopes = self.activeSyncScopes
                summary.requested.formUnion(finalScopes.keys)
                summary.completed = Set(summary.completed.filter { key in
                    guard let scope = finalScopes[key], let snapshot = self.state.snapshots[key] else { return false }
                    return snapshot.isCompleteForScope && snapshot.canRestrict(to: scope) && self.state.incompleteSnapshots[key] == nil
                })
                if !summary.requested.isSubset(of: summary.completed) { summary.hasPartial = summary.hasPartial || !summary.completed.isEmpty }
                return self.publishSyncSummary(summary)
            }
    }

    private func runSyncOperation(kind: DesignSyncOperation, started: String, detail: String, cancelled: String, cancellationInfo: String,
                                  failure: String, operation: @escaping @MainActor (UUID) async throws -> DesignSyncOutcome) async {
        isBusy = true
        errorMessage = nil
        infoMessage = nil
        activityText = started
        syncStartedAt = Date()
        activeSyncOperation = kind
        let scopeIdentity = syncScopeIdentity
        let generation = workspaceGeneration
        syncCancelling = false
        syncDetail = detail
        syncDownloadBytes = nil; syncDownloadTotal = nil
        syncCompletedBatches = 0; syncTotalBatches = nil; syncActiveNames = []
        let operationID = UUID()
        syncOperationID = operationID
        let task = Task { [weak self] () -> DesignSyncOutcome in
            guard let self else { return .cancelled }
            do {
                try Task.checkCancellation()
                let outcome = try await operation(operationID)
                try Task.checkCancellation()
                return outcome
            } catch is CancellationError {
                self.errorMessage = nil
                self.activityText = cancelled
                self.infoMessage = cancellationInfo
                return .cancelled
            } catch {
                self.errorMessage = "\(failure)：\(error.localizedDescription)"
                self.activityText = failure
                return .failed
            }
        }
        syncTask = task
        let outcome = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        guard syncOperationID == operationID else { return }
        syncTask = nil
        syncOperationID = nil
        syncTransferID = nil
        receivingDesign = false
        syncStartedAt = nil
        activeSyncOperation = nil
        syncCancelling = false
        syncDownloadBytes = nil; syncDownloadTotal = nil
        let finalScopeIdentity = syncScopeIdentity
        if generation == workspaceGeneration, kind == .syncing || scopeIdentity == finalScopeIdentity {
            let previous = settings.syncRecord
            var record = syncStatusRecord
            record.scopeIdentity = finalScopeIdentity; record.lastOperation = kind
            record.lastOutcome = outcome; record.finishedAt = Date()
            if outcome == .succeeded {
                record.lastCheckedAt = record.finishedAt
                if kind == .syncing { record.lastSyncedAt = record.finishedAt }
            }
            settings.syncRecord = record
            if !saveSettings() { settings.syncRecord = previous }
            objectWillChange.send()
        }
        isBusy = false
        syncTotalBatches = nil; syncActiveNames = []
        refreshSyncCheckpoints()
    }

    func refreshSyncCheckpoints() {
        pendingSyncCheckpoints = ((try? SyncCheckpointStore(downloadDirectory: directory.appendingPathComponent("FigmaDownloads")).pending()) ?? [])
            .filter { checkpoint in
                guard settings.focusScopes[checkpoint.fileKey]?.isEmpty != true else { return false }
                guard let snapshot = state.snapshots[checkpoint.fileKey], snapshot.isCompleteForScope,
                      !checkpoint.version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      snapshot.version == checkpoint.version else { return true }
                let activeScope = settings.focusScopes[checkpoint.fileKey] ?? snapshot.focusScope
                // An interrupted wider load remains resumable on disk, but it is not a
                // pending obligation after returning to an already complete same-version scope.
                return !snapshot.canRestrict(to: activeScope)
            }
    }

    private func showTransfer(_ transfer: FigmaRequestProgress) {
        switch transfer {
        case .waitingForResponse:
            syncDownloadBytes = nil; syncDownloadTotal = nil
            syncDetail = L10n.tr("等待 Figma 返回数据；可随时取消。", "Waiting for Figma. You can cancel anytime.")
        case .downloading(let bytes, let total):
            syncDownloadBytes = bytes; syncDownloadTotal = total
            let received = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            if let total, total > 0 {
                syncDetail = L10n.tr("已接收 \(received) / \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))", "Received \(received) / \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
            } else { syncDetail = L10n.tr("已接收 \(received)；Figma 未提供总大小。", "Received \(received). Figma did not provide a total size.") }
        }
    }

    private func importRemote(link: String, token: String, operationID: UUID) async throws -> SyncRunSummary {
        let location = try FigmaLocation.parse(link)
        activityText = L10n.tr("读取 Figma 来源目录…", "Reading Figma source directory…")
        let discovered = try await api.files(in: location, token: token)
        let files = discovered.filter {
            guard !syncRunKeys.contains($0.key), settings.focusScopes[$0.key]?.isEmpty != true else { return false }
            if case .file = location { return true }
            return settings.focusScopes[$0.key] != nil || state.snapshots[$0.key] != nil
        }
        let concurrency = min(8, max(1, requestSettings.concurrency))
        if files.isEmpty && !discovered.isEmpty {
            return SyncRunSummary()
        }
        guard !files.isEmpty else {
            return SyncRunSummary(failures: [L10n.tr("此来源当前没有可读取文件，已有快照保留。", "This source has no accessible files. Existing snapshots are retained.")])
        }
        var summary = SyncRunSummary(requested: Set(files.map(\.key)))
        for (index, file) in files.enumerated() {
            try Task.checkCancellation()
            let scope = settings.focusScopes[file.key] ?? state.snapshots[file.key]?.focusScope ?? .all
            let prefix = L10n.tr("文件 \(index + 1)/\(files.count)", "File \(index + 1)/\(files.count)")
            activityText = L10n.tr("\(prefix) · 读取页面目录…", "\(prefix) · Reading page directory…")
            receivingDesign = true
            syncCompletedBatches = 0; syncTotalBatches = nil; syncActiveNames = []
            syncProgressRevision = 0
            let transferID = UUID()
            syncTransferID = transferID
            do {
                if let previous = state.snapshots[file.key], previous.isCompleteForScope, state.incompleteSnapshots[file.key] == nil, previous.focusScope == scope {
                    activityText = L10n.tr("\(prefix) · 检查设计版本…", "\(prefix) · Checking design version…")
                    do {
                        let metadata = try await api.fetchMetadata(key: file.key, token: token)
                        if let version = metadata.version, !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, version == previous.version {
                            receivingDesign = false; summary.completed.insert(file.key); syncRunKeys.insert(file.key)
                            settings.remoteVersions.removeValue(forKey: file.key); saveSettings()
                            continue
                        }
                        if let version = metadata.version, !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, version != previous.version {
                            settings.remoteVersions[file.key] = version; saveSettings()
                            // A file-wide version can change outside this project's focus.
                            // Keep a pending indicator; alert strongly only after scoped diff.
                            syncDetail = L10n.tr("文件版本已更新，正在确认所选范围是否变化。", "The file version changed. Checking whether the selected scope changed.")
                        }
                    } catch let error as FigmaAPIError where error.kind == .forbidden {
                        // Older tokens may lack file_metadata:read; content access remains valid.
                        syncDetail = L10n.tr("当前授权无法快速检查版本，将按所选范围读取内容。", "The current authorization cannot check versions quickly. Reading content within the selected scope.")
                    }
                }
                let data = try await FigmaFileLoader.load(key: file.key, token: token, api: api, maxConcurrentRequests: concurrency,
                                                         scope: scope, expectedOutline: focusExpectedOutlines[file.key],
                                                         cacheDirectory: directory.appendingPathComponent("FigmaDownloads")) { [weak self] progress in
                    Task { @MainActor [weak self] in
                        guard let self, self.syncOperationID == operationID, self.syncTransferID == transferID,
                              self.receivingDesign, !self.syncCancelling else { return }
                        switch progress {
                        case .manifest(let transfer):
                            guard self.syncTotalBatches == nil else { return }
                            self.activityText = L10n.tr("\(prefix) · 读取页面目录…", "\(prefix) · Reading page directory…")
                            self.showTransfer(transfer)
                        case .page(let name, let pageIndex, let total, let transfer):
                            if self.syncTotalBatches == nil {
                                self.activityText = L10n.tr("\(prefix) · 第 \(pageIndex)/\(total) 页 · \(name)", "\(prefix) · Page \(pageIndex)/\(total) · \(name)")
                                self.showTransfer(transfer)
                            } else if self.syncActiveNames.contains(name), case .downloading(let bytes, _) = transfer {
                                let received = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
                                self.syncDetail = self.syncActiveNames.joined(separator: "\n") + L10n.tr("\n\(name)：已接收 \(received)", "\n\(name): received \(received)")
                            }
                        case .activity(let revision, let completed, let total, let activeNames):
                            guard revision > self.syncProgressRevision else { return }
                            self.syncProgressRevision = revision
                            self.syncCompletedBatches = completed
                            self.syncTotalBatches = total
                            self.syncActiveNames = activeNames
                            self.syncDownloadBytes = nil; self.syncDownloadTotal = nil
                            self.activityText = L10n.tr("\(prefix) · 已完成 \(completed)/\(total) 批", "\(prefix) · Completed \(completed)/\(total) batches")
                            self.syncDetail = activeNames.isEmpty ? L10n.tr("校验已读取的内容…", "Verifying received content…") : L10n.tr("正在读取（最多 \(concurrency) 路并发）：\n", "Reading (up to \(concurrency) concurrent requests):\n") + activeNames.joined(separator: "\n")
                        }
                    }
                }
                receivingDesign = false
                syncTotalBatches = nil; syncActiveNames = []
                try Task.checkCancellation()
                activityText = L10n.tr("\(prefix) · 整理分区、子页面和设计说明…", "\(prefix) · Organizing sections, subpages and design notes…")
                syncDetail = L10n.tr("正在后台校验完整结构，保留页面之外的说明和零散节点。", "Verifying the full structure in the background, preserving notes and small nodes outside pages.")
                syncDownloadBytes = nil; syncDownloadTotal = nil
                let sourceURL = URL(string: "https://www.figma.com/design/\(file.key)/")!
                let parsingID = UUID()
                syncParsingID = parsingID; syncParsePhase = 0; syncProcessedNodes = 0
                let parsing = Task.detached(priority: .userInitiated) { [weak self] in
                    try Importer.importData(data, sourceURL: sourceURL) { [weak self] progress in
                        Task { @MainActor [weak self] in
                            guard let self, self.syncParsingID == parsingID,
                                  self.syncOperationID == operationID, !self.syncCancelling else { return }
                            switch progress {
                            case .decoding:
                                guard self.syncParsePhase == 0 else { return }
                                self.syncDetail = L10n.tr("正在解码完整设计数据…", "Decoding full design data…")
                            case .encoding(let count):
                                guard self.syncParsePhase <= 1, count >= self.syncProcessedNodes else { return }
                                self.syncParsePhase = 1; self.syncProcessedNodes = count
                                self.syncDetail = L10n.tr("已整理 \(count.formatted()) 个节点，正在保存设计字段和计算变更指纹…", "Organized \(count.formatted()) nodes. Saving design properties and computing change fingerprints…")
                            case .preparing(let count):
                                self.syncParsePhase = 2
                                self.syncDetail = L10n.tr("已整理 \(count.formatted()) 个节点，正在校验层级与建立索引…", "Organized \(count.formatted()) nodes. Verifying hierarchy and building the index…")
                            case .complete(let count):
                                self.syncParsePhase = 3
                                self.syncDetail = L10n.tr("\(count.formatted()) 个节点已整理，准备保存…", "\(count.formatted()) nodes organized. Preparing to save…")
                            }
                        }
                    }
                }
                let snapshot = try await withTaskCancellationHandler { try await parsing.value } onCancel: { parsing.cancel() }
                syncParsingID = nil
                try Task.checkCancellation()
                activityText = L10n.tr("\(prefix) · 保存 \(snapshot.pages.count) 个页面…", "\(prefix) · Saving \(snapshot.pages.count) pages…")
                try await commit(snapshot)
                syncRunKeys.insert(file.key)
                if state.snapshots[file.key]?.isCompleteForScope == true && state.incompleteSnapshots[file.key] == nil {
                    summary.completed.insert(file.key); settings.remoteVersions.removeValue(forKey: file.key); saveSettings()
                } else {
                    summary.hasPartial = true
                    summary.failures.append(L10n.tr("\(snapshot.name)：已保留部分读取，但缺少完整版本证据，未计为完整同步。", "\(snapshot.name): partial results are retained, but complete version evidence is missing. Not counted as a complete sync."))
                }
            } catch {
                syncParsingID = nil
                receivingDesign = false
                summary.failures.append("\(file.name)：\(error.localizedDescription)")
                if error is CancellationError { throw error }
                if let apiError = error as? FigmaAPIError, [.rateLimited, .unauthorized, .forbidden].contains(apiError.kind) { summary.shouldStop = true; break }
            }
        }
        return summary
    }

    func syncNow(allowAuthorizationPrompt: Bool = true) async {
        guard !isBusy, !storageFailure else { return }
        do {
            guard let token = try tokenForSync(allowAuthorizationPrompt: allowAuthorizationPrompt) else {
                if allowAuthorizationPrompt { connectionPresented = true }; return
            }
            var seen = Set<String>()
            let links = (settings.sourceLinks + sources.map { "https://www.figma.com/design/\($0.fileKey)/" }).filter { seen.insert($0).inserted }
            guard !links.isEmpty else { if allowAuthorizationPrompt { importPresented = true }; return }
            await runRemoteSync(links: links, token: token)
        } catch { errorMessage = error.localizedDescription; activityText = L10n.tr("同步未完成，缓存和开发进度已保留", "Sync did not finish; cache and development progress are retained") }
    }

    /// Offline fixture seam: uses the production lifecycle, aggregation and atomic commit.
    /// Never accepts a loader outside an explicitly isolated offline test workspace.
    func syncNow(scopes requestedScopes: [String: FileFocusScope]? = nil,
                 using fetchSnapshot: @escaping @Sendable (String, FileFocusScope) async throws -> FileSnapshot) async {
        guard offlineTest, !isBusy, !storageFailure else { return }
        let scopes = (requestedScopes ?? activeSyncScopes).filter { !$0.value.isEmpty }
        guard !scopes.isEmpty else { return }
        await runContentSync(links: scopes.keys.sorted()) { key, _ in
            let snapshot = try await fetchSnapshot(key, scopes[key]!)
            try Task.checkCancellation()
            guard snapshot.fileKey == key else { throw WorkbenchCoreError.invalidImport("Fixture source identity does not match") }
            try await self.commit(snapshot)
            let complete = self.state.snapshots[key]?.isCompleteForScope == true && self.state.incompleteSnapshots[key] == nil
            if complete { self.settings.remoteVersions.removeValue(forKey: key); self.saveSettings() }
            return SyncRunSummary(requested: [key], completed: complete ? [key] : [],
                failures: complete ? [] : ["Incomplete fixture source"], hasPartial: !complete)
        }
    }

    private func commit(_ snapshot: FileSnapshot) async throws {
        let previous = state
        let disk = store
        // Graph validation, change detection and persistence can be expensive for large files.
        let committing = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            var next = previous
            try next.apply(snapshot: snapshot)
            try Task.checkCancellation()
            try disk.save(next)
            // After the atomic save succeeds, always publish that same state, even if cancellation arrives.
            return next
        }
        let next = try await withTaskCancellationHandler { try await committing.value } onCancel: { committing.cancel() }
        state = next
        await rebuildModules()
        refreshDockBadge()
        // Keep recent changes and review flags, without a second modal/sound path
        // bypassing subscription notification preferences.
    }

    func importLocalFile() {
        guard !isBusy, !storageFailure else { return }
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json]; panel.allowsMultipleSelection = false
        panel.message = L10n.tr("导入 Layrune 快照、工作台备份或完整 Figma REST JSON。不会导入任何凭据。", "Import a Layrune snapshot, workspace backup or full Figma REST JSON. Credentials are never imported.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        isBusy = true; activityText = L10n.tr("读取本地快照…", "Reading local snapshot…")
        let generation = workspaceGeneration
        let projectID = selectedProjectID
        let projectDirectory = directory
        let disk = store
        Task {
            defer { isBusy = false }
            do {
                let payload = try await Self.background {
                    let data = try Data(contentsOf: url)
                    if let object = try JSONSerialization.jsonObject(with: data) as? [String: Any], object["snapshots"] != nil {
                        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
                        return LocalImportPayload.backup(try decoder.decode(WorkspaceState.self, from: data))
                    }
                    return LocalImportPayload.snapshot(try Importer.importData(data))
                }
                guard workspaceGeneration == generation, selectedProjectID == projectID,
                      directory == projectDirectory else { throw CancellationError() }
                switch payload {
                case .backup(let backup):
                    activityText = L10n.tr("合并并保存本地备份…", "Merging and saving local backup…")
                    let previous = state
                    let next = try await Self.background {
                        var next = previous
                        for snapshot in backup.snapshots.values {
                            try Task.checkCancellation()
                            try next.apply(snapshot: snapshot)
                        }
                        for (id, progress) in backup.progress where next.progress[id] == nil { next.progress[id] = progress }
                        try Task.checkCancellation()
                        try disk.save(next)
                        return next
                    }
                    guard workspaceGeneration == generation, selectedProjectID == projectID,
                          directory == projectDirectory else { throw CancellationError() }
                    state = next
                    await rebuildModules()
                    refreshDockBadge()
                    infoMessage = L10n.tr("备份已合并，已有进度优先保留。", "Backup merged. Existing progress takes priority.")
                case .snapshot(let snapshot):
                    try await commit(snapshot)
                    infoMessage = L10n.tr("已导入快照；开发进度独立保留。", "Snapshot imported. Development progress is retained independently.")
                }
                activityText = L10n.tr("本地导入完成", "Local import complete")
            } catch { errorMessage = error.localizedDescription; activityText = L10n.tr("导入失败，原数据未更改", "Import failed; original data is unchanged") }
        }
    }

    func exportBackup() {
        guard !isBusy else { return }
        let panel = NSSavePanel(); panel.allowedContentTypes = [.json]; panel.nameFieldStringValue = L10n.tr("Layrune-工作台备份.json", "Layrune-workspace-backup.json")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let snapshot = state
        isBusy = true; activityText = L10n.tr("正在后台整理并导出工作台备份…", "Preparing and exporting the workspace backup in the background…")
        Task {
            defer { isBusy = false }
            do {
                try await Self.background {
                    let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.sortedKeys]
                    try encoder.encode(snapshot).write(to: url, options: .atomic)
                }
                activityText = L10n.tr("备份导出完成", "Backup export complete")
                infoMessage = L10n.tr("备份已导出，包含设计快照和进度，不包含登录凭据。", "Backup exported with design snapshots and progress. Login credentials are excluded.")
            } catch { errorMessage = error.localizedDescription; activityText = L10n.tr("备份导出失败", "Backup export failed") }
        }
    }

    private var previewAutomaticAttempts: [String: (baseID: String, requestID: String)] = [:]
    private var previewAttemptWorkspace: UUID?

    func previewKey(fileKey: String, nodeID: String, purpose: PreviewImagePurpose = .thumbnail) -> String {
        let sourceKey = "\(fileKey):\(nodeID)"
        return purpose == .thumbnail ? sourceKey : sourceKey + "|detail"
    }
    /// SwiftUI tasks must restart when the design or connection state changes, even when node IDs stay stable.
    func previewRequestID(fileKey: String, nodeID: String, purpose: PreviewImagePurpose = .thumbnail) -> String {
        let key = previewKey(fileKey: fileKey, nodeID: nodeID, purpose: purpose)
        let sourceKey = previewKey(fileKey: fileKey, nodeID: nodeID)
        return "\(workspaceGeneration):\(previewRequestGeneration):\(key):\(nodeLookup[sourceKey]?.subtreeHash ?? "missing"):\(hasCredential):\(requestSettings.automaticPreviews)"
    }
    func sourceNode(fileKey: String, nodeID: String) -> SourceNode? { nodeLookup[previewKey(fileKey: fileKey, nodeID: nodeID)] }

    func isSourceHidden(fileKey: String, nodeID: String) -> Bool {
        var cursor = sourceNode(fileKey: fileKey, nodeID: nodeID)
        var seen: Set<String> = []
        while let node = cursor, seen.insert(node.id).inserted {
            if node.isHidden { return true }
            cursor = node.parentID.flatMap { sourceNode(fileKey: fileKey, nodeID: $0) }
        }
        return false
    }

    func designDescription(fileKey: String, nodeID: String) -> String {
        guard let node = sourceNode(fileKey: fileKey, nodeID: nodeID) else { return "" }
        return SourceBrowser.descriptionText(node: node) { self.sourceNode(fileKey: fileKey, nodeID: $0) }
    }

    func previewAvailable(fileKey: String, nodeID: String) -> Bool {
        guard sourceNode(fileKey: fileKey, nodeID: nodeID) != nil else { return false }
        return previewImageFor(fileKey: fileKey, nodeID: nodeID) != nil ||
            previewImageFor(fileKey: fileKey, nodeID: nodeID, purpose: .detail) != nil ||
            FileManager.default.fileExists(atPath: cachedPreviewURL(fileKey: fileKey, nodeID: nodeID).path) ||
            FileManager.default.fileExists(atPath: cachedPreviewURL(fileKey: fileKey, nodeID: nodeID, purpose: .detail).path) ||
            FileManager.default.fileExists(atPath: cachedPreviewURL(fileKey: fileKey, nodeID: nodeID).deletingPathExtension().appendingPathExtension("full.png").path)
    }

    func previewImageFor(fileKey: String, nodeID: String, purpose: PreviewImagePurpose = .thumbnail) -> NSImage? {
        let key = previewKey(fileKey: fileKey, nodeID: nodeID, purpose: purpose)
        previewMemoryBudget.touch(key)
        return previewImages[key]
    }

    // Kept separately from @Published UI state: cache access must not trigger a new render.
    var previewMemoryUsage: (thumbnailBytes: Int, detailBytes: Int, visibleOverageBytes: Int, peakVisibleOverageBytes: Int) {
        (previewMemoryBudget.byteCost(for: .thumbnail), previewMemoryBudget.byteCost(for: .detail),
         previewMemoryBudget.visibleOverageBytes, previewMemoryBudget.peakVisibleOverageBytes)
    }

    func retainPreview(fileKey: String, nodeID: String, purpose: PreviewImagePurpose, consumerID: UUID) {
        let key = previewKey(fileKey: fileKey, nodeID: nodeID, purpose: purpose)
        let previousKey = previewConsumers.updateValue(key, forKey: consumerID)
        previewIdentities[key] = (previewKey(fileKey: fileKey, nodeID: nodeID), purpose)
        evictPreviews(previewMemoryBudget.retain(key, consumer: consumerID))
        if let previousKey, previousKey != key { cancelUnretainedPreview(previousKey) }
    }

    func releasePreview(consumerID: UUID) {
        let key = previewConsumers.removeValue(forKey: consumerID)
        evictPreviews(previewMemoryBudget.release(consumer: consumerID))
        if let key { cancelUnretainedPreview(key) }
    }

    private func cancelUnretainedPreview(_ key: String) {
        guard !previewMemoryBudget.isRetained(key) else { return }
        // A queued off-screen thumbnail should not spend API budget. An already-started
        // transfer can finish its disk cache, but its obsolete completion cannot publish.
        previewQueue.removeValue(forKey: key)
        if let requestID = previewLoadingVersions[key] {
            forgetPreviewAttempt(key: key, requestID: requestID)
            if previewImages[key] != nil { markPreviewCancelled(key: key) }
            else { previewMessages.removeValue(forKey: key) }
            finishPreviewRequest(key: key, requestID: requestID)
        }
    }

    private func markPreviewCancelled(key: String) {
        if let requestID = previewLoadingVersions[key] { forgetPreviewAttempt(key: key, requestID: requestID) }
        previewMessages[key] = previewImages[key] == nil
            ? L10n.tr("预览加载已取消，可点击「重新加载」重试。", "Preview loading was cancelled. Click Reload to try again.")
            : L10n.tr("重新加载已取消，当前图片已保留，可稍后重试。", "Reload was cancelled. The current image is preserved; you can retry later.")
    }

    private func finishCancelledPreview(key: String, fileKey: String, nodeID: String,
                                        purpose: PreviewImagePurpose, requestID: String) {
        let current = isCurrentPreviewRequest(key: key, fileKey: fileKey, nodeID: nodeID, requestID: requestID)
        if current {
            forgetPreviewAttempt(key: key, requestID: requestID)
            if previewImages[key] != nil { markPreviewCancelled(key: key) }
        }
        finishPreviewRequest(key: key, requestID: requestID)
        guard current, previewMemoryBudget.isRetained(key), previewImages[key] == nil else { return }
        let baseID = previewRequestID(fileKey: fileKey, nodeID: nodeID, purpose: purpose)
        // Multiple visible views can share one read. If its initiating view disappears,
        // an un-cancelled task resumes for the surviving consumer, once for this attempt.
        Task { [weak self] in
            guard let self, self.previewMemoryBudget.isRetained(key), self.previewImages[key] == nil,
                  self.previewLoadingVersions[key] == nil,
                  self.previewRequestID(fileKey: fileKey, nodeID: nodeID, purpose: purpose) == baseID else { return }
            await self.ensurePreview(fileKey: fileKey, nodeID: nodeID, purpose: purpose)
        }
    }

    private func evictPreviews(_ keys: [String]) {
        guard !keys.isEmpty else { return }
        var images = previewImages
        for key in keys { images.removeValue(forKey: key); previewMessages.removeValue(forKey: key) }
        previewImages = images
    }

    private func storePreview(_ image: CGImage, key: String, purpose: PreviewImagePurpose, message: String) {
        var images = previewImages
        images[key] = NSImage(cgImage: image, size: NSSize(width: CGFloat(image.width), height: CGFloat(image.height)))
        // ImageIO can use a wider row stride; account for the actual decoded allocation.
        let evicted = previewMemoryBudget.insert(key, purpose: purpose, byteCost: image.bytesPerRow * image.height)
        for removed in evicted { images.removeValue(forKey: removed); previewMessages.removeValue(forKey: removed) }
        if images[key] != nil { previewMessages[key] = message }
        previewImages = images
    }

    private func cachedPreviewURL(fileKey: String, nodeID: String, purpose: PreviewImagePurpose = .thumbnail) -> URL {
        let key = previewKey(fileKey: fileKey, nodeID: nodeID)
        let digest = SHA256.hash(data: Data((key + ":" + (nodeLookup[key]?.subtreeHash ?? "unknown")).utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("previews", isDirectory: true)
            .appendingPathComponent(digest + (purpose == .detail ? ".detail.png" : ".png"))
    }

    func previewNeedsHigherResolution(fileKey: String, nodeID: String) -> Bool {
        guard let node = sourceNode(fileKey: fileKey, nodeID: nodeID),
              let image = previewImages[previewKey(fileKey: fileKey, nodeID: nodeID, purpose: .detail)] else { return false }
        return PreviewRenderPlan(node: node, purpose: .detail).needsHigherResolution(
            width: image.representations.map(\.pixelsWide).max() ?? Int(image.size.width),
            height: image.representations.map(\.pixelsHigh).max() ?? Int(image.size.height))
    }

    nonisolated private static func exportPreviewCandidates(base: URL, includeFull: Bool = true) -> [URL] {
        let stem = base.deletingPathExtension()
        // Only .full.png is a scale=1 export render. Detail images remain identified as
        // preview fallbacks, but should be preferred over older quarter-scale card caches.
        return (includeFull ? [stem.appendingPathExtension("full.png")] : []) +
            [stem.appendingPathExtension("detail.png"), base]
    }

    private func forgetPreviewAttempt(key: String, requestID: String) {
        guard previewAutomaticAttempts[key]?.requestID == requestID else { return }
        previewAutomaticAttempts.removeValue(forKey: key)
    }

    private func canAutomaticallyImprovePreview(key: String, baseID: String, purpose: PreviewImagePurpose) -> Bool {
        PreviewAutomaticRequestPolicy.allowsUpgrade(purpose: purpose, hasCredential: hasCredential,
            isOffline: offlineTest, hasVisibleConsumer: previewMemoryBudget.isRetained(key),
            automaticThumbnails: requestSettings.automaticPreviews,
            alreadyAttempted: previewAutomaticAttempts[key]?.baseID == baseID)
    }

    private func imageNeedsImprovement(_ image: NSImage, plan: PreviewRenderPlan) -> Bool {
        plan.needsHigherResolution(width: image.representations.map(\.pixelsWide).max() ?? Int(image.size.width),
                                   height: image.representations.map(\.pixelsHigh).max() ?? Int(image.size.height))
    }

    private func previewFailureMessage(key: String, reason: String) -> String {
        previewImages[key] == nil ? reason :
            L10n.tr("重新加载未完成，当前图片已保留。", "Reload did not complete. The current image is preserved. ") + reason
    }

    func ensurePreview(fileKey: String, nodeID: String, force: Bool = false, purpose: PreviewImagePurpose = .thumbnail) async {
        let sourceKey = previewKey(fileKey: fileKey, nodeID: nodeID)
        let key = previewKey(fileKey: fileKey, nodeID: nodeID, purpose: purpose)
        guard !Task.isCancelled, let source = nodeLookup[sourceKey] else { return }
        previewIdentities[key] = (sourceKey, purpose)
        if previewAttemptWorkspace != workspaceGeneration {
            previewAutomaticAttempts.removeAll(); previewAttemptWorkspace = workspaceGeneration
        }
        let baseID = previewRequestID(fileKey: fileKey, nodeID: nodeID, purpose: purpose)
        let plan = PreviewRenderPlan(node: source, purpose: purpose)
        guard previewLoadingBases[key] != baseID else { return }
        if !force, let image = previewImages[key] {
            previewMemoryBudget.touch(key)
            guard imageNeedsImprovement(image, plan: plan),
                  canAutomaticallyImprovePreview(key: key, baseID: baseID, purpose: purpose) else { return }
        }
        // A disappearing/reappearing cell can request the same design again while the
        // previous download finishes. Give each attempt its own completion identity.
        let requestID = baseID + ":" + UUID().uuidString
        previewLoading.insert(key)
        previewLoadingVersions[key] = requestID
        previewLoadingBases[key] = baseID
        if !force, previewImages[key] == nil {
            let disk = cachedPreviewURL(fileKey: fileKey, nodeID: nodeID)
            let detail = cachedPreviewURL(fileKey: fileKey, nodeID: nodeID, purpose: .detail)
            let full = disk.deletingPathExtension().appendingPathExtension("full.png")
            do {
                // Export originals remain usable. A newer explicit detail reload supersedes an
                // older export, while board thumbnails can never overwrite either source.
                let candidates = try await Self.background {
                    let detailDate = (try? detail.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                    let fullDate = (try? full.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                    return (detailDate > fullDate ? [detail, full] : [full, detail]) + [disk]
                }
                let cached = try await ImageTransferService.shared.cachedPNG(
                    at: candidates,
                    limit: requestSettings.concurrency, thumbnailMaxDimension: purpose.maximumDimension)
                guard !Task.isCancelled, isCurrentPreviewRequest(key: key, fileKey: fileKey, nodeID: nodeID, requestID: requestID) else {
                    finishCancelledPreview(key: key, fileKey: fileKey, nodeID: nodeID, purpose: purpose, requestID: requestID); return
                }
                if let image = cached?.thumbnail {
                    let lowResolution = plan.needsHigherResolution(width: image.width, height: image.height)
                    // A previously completed detail render may be smaller because of source or
                    // server limits. Do not automatically spend another request on every reopen.
                    if purpose == .detail, cached?.url == detail {
                        previewAutomaticAttempts[key] = (baseID, "existing-detail-cache")
                    }
                    let canImprove = lowResolution && canAutomaticallyImprovePreview(key: key, baseID: baseID, purpose: purpose)
                    let message: String
                    if lowResolution && purpose == .detail {
                        message = !hasCredential
                            ? L10n.tr("正在显示旧预览；连接 Figma 后将自动更新清晰度。", "Showing an older preview. Connect Figma to automatically improve its resolution.")
                            : L10n.tr("正在显示已有预览；可重新加载。超长或复杂分区请放大查看局部。", "Showing the existing preview; Reload is available. Zoom into long or complex sections to inspect details.")
                    } else { message = L10n.tr("本机缓存预览", "Locally cached preview") }
                    storePreview(image, key: key, purpose: purpose, message: message)
                    if !canImprove { finishPreviewRequest(key: key, requestID: requestID); return }
                }
            } catch {
                if error is CancellationError || Task.isCancelled {
                    finishCancelledPreview(key: key, fileKey: fileKey, nodeID: nodeID, purpose: purpose, requestID: requestID); return
                }
            }
            if purpose == .thumbnail, previewImages[key] == nil, previewMessages[key] != nil {
                finishPreviewRequest(key: key, requestID: requestID); return
            }
        }
        guard !Task.isCancelled, isCurrentPreviewRequest(key: key, fileKey: fileKey, nodeID: nodeID, requestID: requestID) else {
            finishPreviewRequest(key: key, requestID: requestID); return
        }
        if !force && purpose == .thumbnail && !requestSettings.automaticPreviews {
            previewMessages[key] = L10n.tr("按需加载已开启：打开分区或图片后会加载清晰预览；已有缓存可直接查看。", "On-demand loading is enabled. Opening a section or image loads a clear preview; existing cached previews remain available.")
            finishPreviewRequest(key: key, requestID: requestID)
            return
        }
        if !force, previewAutomaticAttempts[key]?.baseID == baseID {
            finishPreviewRequest(key: key, requestID: requestID); return
        }
        guard hasCredential, !offlineTest else {
            previewMessages[key] = previewImages[key] == nil
                ? L10n.tr("尚未缓存此图。点击「连接 Figma」授权后再加载。", "This image is not cached. Connect Figma, then load the preview.")
                : L10n.tr("当前显示本机缓存。点击「连接 Figma」授权后可加载高清或更新图片。", "Showing the local cache. Connect Figma to load a sharper or updated image.")
            finishPreviewRequest(key: key, requestID: requestID)
            return
        }
        guard let scale = plan.scale else {
            previewMessages[key] = L10n.tr("这个分区过大，已保留现有预览。请打开其中的子页面查看清晰设计。", "This section exceeds the safe preview size. The existing image is retained; open a child screen for a readable view.")
            finishPreviewRequest(key: key, requestID: requestID); return
        }
        previewMessages[key] = previewImages[key] == nil
            ? L10n.tr("正在获取设计预览…", "Fetching design preview…")
            : L10n.tr("正在重新获取高清图片，当前图片仍可浏览…", "Fetching a fresh detailed image; you can keep viewing the current image…")
        previewAutomaticAttempts[key] = (baseID, requestID)
        previewQueue[key] = (fileKey, nodeID, scale, requestID)
        // A detail refresh does not enqueue extra card renders or discard the board's cache.
        guard previewWorker == nil else { return }
        let generation = workspaceGeneration
        let workerID = UUID()
        previewWorkerID = workerID
        previewWorker = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, self?.previewWorkerID == workerID else { return }
            await self?.drainPreviewQueue(generation: generation, workerID: workerID)
        }
    }

    private func drainPreviewQueue(generation: UUID, workerID: UUID) async {
        defer {
            if workspaceGeneration == generation, previewWorkerID == workerID { previewWorker = nil; previewWorkerID = nil }
        }
        while workspaceGeneration == generation, previewWorkerID == workerID, !Task.isCancelled, let first = previewQueue.values.first {
            guard let plan = PreviewBatchPlanner.plan(queue: previewQueue, fileKey: first.fileKey,
                                                      batchSize: requestSettings.previewBatchSize) else { break }
            let queued = plan.requests
            for (key, item) in queued where previewQueue[key]?.requestID == item.requestID {
                previewQueue.removeValue(forKey: key)
            }
            let batch = queued.filter { key, item in
                let current = isCurrentPreviewRequest(key: key, fileKey: item.fileKey, nodeID: item.nodeID, requestID: item.requestID)
                if !current { finishPreviewRequest(key: key, requestID: item.requestID) }
                return current
            }
            guard !batch.isEmpty else { continue }
            do {
                guard let token = try tokenForSync() else { throw FigmaAPIError(kind: .unauthorized) }
                let service = ImageTransferService.shared, client = api
                let limit = min(8, max(1, requestSettings.concurrency))
                // Both a card and its viewer may need the same uncached node. Render and
                // download it once, then decode the two memory sizes from those same bytes.
                let requestedIDs = Array(Set(batch.map { $0.value.nodeID })).sorted()
                let urls = try await service.withPermit(limit: limit) {
                    try await client.imageURLs(fileKey: first.fileKey, nodeIDs: requestedIDs, scale: plan.scale, token: token)
                }
                var terminalError: FigmaAPIError?
                try await withThrowingTaskGroup(of: (String, Result<[String: PreparedPNGImage], Error>).self) { group in
                    for nodeID in requestedIDs {
                        var requests = batch.filter { key, item in
                            item.nodeID == nodeID && isCurrentPreviewRequest(key: key, fileKey: item.fileKey, nodeID: item.nodeID, requestID: item.requestID)
                        }.map { (key: $0.key, purpose: previewIdentities[$0.key]?.purpose ?? .thumbnail) }
                            .sorted { $0.purpose.maximumDimension > $1.purpose.maximumDimension }
                        let cardKey = previewKey(fileKey: first.fileKey, nodeID: nodeID)
                        if requests.contains(where: { $0.purpose == .detail }),
                           previewMemoryBudget.isRetained(cardKey), !requests.contains(where: { $0.key == cardKey }) {
                            requests.append((key: cardKey, purpose: .thumbnail))
                        }
                        guard let largest = requests.first else { continue }
                        guard let url = urls[nodeID] else {
                            for request in requests {
                                previewMessages[request.key] = previewFailureMessage(key: request.key,
                                    reason: L10n.tr("Figma 未返回这个来源的图片，可稍后重试。", "Figma did not return an image for this source. Try again later."))
                            }
                            continue
                        }
                        let destination = cachedPreviewURL(fileKey: first.fileKey, nodeID: nodeID, purpose: largest.purpose)
                        group.addTask {
                            do {
                                let image = try await service.downloadPNG(from: url, to: destination, limit: limit,
                                                                          thumbnailMaxDimension: largest.purpose.maximumDimension)
                                var prepared = [largest.key: image]
                                for request in requests.dropFirst() {
                                    try Task.checkCancellation()
                                    if let image = try await service.cachedPNG(at: [destination], limit: limit,
                                                                               thumbnailMaxDimension: request.purpose.maximumDimension) {
                                        prepared[request.key] = image
                                    }
                                }
                                return (nodeID, .success(prepared))
                            } catch { return (nodeID, .failure(error)) }
                        }
                    }
                    for try await (nodeID, result) in group {
                        try Task.checkCancellation()
                        for (key, item) in batch where item.nodeID == nodeID {
                            guard isCurrentPreviewRequest(key: key, fileKey: item.fileKey, nodeID: item.nodeID, requestID: item.requestID) else { continue }
                            switch result {
                            case .success(let prepared):
                                if let image = prepared[key]?.thumbnail {
                                    storePreview(image, key: key, purpose: previewIdentities[key]?.purpose ?? .thumbnail,
                                        message: L10n.tr("Figma 当前设计 · 已缓存到本机，可能晚于结构快照", "Current Figma design · Cached locally; may be newer than the structure snapshot"))
                                    let cardKey = previewKey(fileKey: item.fileKey, nodeID: item.nodeID)
                                    if previewIdentities[key]?.purpose == .detail, previewLoadingVersions[cardKey] == nil,
                                       previewMemoryBudget.isRetained(cardKey), let cardImage = prepared[cardKey]?.thumbnail {
                                        storePreview(cardImage, key: cardKey, purpose: .thumbnail,
                                            message: L10n.tr("复用清晰预览缓存", "Reused the detailed preview cache"))
                                    }
                                }
                            case .failure(let error):
                                if error is CancellationError { throw CancellationError() }
                                previewMessages[key] = previewFailureMessage(key: key, reason: (error as? FigmaAPIError)?.localizedDescription ?? L10n.tr("图片读取失败，可稍后点击重新加载。", "Image could not be loaded. Click Reload to try again later."))
                                if let error = error as? FigmaAPIError, [.rateLimited, .unauthorized, .forbidden].contains(error.kind) { terminalError = terminalError ?? error }
                            }
                            finishPreviewRequest(key: key, requestID: item.requestID)
                        }
                    }
                }
                if let terminalError { throw terminalError }
            } catch {
                if error is CancellationError || Task.isCancelled {
                    for (key, item) in batch {
                        forgetPreviewAttempt(key: key, requestID: item.requestID)
                        finishPreviewRequest(key: key, requestID: item.requestID)
                    }
                    if workspaceGeneration == generation, previewWorkerID == workerID {
                        for (key, item) in previewQueue {
                            forgetPreviewAttempt(key: key, requestID: item.requestID)
                            finishPreviewRequest(key: key, requestID: item.requestID)
                        }
                        previewQueue.removeAll()
                    }
                    return
                }
                let message = (error as? FigmaAPIError)?.localizedDescription ?? L10n.tr("图片读取失败，可稍后点击重新加载。", "Image could not be loaded. Click Reload to try again later.")
                let currentBatch = batch.filter { key, item in
                    isCurrentPreviewRequest(key: key, fileKey: item.fileKey, nodeID: item.nodeID, requestID: item.requestID)
                }
                for (key, _) in currentBatch { previewMessages[key] = previewFailureMessage(key: key, reason: message) }
                if workspaceGeneration == generation, previewWorkerID == workerID, let error = error as? FigmaAPIError, [.rateLimited, .unauthorized, .forbidden].contains(error.kind) {
                    for (key, item) in previewQueue {
                        if isCurrentPreviewRequest(key: key, fileKey: item.fileKey, nodeID: item.nodeID, requestID: item.requestID) {
                            previewMessages[key] = previewFailureMessage(key: key, reason: message)
                        }
                        finishPreviewRequest(key: key, requestID: item.requestID)
                    }
                    previewQueue.removeAll()
                }
            }
            for (key, item) in batch { finishPreviewRequest(key: key, requestID: item.requestID) }
        }
    }

    private func isCurrentPreviewRequest(key: String, fileKey: String, nodeID: String, requestID: String) -> Bool {
        let purpose = previewIdentities[key]?.purpose ?? .thumbnail
        return sourceNode(fileKey: fileKey, nodeID: nodeID) != nil && previewLoadingVersions[key] == requestID &&
            previewRequestID(fileKey: fileKey, nodeID: nodeID, purpose: purpose) == (previewLoadingBases[key] ?? requestID)
    }

    private func finishPreviewRequest(key: String, requestID: String) {
        // An older in-flight request must not clear the loading state of its replacement.
        guard previewLoadingVersions[key] == requestID else { return }
        previewLoadingVersions.removeValue(forKey: key)
        previewLoadingBases.removeValue(forKey: key)
        previewLoading.remove(key)
    }

    private func beginExport(_ phase: String) {
        isBusy = true; errorMessage = nil; infoMessage = nil
        exportPhase = phase; exportCompleted = 0; exportTotal = 0
        exportStartedAt = Date(); exportCancelling = false
        activityText = phase
    }

    private func finishExport() {
        exportTask = nil; exportStartedAt = nil; exportPhase = nil
        exportCompleted = 0; exportTotal = 0; exportCancelling = false
        isBusy = false
    }

    func cancelExport() {
        guard exportStartedAt != nil, !exportCancelling else { return }
        exportCancelling = true; exportPhase = L10n.tr("正在取消…", "Cancelling…")
        exportTask?.cancel()
    }

    nonisolated private static func background<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try operation()
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    func exportAIContext(for module: ModuleRecord) {
        authorizeAIExport(sectionIDs: [module.id], folderID: nil)
    }

    func exportAIContext(for folder: SectionFolder) {
        guard !isBusy, !authorizingFeature,
              let current = sectionFolders.first(where: { $0.id == folder.id && $0.removedAt == nil }) else { return }
        folderAIExportReview = FolderAIExportReview(projectID: selectedProjectID,
            generation: workspaceGeneration, revision: exportReviewRevision, folder: current, snapshots: state.snapshots)
    }

    func planFolderAIExport(_ review: FolderAIExportReview) async throws -> AIExportScope {
        try await Self.background { try AIExportScope(sectionIDs: review.folder.sectionIDs, snapshots: review.snapshots) }
    }

    func folderAIExportReviewIsCurrent(_ review: FolderAIExportReview) -> Bool {
        review.projectID == selectedProjectID && review.generation == workspaceGeneration &&
        review.revision == exportReviewRevision && sectionFolders.contains(review.folder)
    }

    func validateFolderAIExportReview(_ review: FolderAIExportReview) async throws {
        guard folderAIExportReviewIsCurrent(review) else { throw FolderAIExportReviewError.stale }
        let project = directory
        let savedScopeMatches = try await Self.background {
            try SectionFolderStore(directory: project).list().contains(review.folder)
        }
        try Task.checkCancellation()
        guard savedScopeMatches, folderAIExportReviewIsCurrent(review) else { throw FolderAIExportReviewError.stale }
    }

    @discardableResult
    func confirmFolderAIExport(_ review: FolderAIExportReview, scope: AIExportScope) -> Bool {
        guard !isBusy, !authorizingFeature, folderAIExportReview?.id == review.id,
              folderAIExportReviewIsCurrent(review), !scope.roots.isEmpty else { return false }
        folderAIExportReview = nil
        authorizeAIExport(sectionIDs: review.folder.sectionIDs, folderID: review.folder.id, review: review, scope: scope)
        return true
    }

    private func authorizeAIExport(sectionIDs: [String], folderID: String?, review: FolderAIExportReview? = nil, scope: AIExportScope? = nil) {
        guard !isBusy, !authorizingFeature else { return }
        let project = selectedProjectID
        authorizingFeature = true
        Task {
            defer { authorizingFeature = false }
            guard let protectedActionAuthorizer else {
                errorMessage = L10n.tr("服务尚未配置，请先打开账号与试用。", "Service is not configured. Open Account & trial first."); return
            }
            guard await protectedActionAuthorizer("ai_export"), !Task.isCancelled, project == selectedProjectID, !isBusy else { return }
            if let review {
                do { try await validateFolderAIExportReview(review) }
                catch { errorMessage = error.localizedDescription; return }
            }
            let folder = folderID.flatMap { id in sectionFolders.first { $0.id == id && $0.removedAt == nil } }
            guard folderID == nil || folder != nil else { return }
            exportAuthorizedAIContext(sectionIDs: sectionIDs, folder: folder, reviewedScope: scope, reviewedSnapshots: review?.snapshots)
        }
    }

    private func exportAuthorizedAIContext(sectionIDs: [String], folder: SectionFolder?, reviewedScope: AIExportScope? = nil, reviewedSnapshots: [String: FileSnapshot]? = nil) {
        guard !isBusy else { return }
        beginExport(L10n.tr("准备资料", "Preparing materials"))
        let snapshots = reviewedSnapshots ?? state.snapshots, savedProgress = state.progress, savedChanges = changes
        let destination = aiExportDirectory, project = directory, generation = workspaceGeneration
        let exportPreferences = preferences, projectName = currentProjectName
        // Explicitly saved notes may still be waiting for their workspace merge.
        var progress = savedProgress
        for (id, notes) in settings.pendingNotes { progress[id, default: .init()].notes = notes }
        let allProgress = progress
        exportTask = Task {
            defer { finishExport() }
            do {
                let scope = try await Self.background { try reviewedScope ?? AIExportScope(sectionIDs: sectionIDs, snapshots: snapshots) }
                guard let first = scope.roots.first else { throw AIContextExportError.invalidScope }
                let module = first.module
                let scopedSectionIDs = scope.sections.map(\.id) + scope.missingSectionIDs
                let requirements = try await Self.background {
                    try RequirementStore(directory: project).list().filter { record in
                        record.isProjectWide || scopedSectionIDs.contains(where: { record.applies(to: $0) })
                    }
                }
                let relatedPRDIDs = requirements.flatMap(\.sourcePRDIDs)
                var files: [String: [String: URL]] = [:]
                var fallbackIDs: [String] = [], captureWarnings: [String] = []
                var screenshotIDs: [String: [String]] = [:]
                for key in scope.nodeIDsByFile.keys.sorted() {
                    let ids = scope.screenshotIDs(fileKey: key)
                    screenshotIDs[key] = ids
                    let capture = try await captureExportImages(fileKey: key, nodeIDs: ids)
                    let snapshot = snapshots[key]!
                    var cached = try await Self.background {
                        let lookup = Dictionary(snapshot.nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                        var found: [String: URL] = [:]
                        for id in scope.nodeIDsByFile[key] ?? [] {
                            try Task.checkCancellation()
                            let hash = SHA256.hash(data: Data((key + ":" + id + ":" + (lookup[id]?.subtreeHash ?? "unknown")).utf8)).map { String(format: "%02x", $0) }.joined()
                            let path = project.appendingPathComponent("previews").appendingPathComponent(hash + ".png")
                            found[id] = Self.exportPreviewCandidates(base: path).first { FileManager.default.fileExists(atPath: $0.path) }
                        }
                        return found
                    }
                    cached.merge(capture.files, uniquingKeysWith: { _, full in full })
                    files[key] = cached
                    fallbackIDs += AIExportDocumentation.fallbackIDs(capture.fallbackIDs, fileKey: key, isFolder: folder != nil)
                    captureWarnings += capture.warnings
                }
                try Task.checkCancellation()
                guard generation == workspaceGeneration else { throw CancellationError() }
                var exportWarnings = captureWarnings
                if !scope.missingSectionIDs.isEmpty {
                    exportWarnings.append(L10n.tr("部分成员不在当前加载范围，未下载：", "Members outside the loaded scope were not downloaded: ") + scope.missingSectionIDs.joined(separator: ", "))
                }
                if exportPreferences.automaticPRDPDF {
                    exportPhase = L10n.tr("生成关联 PRD 的 PDF", "Generating linked PRD PDFs"); exportTotal = 0
                    let missingPDFs = try await Self.background {
                        let store = PRDStore(directory: project)
                        return try store.list().filter { item in
                            item.applies(to: nil) || scopedSectionIDs.contains(where: { item.applies(to: $0) }) || relatedPRDIDs.contains(item.id)
                        }.filter {
                            (try? store.pdfFileURL(for: $0)) == nil && $0.sourceURL != nil
                        }
                    }
                    for item in missingPDFs {
                        try Task.checkCancellation()
                        guard let raw = item.sourceURL, let url = URL(string: raw), Self.isFeishuURL(url) else { continue }
                        do {
                            let pdfStore = PRDStore(directory: project)
                            guard let brand = DocumentServiceBrand.detect(url: url) else { continue }
                            let authorization = await feishu.status(brand: brand)
                            guard authorization.isConnected else {
                                _ = try pdfStore.setPDFState(id: item.id, state: .awaitingAuthorization, message: L10n.tr("文档平台需要授权后重试。", "Authorize the document provider, then retry."))
                                exportWarnings.append(L10n.tr("PRD 待授权：", "PRD authorization needed: ") + item.title); continue
                            }
                            _ = try pdfStore.setPDFState(id: item.id, state: .generating)
                            let pdf = try await feishu.exportPDF(sourceURL: url, directory: project.appendingPathComponent("PRDDownloads"))
                            try Task.checkCancellation()
                            _ = try await Self.background { try PRDStore(directory: project).attachPDF(id: item.id, pdf) }
                        } catch is CancellationError { throw CancellationError() }
                        catch {
                            _ = try? PRDStore(directory: project).setPDFState(id: item.id, state: .failed,
                                message: L10n.tr("PDF 生成失败，原链接保留，可重试。", "PDF generation failed. The original link is retained; retry is available."))
                            exportWarnings.append(L10n.tr("PRD PDF 未生成：", "PRD PDF not generated: ") + item.title)
                        }
                    }
                }
                exportPhase = L10n.tr("打包设计、截图与 PRD", "Packaging designs, screenshots and PRDs"); exportTotal = 0
                activityText = L10n.tr("正在后台生成 AI 资料包…", "Generating the AI context package in the background…")
                let preparedFiles = files, warnings = exportWarnings
                let requestedScreenshots = screenshotIDs, cachedFallbackIDs = fallbackIDs
                let result = try await Self.background {
                    var ownedResult: URL?
                    do {
                        let result = try AIContextExporter.export(scope: scope, snapshots: snapshots, progress: allProgress, changes: savedChanges, previewFiles: preparedFiles, folder: folder, directory: destination)
                        ownedResult = result
                        try Task.checkCancellation()
                        let prdExport = try PRDStore(directory: project).export(to: result, sectionIDs: scopedSectionIDs, additionalPRDIDs: relatedPRDIDs)
                        _ = try RequirementStore(directory: project).export(to: prdExport, sectionIDs: scopedSectionIDs)
                        let report: [String: Any] = ["requestedNodeIDsByFile": requestedScreenshots,
                            "requestedNodeIDs": folder == nil ? requestedScreenshots[module.fileKey] ?? [] : [],
                            "missingNodeIDs": folder == nil ? (requestedScreenshots[module.fileKey] ?? []).filter { preparedFiles[module.fileKey]?[$0] == nil } : [],
                            "missingImages": requestedScreenshots.flatMap { key, ids in ids.filter { preparedFiles[key]?[$0] == nil }.map { key + ":" + $0 } },
                            "cachedPreviewFallbackNodeIDs": cachedFallbackIDs, "warnings": warnings,
                            "render": L10n.tr("Figma 完整节点 PNG；不是当前视口截屏。请求 scale=1，服务端尺寸限制或缓存可能降低分辨率。", "Full Figma node PNG, not a viewport screenshot. Requested scale=1; server size limits or cached fallbacks may reduce resolution."),
                            "versionVerified": false]
                        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                            .write(to: result.appendingPathComponent("capture-report.json"), options: .atomic)
                        let readme = result.appendingPathComponent("README.md")
                        let supplement = AIExportDocumentation.supplement(isFolder: folder != nil, warnings: warnings)
                        try (String(contentsOf: readme, encoding: .utf8) + supplement).write(to: readme, atomically: true, encoding: .utf8)
                        let prompt = AIInstructionTemplate.render(template: exportPreferences.aiPromptTemplate, values: [
                            "project_name": projectName, "section_name": folder?.title ?? module.name, "figma_url": folder == nil ? module.sourceURL.absoluteString : scope.roots.map { $0.module.sourceURL.absoluteString }.joined(separator: "\n"),
                            "export_path": result.path, "design_version": AIExportDocumentation.designVersion(scope: scope, snapshots: snapshots, isFolder: folder != nil)
                        ])
                        try Self.writeAIInstructions(main: prompt, additional: exportPreferences.aiAdditionalInstructions, directory: result)
                        try Task.checkCancellation()
                        return (result, prompt)
                    } catch {
                        if let ownedResult { try? FileManager.default.removeItem(at: ownedResult) }
                        throw error
                    }
                }
                // A fully written package is a completed result, even if cancel arrives at publication.
                lastAIExportURL = result.0; lastAIExportModuleID = folder == nil ? module.id : nil
                lastAIExportMainPrompt = result.1; lastAIExportAdditional = exportPreferences.aiAdditionalInstructions
                lastAIExportPrompt = AIInstructionTemplate.compose(main: result.1, additional: exportPreferences.aiAdditionalInstructions)
                if exportPreferences.autoCopyExportFolder { copyAIExportFolder() }
                activityText = L10n.tr("AI 资料导出完成", "AI context export complete")
                infoMessage = L10n.tr("AI 资料已导出\(exportPreferences.autoCopyExportFolder ? "，文件夹已复制" : "")。\(warnings.isEmpty ? "" : "部分截图或 PDF 未取得，请检查 capture-report.json。")", "AI context exported\(exportPreferences.autoCopyExportFolder ? "; folder copied" : "").\(warnings.isEmpty ? "" : " Some screenshots or PDFs are missing. Check capture-report.json.")")
                NotificationCenter.default.post(name: .init("FigmanPRDUpdated"), object: nil)
            } catch is CancellationError {
                activityText = L10n.tr("导出已取消", "Export cancelled"); infoMessage = L10n.tr("已取消导出，已有资料包与已缓存图片保留。", "Export cancelled. Existing packages and cached images are retained.")
            } catch { activityText = L10n.tr("AI 资料导出失败", "AI context export failed"); errorMessage = L10n.tr("导出失败：\(error.localizedDescription)", "Export failed: \(error.localizedDescription)") }
        }
    }

    private func captureExportImages(fileKey: String, nodeIDs: [String]) async throws -> (files: [String: URL], fallbackIDs: [String], warnings: [String]) {
        try Task.checkCancellation()
        var files: [String: URL] = [:], fallbackIDs: [String] = [], warnings: [String] = []
        let generation = workspaceGeneration, exportStart = exportStartedAt
        let service = ImageTransferService.shared, client = api
        let limit = min(8, max(1, requestSettings.concurrency))
        var seen: Set<String> = [], completed: Set<String> = [], multiplicity: [String: Int] = [:]
        for id in nodeIDs { multiplicity[id, default: 0] += 1 }
        let uniqueIDs = nodeIDs.filter { seen.insert($0).inserted }
        let destinations = Dictionary(uniqueKeysWithValues: uniqueIDs.map { id in
            (id, cachedPreviewURL(fileKey: fileKey, nodeID: id))
        })
        var completedCount = 0
        if exportStart != nil { exportPhase = L10n.tr("获取截图", "Fetching screenshots"); exportCompleted = 0; exportTotal = nodeIDs.count }
        func checkCurrent() throws {
            try Task.checkCancellation()
            guard workspaceGeneration == generation else { throw CancellationError() }
        }
        func markComplete(_ id: String) {
            guard completed.insert(id).inserted else { return }
            completedCount += multiplicity[id] ?? 1
            if !Task.isCancelled, exportStart != nil, exportStartedAt == exportStart, workspaceGeneration == generation {
                exportPhase = L10n.tr("获取截图", "Fetching screenshots"); exportCompleted = completedCount; exportTotal = nodeIDs.count
            }
        }
        var missing: [String] = []
        for id in uniqueIDs {
            try checkCurrent()
            let full = destinations[id]!.deletingPathExtension().appendingPathExtension("full.png")
            if let cached = try await service.cachedPNG(at: [full], limit: limit) { files[id] = cached.url; markComplete(id) }
            else { missing.append(id) }
        }
        do {
            if !missing.isEmpty, let token = try tokenForSync() {
                captureBatches: for offset in stride(from: 0, to: missing.count, by: requestSettings.previewBatchSize) {
                    try checkCurrent()
                    let batch = Array(missing.dropFirst(offset).prefix(requestSettings.previewBatchSize))
                    activityText = L10n.tr("获取完整截图 · \(completedCount)/\(nodeIDs.count) · 最多 \(limit) 路", "Fetching full screenshots · \(completedCount)/\(nodeIDs.count) · Up to \(limit) concurrent")
                    let urls: [String: URL]
                    do {
                        urls = try await service.withPermit(limit: limit) {
                            try await client.imageURLs(fileKey: fileKey, nodeIDs: batch, scale: 1, token: token)
                        }
                    } catch {
                        if error is CancellationError || Task.isCancelled { throw CancellationError() }
                        warnings.append(L10n.tr("本批完整截图链接未取得：\((error as? FigmaAPIError)?.localizedDescription ?? "网络或来源暂不可用。")", "Full screenshot links for this batch were not obtained: \((error as? FigmaAPIError)?.localizedDescription ?? "Network or source is temporarily unavailable.")"))
                        for id in batch { markComplete(id) }
                        if let error = error as? FigmaAPIError, [.rateLimited, .unauthorized, .forbidden].contains(error.kind) { break captureBatches }
                        continue
                    }
                    var terminalError: FigmaAPIError?
                    try await withThrowingTaskGroup(of: (String, Result<PreparedPNGImage, Error>).self) { group in
                        for id in batch {
                            guard let url = urls[id] else { markComplete(id); continue }
                            let full = destinations[id]!.deletingPathExtension().appendingPathExtension("full.png")
                            group.addTask {
                                do { return (id, .success(try await service.downloadPNG(from: url, to: full, limit: limit))) }
                                catch { return (id, .failure(error)) }
                            }
                        }
                        for try await (id, result) in group {
                            try checkCurrent()
                            switch result {
                            case .success(let prepared): files[id] = prepared.url
                            case .failure(let error):
                                if error is CancellationError { throw CancellationError() }
                                warnings.append(L10n.tr("节点 \(id) 完整截图读取失败。", "Could not fetch the full screenshot for node \(id)."))
                                if let error = error as? FigmaAPIError, [.rateLimited, .unauthorized, .forbidden].contains(error.kind) { terminalError = terminalError ?? error }
                            }
                            markComplete(id)
                        }
                    }
                    if let terminalError { warnings.append(terminalError.localizedDescription); break captureBatches }
                }
            }
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            warnings.append(L10n.tr("完整截图未全部取得：\((error as? FigmaAPIError)?.localizedDescription ?? "授权或本地缓存暂不可用。")", "Some full screenshots were not obtained: \((error as? FigmaAPIError)?.localizedDescription ?? "Authorization or local cache is temporarily unavailable.")"))
        }
        for id in missing where files[id] == nil {
            try checkCurrent()
            let candidates = Self.exportPreviewCandidates(base: destinations[id]!, includeFull: false)
            if let cached = try await service.cachedPNG(at: candidates, limit: limit) {
                files[id] = cached.url; fallbackIDs.append(id)
            }
            markComplete(id)
        }
        try checkCurrent()
        let absent = nodeIDs.filter { files[$0] == nil }
        if !absent.isEmpty { warnings.append(L10n.tr("\(absent.count) 张图未取得；连接 Figma 后重试导出。", "\(absent.count) images were not obtained. Connect Figma and retry export.")) }
        if !fallbackIDs.isEmpty { warnings.append(L10n.tr("\(fallbackIDs.count) 张图使用已有高清或缩略预览缓存；不是本次完整截图，分辨率与版本需核对。", "\(fallbackIDs.count) images use existing detail or thumbnail caches, not freshly captured full renders. Verify their resolution and version.")) }
        return (files, fallbackIDs, warnings)
    }

    func exportScreenshot(fileKey: String, nodeID: String) {
        guard !isBusy else { return }
        beginExport(L10n.tr("获取截图", "Fetching screenshots"))
        let destination = screenshotDirectory
        exportTask = Task {
            defer { finishExport() }
            do {
                let capture = try await captureExportImages(fileKey: fileKey, nodeIDs: [nodeID])
                try Task.checkCancellation()
                guard let source = capture.files[nodeID] else { errorMessage = L10n.tr("未取得此节点截图。请连接 Figma 后重新导出。", "No screenshot was obtained for this node. Connect Figma and export again."); return }
                exportPhase = L10n.tr("保存 PNG", "Saving PNG"); exportTotal = 0
                let file = try await Self.background {
                    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
                    let file = destination.appendingPathComponent("layrune-\(nodeID.replacingOccurrences(of: ":", with: "-"))-\(UUID().uuidString.prefix(8)).png")
                    try FileManager.default.copyItem(at: source, to: file)
                    return file
                }
                NSWorkspace.shared.activateFileViewerSelecting([file])
                activityText = L10n.tr("截图导出完成", "Screenshot export complete"); infoMessage = L10n.tr("截图已导出。", "Screenshot exported.") + capture.warnings.joined(separator: " ")
            } catch is CancellationError { activityText = L10n.tr("截图导出已取消", "Screenshot export cancelled"); infoMessage = L10n.tr("已取消，已有截图与缓存保留。", "Cancelled. Existing screenshots and cache are retained.") }
            catch { errorMessage = L10n.tr("截图导出失败：\(error.localizedDescription)", "Screenshot export failed: \(error.localizedDescription)") }
        }
    }

    func copyAIExportFolder() {
        guard let url = lastAIExportURL else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects([url as NSURL])
        infoMessage = L10n.tr("资料文件夹已复制，可粘贴到 Finder 或支持文件附件的应用。", "Materials folder copied. Paste it into Finder or an app that accepts file attachments.")
    }
    func copyAIExportPrompt() {
        guard let prompt = lastAIExportPrompt else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(prompt, forType: .string)
        infoMessage = L10n.tr("AI 说明已复制，可粘贴到 Codex。", "AI instructions copied. Paste them into Codex.")
    }

    func updateAIExportInstructions(main: String, additional: String) throws {
        guard let directory = lastAIExportURL else { throw CocoaError(.fileNoSuchFile) }
        try Self.writeAIInstructions(main: main, additional: additional, directory: directory)
        lastAIExportMainPrompt = main; lastAIExportAdditional = additional
        lastAIExportPrompt = AIInstructionTemplate.compose(main: main, additional: additional)
        infoMessage = L10n.tr("本次 AI 说明已保存；复制时会带上用户补充要求。", "AI instructions saved. Copying will include your additional requirements.")
    }

    nonisolated private static func writeAIInstructions(main: String, additional: String, directory: URL) throws {
        let full = AIInstructionTemplate.compose(main: main, additional: additional)
        let request = directory.appendingPathComponent("AI-REQUEST.md")
        let notes = directory.appendingPathComponent("USER-NOTES.md")
        for file in [request, notes] {
            if let values = try? file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey]),
               values.isSymbolicLink == true || values.isRegularFile == false {
                throw CocoaError(.fileWriteInvalidFileName)
            }
        }
        try full.write(to: request, atomically: true, encoding: .utf8)
        // The combined request is authoritative; this separate file makes user additions easy to inspect.
        try additional.write(to: notes, atomically: true, encoding: .utf8)
    }

    static func isFeishuURL(_ url: URL) -> Bool { DocumentServiceBrand.detect(url: url) != nil }
    func isDocumentConnected(brand: DocumentServiceBrand) -> Bool { documentStatuses[brand]?.isConnected == true }
    func documentConnectionNeeded(for url: URL) async -> Bool {
        guard let brand = DocumentServiceBrand.detect(url: url) else { return false }
        await checkFeishuConnection(brand: brand)
        return !isDocumentConnected(brand: brand)
    }
    func checkFeishuConnection(brand: DocumentServiceBrand = .feishu) async {
        guard !feishuBusy else { return }; feishuBusy = true
        defer { feishuBusy = false }
        let status = await feishu.status(brand: brand)
        documentStatuses[brand] = status; feishuStatus = status.detail
    }
    func ensureFeishuConnection(brand: DocumentServiceBrand = .feishu) async -> Bool {
        await checkFeishuConnection(brand: brand)
        if isDocumentConnected(brand: brand) { return true }
        await connectFeishu(brand: brand)
        return !Task.isCancelled && isDocumentConnected(brand: brand)
    }
    func connectFeishu(brand: DocumentServiceBrand = .feishu) async {
        await runDocumentConnection(brand: brand, configuring: false)
    }
    func configureDocumentService(brand: DocumentServiceBrand) async {
        await runDocumentConnection(brand: brand, configuring: true)
    }
    private func runDocumentConnection(brand: DocumentServiceBrand, configuring: Bool) async {
        guard !feishuBusy else { return }
        feishuBusy = true; documentAuthorizationURL = nil; documentAuthorizationBrand = brand
        let id = UUID(); documentAuthorizationID = id; documentAuthorizationCancelled = false
        feishuStatus = L10n.tr("正在准备 \(brand.title) 授权链接…", "Preparing the \(brand.title) authorization link…")
        documentStatuses[brand] = .init(isConnected: false, detail: feishuStatus, cliAvailable: true)
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let reportURL: @Sendable (URL) -> Void = { [weak self] url in
                    Task { @MainActor [weak self] in
                        guard let self, self.documentAuthorizationID == id, !self.documentAuthorizationCancelled else { return }
                        self.documentAuthorizationURL = url
                        let opened = NSWorkspace.shared.open(url)
                        self.feishuStatus = opened ? L10n.tr("浏览器已打开，请完成 \(brand.title) 授权。", "Browser opened. Complete \(brand.title) authorization.") : L10n.tr("未能自动打开浏览器，请点击下方授权链接或扫码。", "Could not open the browser automatically. Use the authorization link below or scan the code.")
                        self.documentStatuses[brand] = .init(isConnected: false, detail: self.feishuStatus, cliAvailable: true)
                    }
                }
                if configuring { try await self.feishu.configure(brand: brand, onAuthorizationURL: reportURL) }
                try Task.checkCancellation()
                try await self.feishu.authorize(brand: brand, onAuthorizationURL: reportURL)
                try Task.checkCancellation()
                let status = await self.feishu.status(brand: brand)
                self.documentStatuses[brand] = status; self.feishuStatus = status.detail
            } catch {
                self.feishuStatus = Task.isCancelled ? L10n.tr("授权已取消，可随时重新连接。", "Authorization cancelled. You can reconnect anytime.") : error.localizedDescription
                self.documentStatuses[brand] = .init(isConnected: false, detail: self.feishuStatus, cliAvailable: true)
            }
        }
        documentAuthorizationTask = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if documentAuthorizationID == id {
            documentAuthorizationTask = nil; documentAuthorizationID = nil
            documentAuthorizationURL = nil; documentAuthorizationBrand = nil; feishuBusy = false
        }
    }
    func cancelDocumentAuthorization() {
        documentAuthorizationTask?.cancel()
        documentAuthorizationURL = nil
        documentAuthorizationCancelled = true
    }

    func generatePRDPDF(_ item: PRDAttachment, project: URL) { generatePRDPDFBatch([item], project: project) }

    func generatePRDPDFBatch(_ items: [PRDAttachment], project: URL) {
        guard !isBusy, !items.isEmpty else { return }
        isBusy = true; activityText = L10n.tr("准备 PRD PDF…", "Preparing PRD PDFs…")
        Task {
            defer { isBusy = false; NotificationCenter.default.post(name: .init("FigmanPRDUpdated"), object: nil) }
            var attemptedBrands: Set<DocumentServiceBrand> = [], successes = 0, failures = 0
            let disk = PRDStore(directory: project)
            var seen: Set<String> = []
            for item in items where seen.insert(item.id).inserted {
                do {
                    guard let raw = item.sourceURL, let url = URL(string: raw), let brand = DocumentServiceBrand.detect(url: url) else { continue }
                    _ = try disk.setPDFState(id: item.id, state: .generating)
                    NotificationCenter.default.post(name: .init("FigmanPRDUpdated"), object: nil)
                    if attemptedBrands.insert(brand).inserted { await checkFeishuConnection(brand: brand) }
                    guard isDocumentConnected(brand: brand) else {
                        _ = try disk.setPDFState(id: item.id, state: .awaitingAuthorization,
                            message: L10n.tr("请先连接对应文档平台，再点重试。", "Connect the document provider, then retry."))
                        failures += 1; continue
                    }
                    activityText = L10n.tr("生成 PDF：", "Generating PDF: ") + item.title
                    let pdf = try await feishu.exportPDF(sourceURL: url, directory: project.appendingPathComponent("PRDDownloads"))
                    _ = try disk.attachPDF(id: item.id, pdf); successes += 1
                } catch {
                    failures += 1
                    _ = try? disk.setPDFState(id: item.id, state: .failed,
                        message: L10n.tr("生成失败，原链接保留；请检查文档权限后重试。", "Generation failed. The link is retained; check document access and retry."))
                }
                NotificationCenter.default.post(name: .init("FigmanPRDUpdated"), object: nil)
            }
            infoMessage = L10n.tr("PDF 已完成 \(successes) 份，\(failures) 份待处理；每份资料旁可查看状态并重试。", "PDFs ready: \(successes); need attention: \(failures). Check each document's status and retry individually.")
        }
    }

    func showAIExportInFinder() { if let url = lastAIExportURL { NSWorkspace.shared.activateFileViewerSelecting([url]) } }

    @discardableResult
    private func saveSettings() -> Bool {
        guard !storageFailure, !loadingSettings, !selectedProjectID.isEmpty else { return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(settings).write(to: directory.appendingPathComponent("settings.json"), options: .atomic)
            return true
        } catch { errorMessage = L10n.tr("设置保存失败：\(error.localizedDescription)", "Could not save settings: \(error.localizedDescription)"); return false }
    }

    private func configureTimer() {
        timer?.invalidate(); timer = nil; nextAutomaticSyncAt = nil
        automaticTimerGeneration = UUID()
        let timerGeneration = automaticTimerGeneration
        guard automaticSync, requestSettings.backgroundMode != .manual, !offlineTest, !storageFailure else { return }
        let interval = TimeInterval(requestSettings.syncIntervalMinutes * 60)
        nextAutomaticSyncAt = Date().addingTimeInterval(interval)
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.automaticTimerGeneration == timerGeneration,
                      self.automaticSync, self.requestSettings.backgroundMode != .manual else { return }
                self.nextAutomaticSyncAt = Date().addingTimeInterval(interval)
                await self.performAutomaticSync()
            }
        }
    }

    /// Background work never opens authorization/import panels or bypasses request preferences.
    func performAutomaticSync() async {
        guard automaticSync, requestSettings.backgroundMode != .manual, !offlineTest, !storageFailure,
              hasCredential, !credentialNeedsUnlock, !isBusy, hasDesignSyncSources else { return }
        if requestSettings.backgroundMode == .checkOnly { await checkRemoteUpdates(allowAuthorizationPrompt: false) }
        else { await syncNow(allowAuthorizationPrompt: false) }
    }
}
