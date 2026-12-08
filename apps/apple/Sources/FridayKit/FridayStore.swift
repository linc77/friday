import Foundation
import SwiftUI
import Observation
#if os(iOS)
import UIKit
#endif

@MainActor
@Observable
final class FridayStore {
    var ideas: [Idea] = []
    var projects: [Project] = [] { didSet { sidebarDataGeneration += 1 } }
    var tasks: [WorkItem] = [] { didSet { sidebarDataGeneration += 1; taskSummaryIndex = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last }); observeGuideRuns() } }
    // Separate from the server revision: a snapshot or local replacement can
    // change sidebar inputs without advancing the remote sequence.
    private(set) var sidebarDataGeneration = 0
    var reviewGuideNotices: [TaskGuideNotice] = []
    var changeRequestDraftHandoff: TaskChangeRequestDraftHandoff?
    var reviewGuideComposerHandoff: TaskGuideComposerHandoff?
    var reviewGuideHandoffOutcome: TaskGuideHandoffOutcome?
    var reviewGuideOpenRequest: TaskGuideOpenRequest?
    @ObservationIgnored var presentedReviewGuideURL: String?
    @ObservationIgnored private var guideNoticeTracker = TaskGuideNoticeTracker()
    @ObservationIgnored private var guideNoticeScope = ""
    private func observeGuideRuns() {
        let scope = connectionIdentity
        if guideNoticeScope != scope { guideNoticeScope = scope; reviewGuideNotices = []; reviewGuideOpenRequest = nil; presentedReviewGuideURL = nil; reviewGuideComposerHandoff = nil; reviewGuideHandoffOutcome = nil }
        let notices = guideNoticeTracker.observe(tasks: tasks, scope: scope)
        var activeURLs = Set<String>()
        for task in tasks { for run in task.changeRequestGuideRuns ?? [] where run.active { activeURLs.insert(run.url) } }
        let taskIDs = Set(tasks.map(\.id))
        reviewGuideNotices.removeAll { activeURLs.contains($0.url) || !taskIDs.contains($0.taskID) }
        reviewGuideNotices.append(contentsOf: notices.filter { $0.url != presentedReviewGuideURL })
        if reviewGuideNotices.count > 10 { reviewGuideNotices.removeFirst(reviewGuideNotices.count - 10) }
    }
    var revision = 0
    private(set) var textGenerationSettingsVersion: Int?
    private(set) var taskSidebarOrderingSupported = false
    private(set) var taskExistingWorkspaceSupported = false
    private(set) var taskComposerCommandsSupported = false
    private(set) var taskArchiveLifecycleSupported = false
    private(set) var providerResetCreditsSupported = false
    private(set) var providerInstances: [ProviderInstanceInfo] = ProviderInstanceInfo.defaults
    private(set) var providerConfigurationVersions: [String: Int] = [:]
    private(set) var providerUsageSnapshots: [String: TaskProviderUsageLimits] = [:]
    private(set) var usageLimitSources: [TaskUsageSourceSnapshot] = []
    private(set) var usageLimitSourcesSupported = false
    private(set) var taskSidebarWorkingSupported = false
    private(set) var taskSidebarProjectScopesSupported = false
    private(set) var taskScratchWorkspaceSupported = false
    private(set) var scratchWorkspaceRoot: String?
    private(set) var namedProjectCreationSupported = false
    private(set) var newProjectsRoot: String?
    private(set) var projectRepositoryOperationsSupported = false
    private(set) var projectRepositoryOperations: [ProjectRepositoryOperation] = []
    private(set) var taskAutoSettlementSupported = false
    private(set) var taskBackgroundCommandsSupported = false
    private(set) var taskNativeBackgroundSupported = false
    private(set) var taskBackgroundSettlementSupported = false
    private(set) var taskSettlementSettingsVersion: Int?
    private(set) var sourceControlPreferencesVersion: Int?
    var sidebarWorkingShelfEnabled = false {
        didSet {
            guard oldValue != sidebarWorkingShelfEnabled else { return }
            UserDefaults.standard.set(sidebarWorkingShelfEnabled, forKey: FridayPreferenceKeys.workingShelfEnabled)
            observeSidebarActivity()
        }
    }
    private(set) var sidebarInboxReturns = TaskInboxReturnTracker()
    @ObservationIgnored private var sidebarPreferenceObserver: NSObjectProtocol?
    private(set) var snapshotIdentity = ""
    var connectionIdentity: String { connection.server + "\n" + String(connection.token.hashValue) }
    private var serviceIdentity = TaskServiceIdentity()
    var assistantCitationNavigation: TaskCitationNavigationRequest?
    var serviceId: String? { serviceIdentity.value(for: connectionIdentity) }
    var memories: [MemoryItem] = []
    var agents: [AgentInfo] = []
    var devices: [Device] = []
    var deviceId = ""
    var connected = false
    var notesSupported = false
    private(set) var hasInitialSnapshot = false
    private(set) var taskHistoryGeneration = 0
    private(set) var taskStreamErrors: [String: String] = [:]
    var error: String?
    var outbox: [OutboxIdea] = []
    var noteSyncErrors = NoteSyncErrors()
    var delegatingIdeas: Set<String> = []
    let connection = Connection()
    let taskUndo = TaskActionUndo()
    let browserClientID=UUID()
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var streamConnecting = false
    @ObservationIgnored private var overviewEtag: String?
    @ObservationIgnored private var cachedDetailChecked: Set<String> = []
    @ObservationIgnored private let snapshotCache: ClientSnapshotCache
    private let snapshotDecoding = TaskStreamDecoding()
    @ObservationIgnored private var taskStreamState = TaskStreamState()
    @ObservationIgnored private var taskSummaryIndex: [String: WorkItem] = [:]
    @ObservationIgnored private let taskChanges = TaskObservation()
    @ObservationIgnored private var streamIdentity: String?
    private(set) var taskStreamSession: String?
    @ObservationIgnored private var taskViewHistories = TaskViewHistoryCache()
    @ObservationIgnored private var taskLeases: [String: Set<UUID>] = [:]
    @ObservationIgnored private var taskStreams: [String: (token: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var noteSyncTask: Task<Void, Never>?
    @ObservationIgnored private var noteRetryTask: Task<Void, Never>?
    @ObservationIgnored private var noteFlushTask: Task<Void, Never>?
    @ObservationIgnored private var noteSyncSchedule = NoteSyncSchedule()
    @ObservationIgnored private var noteRetryAttempt = 0
    @ObservationIgnored private var noteStorageReady = false
    @ObservationIgnored private var noteStorageLoadFailed = false
    @ObservationIgnored private var retryNoteImageUploads: Set<String> = []
    @ObservationIgnored private var noteSyncState = NoteSyncState()
    #if os(iOS)
    @ObservationIgnored private var backgroundSyncTaskID: UIBackgroundTaskIdentifier = .invalid
    #endif
    var notes: [Idea] {
        let pendingIDs = Set(outbox.map(\.id))
        return (outbox.map(\.note) + ideas.filter { !pendingIDs.contains($0.id) })
            .sorted { ($0.updatedAt ?? $0.createdAt) > ($1.updatedAt ?? $1.createdAt) }
    }
    init(loadLocalState: Bool = true, snapshotCache: ClientSnapshotCache = .shared) {
        self.snapshotCache = snapshotCache
        guard loadLocalState else { noteStorageReady = true; return }
        do {
            let database = try ClientNoteDatabase.shared.get()
            if let data = try database.outbox() {
                outbox = try JSONDecoder().decode([OutboxIdea].self, from: data)
                noteStorageReady = true
            } else if let data = UserDefaults.standard.data(forKey: "friday.outbox") {
                outbox = try JSONDecoder().decode([OutboxIdea].self, from: data)
                // Keep legacy preferences/files until the complete envelope and
                // all local originals have committed successfully.
                if persistOutbox(outbox) { UserDefaults.standard.removeObject(forKey: "friday.outbox") }
            } else { noteStorageReady = true }
        } catch { noteStorageLoadFailed = true; self.error = error.localizedDescription }
        sidebarWorkingShelfEnabled = UserDefaults.standard.bool(forKey: FridayPreferenceKeys.workingShelfEnabled)
        sidebarPreferenceObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: UserDefaults.standard, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let enabled = UserDefaults.standard.bool(forKey: FridayPreferenceKeys.workingShelfEnabled)
                if enabled != self.sidebarWorkingShelfEnabled { self.sidebarWorkingShelfEnabled = enabled }
            }
        }
        restoreCachedSnapshot()
    }
    deinit {
        if let sidebarPreferenceObserver {NotificationCenter.default.removeObserver(sidebarPreferenceObserver)}
        let owner=browserClientID
        Task { @MainActor in TaskBrowserSessions.shared.close(owner:owner) }
    }
    private func observeSidebarActivity() {
        let context = connectionIdentity + "\n" + (taskStreamSession ?? "legacy")
        sidebarInboxReturns.observe(sidebarWorkingShelfEnabled && snapshotIdentity == connectionIdentity ? tasks : nil, context: context, now: .now)
    }
    @discardableResult
    func restoreCachedSnapshot() -> Bool {
        let server = connection.server; let token = connection.token
        guard !server.isEmpty, !token.isEmpty,
              let cached = snapshotCache.loadOverview(server: server, token: token),
              let state = try? JSONDecoder().decode(Snapshot.self, from: cached.data) else { return false }
        let identity = connectionIdentity
        taskStreamState.seedCached(state, scope: identity)
        cachedDetailChecked = []
        applySnapshotFields(state, identity: identity)
        overviewEtag = cached.etag
        hasInitialSnapshot = true
        return true
    }
    private func clearCachedState(server: String, token: String) {
        snapshotCache.clear(server: server, token: token)
        overviewEtag = nil
        cachedDetailChecked = []
        if connection.server == server && connection.token == token {
            taskStreamState = TaskStreamState()
            snapshotIdentity = ""
            ideas = []; tasks = []; projects = []; memories = []; agents = []; devices = []; deviceId = ""
            taskStreamSession = nil
            hasInitialSnapshot = false
            taskChanges.invalidateAll()
        }
    }
    func importSharedIdeas(flush: Bool = true) async {
        #if os(iOS)
        if let group = Bundle.main.object(forInfoDictionaryKey: "FridayAppGroup") as? String,
           !group.isEmpty,
           let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) {
            let directory = root.appendingPathComponent("Ideas", isDirectory: true)
            for url in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] where url.pathExtension == "json" {
                guard let data = try? Data(contentsOf: url), let idea = try? JSONDecoder().decode(OutboxIdea.self, from: data) else { continue }
                var pending = outbox
                if !pending.contains(where: { $0.id == idea.id }) { pending.append(idea) }
                guard persistOutbox(pending) else { continue }
                try? FileManager.default.removeItem(at: url)
            }
        }
        if flush, !outbox.isEmpty { await flushOutbox() }
        #endif
    }
    func handleSceneDidBecomeActive(fromBackground: Bool) async {
        #if os(iOS)
        endBackgroundNoteSync()
        #endif
        await importSharedIdeas(flush: false)
        let needsConnect = streamTask == nil || streamTask?.isCancelled == true || streamIdentity != connectionIdentity
        // Avoid cancelling an in-flight cold-start initial connect when iOS
        // transitions scenePhase from .inactive to .active right after launch.
        if !fromBackground && !needsConnect && streamConnecting {
            return
        }
        #if os(iOS)
        if fromBackground && !needsConnect {
            await connect(force: true, preserveConnectedState: connected)
            return
        }
        #endif
        if needsConnect || !connected {
            await connect(force: !connected && !needsConnect)
            return
        }
        await refresh()
        if !outbox.isEmpty {
            noteRetryAttempt = 0
            await flushOutbox()
        }
    }
    #if os(iOS)
    private func endBackgroundNoteSync() {
        guard backgroundSyncTaskID != .invalid else { return }
        let id = backgroundSyncTaskID
        backgroundSyncTaskID = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }
    func syncOutboxInBackground() {
        guard !outbox.isEmpty || noteFlushTask != nil || noteSyncTask != nil else { return }
        endBackgroundNoteSync()
        backgroundSyncTaskID = UIApplication.shared.beginBackgroundTask(withName: "FridayNoteSync") { [weak self] in
            Task { @MainActor [weak self] in self?.endBackgroundNoteSync() }
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.endBackgroundNoteSync() }
            self.noteSyncTask?.cancel()
            self.noteSyncTask = nil
            self.noteRetryTask?.cancel()
            self.noteRetryTask = nil
            await self.flushOutbox()
        }
    }
    #endif
    private func applySnapshotFields(_ state: Snapshot, identity: String) {
        snapshotIdentity = identity
        ideas = state.ideas; tasks = state.tasks; projects = state.projects; memories = state.memories
        taskStreamSession = taskStreamState.session
        taskChanges.invalidateAll()
        if !noteStorageReady, !noteStorageLoadFailed, persistOutbox(outbox) {
            UserDefaults.standard.removeObject(forKey: "friday.outbox")
        }
        TaskBrowserSessions.shared.reconcile(owner:browserClientID,connection:identity,taskIDs:Set(tasks.map(\.id)))
        taskViewHistories.retain(Set(tasks.map(\.id)))
        revision = state.revision
        textGenerationSettingsVersion = state.textGenerationSettingsVersion
        taskSidebarOrderingSupported = state.taskSidebarOrderingSupported == true
        taskExistingWorkspaceSupported = state.taskExistingWorkspaceSupported == true
        taskComposerCommandsSupported = state.taskComposerCommandsSupported == true
        taskArchiveLifecycleSupported = state.taskArchiveLifecycleSupported == true
        providerResetCreditsSupported = state.providerResetCreditsSupported == true
        providerConfigurationVersions = state.providerConfigurationVersions ?? [:]
        providerUsageSnapshots = state.providerUsageSnapshots ?? [:]
        usageLimitSources = state.usageLimitSources ?? []
        usageLimitSourcesSupported = state.usageLimitSourcesSupported == true
        taskSidebarWorkingSupported = state.taskSidebarWorkingSupported == true
        taskSidebarProjectScopesSupported = state.taskSidebarProjectScopesSupported == true
        taskScratchWorkspaceSupported = state.taskScratchWorkspaceSupported == true
        scratchWorkspaceRoot = state.scratchWorkspaceRoot
        namedProjectCreationSupported = state.namedProjectCreationSupported == true
        newProjectsRoot = state.newProjectsRoot
        projectRepositoryOperationsSupported = state.projectRepositoryOperationsSupported == true
        projectRepositoryOperations = state.projectRepositoryOperations ?? []
        taskAutoSettlementSupported = state.taskAutoSettlementSupported == true
        taskBackgroundCommandsSupported = state.taskBackgroundCommandsSupported == true
        taskNativeBackgroundSupported = state.taskNativeBackgroundSupported == true
        taskBackgroundSettlementSupported = state.taskBackgroundSettlementSupported == true
        taskSettlementSettingsVersion = state.taskSettlementSettingsVersion
        sourceControlPreferencesVersion = state.sourceControlPreferencesVersion
        observeSidebarActivity()
        if let agents = state.agents { self.agents = agents }
        if let devices = state.devices { self.devices = devices }
        if let id = state.deviceId { deviceId = id }
        serviceIdentity.observe(state.serviceId, connection: identity, authoritative: state.deviceId != nil)
        if let version = state.notesVersion { notesSupported = version >= 1 }
        else if state.deviceId != nil { notesSupported = false }
        taskHistoryGeneration = taskStreamState.historyGeneration
    }
    func apply(_ state: Snapshot, sourceSession: String? = nil) {
        let identity = connectionIdentity
        if snapshotIdentity == identity, !taskStreamState.isSeededFromCache, taskStreamState.session != sourceSession, taskStreamState.session != state.taskStreamSession { return }
        let previousSession = taskStreamState.session
        let previousHistoryGeneration = taskStreamState.historyGeneration
        guard taskStreamState.accept(state, scope: identity) else { return }
        if previousSession != taskStreamState.session { stopTaskStreams() }
        if snapshotIdentity != identity || previousHistoryGeneration != taskStreamState.historyGeneration { taskViewHistories = TaskViewHistoryCache() }
        applySnapshotFields(state, identity: identity)
        hasInitialSnapshot = true
        snapshotCache.retainDetails(ids: Set(tasks.map(\.id)), server: connection.server, token: connection.token)
        taskStreamState.limitDetails(keeping: Set(taskLeases.keys))
        reconcileTaskStreams()
    }
    func connect(force: Bool = false, preserveConnectedState: Bool = false) async {
        guard force || streamTask == nil || streamTask?.isCancelled == true || streamIdentity != connectionIdentity else { return }
        let switchedIdentity = streamIdentity != nil && streamIdentity != connectionIdentity
        TaskBrowserSessions.shared.reconcile(owner:browserClientID,connection:connectionIdentity)
        streamTask?.cancel()
        if !preserveConnectedState || switchedIdentity {
            stopTaskStreams()
            connected = false
            notesSupported = false
        }
        noteRetryTask?.cancel(); noteRetryTask = nil; noteRetryAttempt = 0
        if switchedIdentity {
            noteSyncTask?.cancel(); noteSyncTask = nil
            noteSyncSchedule.reset()
            overviewEtag = nil
            cachedDetailChecked = []
            hasInitialSnapshot = false
            _ = restoreCachedSnapshot()
        }
        noteSyncErrors.useScope(connectionIdentity)
        #if os(macOS)
        if connection.token.isEmpty {
            let fresh = Connection(); if fresh.server == connection.server { connection.token = fresh.token }
        }
        #endif
        streamIdentity = connectionIdentity
        streamConnecting = true
        streamTask = Task {
            while !Task.isCancelled {
                #if os(macOS)
                if connection.token.isEmpty {
                    let fresh = Connection(); if fresh.server == connection.server { connection.token = fresh.token }
                }
                #endif
                do {
                    let identity = connectionIdentity; let server = connection.server; let token = connection.token; let source = taskStreamState.session
                    let result = try await overviewSnapshot()
                    if Task.isCancelled || connectionIdentity != identity { return }
                    let currentSession: String?
                    switch result {
                    case .unchanged:
                        taskStreamState.confirmCachedFresh()
                        currentSession = taskStreamState.session
                        hasInitialSnapshot = true
                    case .updated(let snapshot, let rawData, let etag):
                        overviewEtag = etag
                        apply(snapshot, sourceSession: source)
                        snapshotCache.saveOverview(rawData, etag: etag, server: server, token: token)
                        currentSession = snapshot.taskStreamSession
                    }
                    connected = true; error = nil; streamConnecting = false
                    reconcileTaskStreams()
                    #if os(iOS)
                    Task {
                        try? await Task.sleep(for: .seconds(2))
                        await HealthSync.shared.sync()
                    }
                    #endif
                    noteRetryAttempt = 0
                    if !outbox.isEmpty { Task { await self.flushOutbox() } }
                    guard connectionIdentity == identity else { return }
                    let eventsPath: String
                    if let currentSession {
                        var query = URLComponents()
                        var items = [URLQueryItem(name: "compactConversations", value: "1"), URLQueryItem(name: "session", value: currentSession)]
                        if let etag = overviewEtag { items.append(URLQueryItem(name: "etag", value: etag)) }
                        query.queryItems = items
                        eventsPath = "/api/overview/events?" + (query.percentEncodedQuery ?? "")
                    } else {
                        eventsPath = "/api/events?history=turns&compactItems=1&itemHistory=1"
                    }
                    var request = try connection.request(eventsPath); request.timeoutInterval = 45
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    let sseStatus = (response as? HTTPURLResponse)?.statusCode
                    if sseStatus == 401 { clearCachedState(server: server, token: token) }
                    guard sseStatus == 200 else { throw ConnectionError.message("连接授权已失效，请重新配对") }
                    let decoder = TaskStreamDecoding()
                    for try await line in bytes.sseLines {
                        if Task.isCancelled || connectionIdentity != identity { return }
                        if let payload = try await decoder.readWorkspacePayload(line) {
                            if Task.isCancelled || connectionIdentity != identity { return }
                            switch payload.update {
                            case .snapshot(let state):
                                overviewEtag = nil
                                apply(state, sourceSession: currentSession)
                                snapshotCache.saveOverview(payload.data, etag: nil, server: server, token: token)
                            case .summaries(let patch):
                                overviewEtag = nil
                                if !applyTaskSummaryPatch(patch, scope: identity) { throw ConnectionError.message("任务列表已改变，正在重新加载。") }
                            }
                        }
                    }
                    connected = false
                } catch {
                    if Task.isCancelled { return }
                    streamConnecting = false
                    stopTaskStreams()
                    connected = false; self.error = error.localizedDescription
                }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }
    func refresh() async {
        let server = connection.server; let token = connection.token; let source = taskStreamState.session
        do {
            let result = try await overviewSnapshot()
            guard connection.server == server, connection.token == token else { return }
            switch result {
            case .unchanged:
                hasInitialSnapshot = true; error = nil
            case .updated(let state, let rawData, let etag):
                overviewEtag = etag
                apply(state, sourceSession: source); error = nil
                snapshotCache.saveOverview(rawData, etag: etag, server: server, token: token)
            }
        } catch { if connection.server == server, connection.token == token { self.error = error.localizedDescription } }
    }
    private enum OverviewFetchResult {
        case unchanged
        case updated(Snapshot, data: Data, etag: String?)
    }
    private func overviewSnapshot() async throws -> OverviewFetchResult {
        let server = connection.server; let token = connection.token
        var req = try connection.request("/api/overview?compactConversations=1")
        if snapshotIdentity == connectionIdentity, let etag = overviewEtag {
            req.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode
        if status == 304, snapshotIdentity == connectionIdentity {
            return .unchanged
        }
        if status == 401 {
            clearCachedState(server: server, token: token)
            throw ConnectionError.message((try? JSONDecoder().decode(APIError.self, from: data).error) ?? "连接授权已失效，请重新配对")
        }
        if status == 404 {
            let legacy = try await connection.data("/api/state?history=turns&compactItems=1&itemHistory=1")
            let decoded = try await snapshotDecoding.decode(Snapshot.self, from: legacy)
            return .updated(decoded, data: legacy, etag: nil)
        }
        guard status == 200 else { throw ConnectionError.message((try? JSONDecoder().decode(APIError.self, from: data).error) ?? "服务暂时无法响应") }
        let etag = http?.value(forHTTPHeaderField: "ETag")
        let decoded = try await snapshotDecoding.decode(Snapshot.self, from: data)
        return .updated(decoded, data: data, etag: etag)
    }
    @discardableResult
    func applyTaskSummaryPatch(_ patch: TaskSummaryPatch, scope: String) -> Bool {
        guard let changed = taskStreamState.apply(patch, to: tasks, scope: scope) else { return false }
        tasks = changed
        taskChanges.invalidate(Set(patch.tasks.map(\.id) + patch.removed))
        revision = patch.sequence
        observeSidebarActivity()
        taskViewHistories.retain(Set(tasks.map(\.id)))
        for id in patch.removed { snapshotCache.removeDetail(id, server: connection.server, token: connection.token) }
        reconcileTaskStreams()
        return true
    }
    @discardableResult
    func applyTaskDetail(_ frame: TaskDetailSnapshot, for id: String, scope: String) -> Bool {
        guard taskStreamState.accept(frame, for: id, summaries: tasks, scope: scope) else { return false }
        taskStreamState.limitDetails(keeping: Set(taskLeases.keys))
        taskChanges.invalidate([id])
        return true
    }
    func taskRevision(_ id: String) -> Int { taskChanges.revision(id) }
    func taskDetail(_ id: String) -> WorkItem? {
        _ = taskChanges.revision(id)
        if let existing = taskStreamState.task(id, summary: taskSummaryIndex[id], scope: connectionIdentity) {
            return existing
        }
        if taskSummaryIndex[id]?.contentOmitted == true, !cachedDetailChecked.contains(id) {
            cachedDetailChecked.insert(id)
            if let data = snapshotCache.loadDetail(id, server: connection.server, token: connection.token),
               let frame = try? JSONDecoder().decode(TaskDetailSnapshot.self, from: data),
               taskStreamState.seedCachedDetail(frame, for: id, summaries: tasks, scope: connectionIdentity) {
                return taskStreamState.task(id, summary: taskSummaryIndex[id], scope: connectionIdentity)
            }
        }
        return nil
    }
    func taskViewHistory(_ id: String, scope: String) -> TaskViewHistoryCache.Entry? {
        guard let task = taskDetail(id) else { return nil }; return taskViewHistories.load(task: task, scope: scope)
    }
    func saveTaskViewHistory(_ id: String, scope: String, history: TaskHistoryWindow, conversation: TaskConversationWindow) {
        guard let task = taskDetail(id), tasks.first(where: { $0.id == id })?.history?.epoch == (task.conversationHistory?.epoch ?? task.history?.epoch) else { return }
        taskViewHistories.save(task: task, scope: scope, history: history, conversation: conversation)
    }
    func taskWasRemoved(_ id: String) -> Bool { taskStreamState.isRemoved(id) || snapshotIdentity == connectionIdentity && connected && !tasks.contains { $0.id == id } }
    // Each visible window owns a lease. Detaching one window never cancels
    // another viewer or any Durable task, queue or provider process.
    func followTask(_ id: String) async {
        let lease = UUID(); taskLeases[id, default: []].insert(lease); taskStreamState.touch(id); reconcileTaskStreams()
        defer {
            taskLeases[id]?.remove(lease)
            if taskLeases[id]?.isEmpty == true { taskLeases.removeValue(forKey: id); taskStreams.removeValue(forKey: id)?.task.cancel() }
            taskStreamState.limitDetails(keeping: Set(taskLeases.keys))
        }
        while !Task.isCancelled { do { try await Task.sleep(for: .seconds(60)) } catch { return } }
    }
    private func stopTaskStreams() { for stream in taskStreams.values { stream.task.cancel() }; taskStreams = [:] }
    private func reconcileTaskStreams() {
        let available = Set(tasks.filter { $0.contentOmitted == true }.map(\.id))
        for id in Array(taskStreams.keys) where !available.contains(id) || taskLeases[id]?.isEmpty != false { taskStreams.removeValue(forKey: id)?.task.cancel() }
        guard let session = taskStreamState.session else { return }
        for id in taskLeases.keys where available.contains(id) && taskStreams[id] == nil {
            let token = UUID(); let identity = connectionIdentity
            let task = Task { await runTaskStream(id, token: token, identity: identity, session: session) }
            taskStreams[id] = (token, task)
        }
    }
    private func runTaskStream(_ id: String, token: UUID, identity: String, session: String) async {
        let component = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~")); let encoded = id.addingPercentEncoding(withAllowedCharacters: component) ?? id
        let route = "/api/tasks/" + encoded
        let server = connection.server; let authToken = connection.token
        func current() -> Bool { !Task.isCancelled && connectionIdentity == identity && taskStreamState.session == session && taskStreams[id]?.token == token && tasks.contains { $0.id == id } }
        defer { if taskStreams[id]?.token == token { taskStreams.removeValue(forKey: id) } }
        while current() {
            if !connected { do { try await Task.sleep(for: .seconds(1)); continue } catch { return } }
            do {
                // A reconnect must not retain an unfinished event from the old stream.
                let decoder = TaskStreamDecoding()
                let (data, snapshotResponse) = try await URLSession.shared.data(for: connection.request(route + "/snapshot?itemHistory=1"))
                guard current() else { return }
                let status = (snapshotResponse as? HTTPURLResponse)?.statusCode
                if status == 404 {
                    let removal = try? await decoder.decode(TaskDetailRemoval.self, from: data)
                    guard current() else { return }
                    if let removal, taskStreamState.accept(removal, for: id, scope: identity) {
                        snapshotCache.removeDetail(id, server: server, token: authToken)
                        taskStreamErrors.removeValue(forKey: id); taskChanges.invalidate([id]); return
                    }
                }
                guard status == 200 else { throw ConnectionError.message((try? JSONDecoder().decode(APIError.self, from: data).error) ?? "任务进展暂时无法加载") }
                let frame = try await decoder.decode(TaskDetailSnapshot.self, from: data)
                guard current() else { return }
                if applyTaskDetail(frame, for: id, scope: identity) {
                    snapshotCache.saveDetail(data, id: id, server: server, token: authToken)
                }
                if taskStreamErrors[id] != nil { taskStreamErrors.removeValue(forKey: id) }
                var query = URLComponents(); query.queryItems = [URLQueryItem(name: "session", value: session), URLQueryItem(name: "itemHistory", value: "1")]
                if let version = taskStreamState.version(id) { query.queryItems?.append(URLQueryItem(name: "version", value: version)) }
                var request = try connection.request(route + "/events?" + (query.percentEncodedQuery ?? "")); request.timeoutInterval = 30
                request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                let (bytes, response) = try await URLSession.shared.bytes(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ConnectionError.message("任务进展暂时无法加载") }
                for try await line in bytes.sseLines {
                    guard current() else { return }
                    if let payload = try await decoder.readDetailPayload(line) {
                        guard current() else { return }
                        switch payload.update {
                        case .snapshot(let frame):
                            if applyTaskDetail(frame, for: id, scope: identity) {
                                snapshotCache.saveDetail(payload.data, id: id, server: server, token: authToken)
                            }
                            if taskStreamErrors[id] != nil { taskStreamErrors.removeValue(forKey: id) }
                        case .removed(let removal):
                            if taskStreamState.accept(removal, for: id, scope: identity) {
                                snapshotCache.removeDetail(id, server: server, token: authToken)
                                taskStreamErrors.removeValue(forKey: id); taskChanges.invalidate([id]); return
                            }
                        }
                    }
                }
            } catch { if current() { taskStreamErrors[id] = error.localizedDescription } }
            guard current() else { return }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
        }
    }
    @discardableResult
    func saveIdea(_ text: String) async -> Bool {
        await saveNote(id: UUID().uuidString, title: "", text: text, images: [], createdAt: ISO8601DateFormatter().string(from: Date()), expectedUpdatedAt: nil)
    }
    @discardableResult
    func saveNote(id: String, title: String, text: String, images: [IdeaImage], createdAt: String, expectedUpdatedAt: String?, taskId: String? = nil) async -> Bool {
        guard enqueueNote(id: id, title: title, text: text, images: images, createdAt: createdAt, expectedUpdatedAt: expectedUpdatedAt, taskId: taskId) else { return false }
        await flushOutbox()
        return true
    }
    @discardableResult
    func enqueueNote(id: String, title: String, text: String, images: [IdeaImage], createdAt: String, expectedUpdatedAt: String?, taskId: String? = nil) -> Bool {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty else { return false }
        guard title.utf16.count <= 200, text.utf16.count <= 100_000 else { error = "标题最多 200 字，笔记最多 100,000 字。"; return false }
        let previous = outbox.first { $0.id == id }
        noteSyncState.useScope(connectionIdentity)
        let draft = OutboxIdea(id: id, text: text, title: title, createdAt: createdAt, images: images, expectedUpdatedAt: expectedUpdatedAt, editId: UUID().uuidString, taskId: taskId)
        let note = noteSyncState.enqueue(draft, replacing: previous)
        var pending = outbox
        if let index = pending.firstIndex(where: { $0.id == id }) { pending[index] = note } else { pending.append(note) }
        // Capture edits before any asynchronous work so leaving the editor or
        // quitting the client cannot interrupt the local save.
        return persistOutbox(pending)
    }
    func scheduleNoteSync(immediately: Bool = false, noteID: String? = nil) {
        noteSyncSchedule.request(noteID: noteID)
        noteRetryTask?.cancel(); noteRetryTask = nil; noteRetryAttempt = 0
        noteSyncTask?.cancel()
        if immediately {
            noteSyncTask = nil
            Task { await self.drainScheduledNoteSync() }
            return
        }
        noteSyncTask = Task {
            do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
            guard !Task.isCancelled else { return }
            // Later keystrokes may cancel the debounce, never an active upload.
            noteSyncTask = nil
            await self.drainScheduledNoteSync()
        }
    }
    private func scheduleNoteSyncRetry(for identity: String) {
        noteRetryTask?.cancel()
        let delay = NoteSyncState.retryDelaySeconds(attempt: noteRetryAttempt)
        noteRetryAttempt += 1
        noteRetryTask = Task {
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled, self.connectionIdentity == identity, self.connected, !self.outbox.isEmpty else { return }
            self.noteRetryTask = nil
            await self.flushOutbox()
        }
    }
    @discardableResult
    private func persistOutbox(_ pending: [OutboxIdea]) -> Bool {
        guard !noteStorageLoadFailed else { return false }
        do {
            let database = try ClientNoteDatabase.shared.get()
            let ids = NoteSyncState.imageIDs(in: pending)
            for id in ids { _ = try IdeaImageCache.prepareLocalData(id) }
            let remote = Set(ideas.flatMap { ($0.images ?? []).map(\.id) })
            try database.replaceOutbox(JSONEncoder().encode(pending), imageIDs: ids, knownRemoteIDs: remote)
            outbox = pending; noteStorageReady = true
            noteSyncErrors.retain(pending)
            return true
        } catch { self.error = error.localizedDescription; return false }
    }
    func persistPendingNotes() { persistOutbox(outbox) }
    func flushOutbox(noteID: String? = nil) async {
        noteSyncSchedule.request(noteID: noteID)
        await drainScheduledNoteSync()
    }
    private func drainScheduledNoteSync() async {
        guard connected, noteStorageReady else { return }
        if let existing = noteFlushTask {
            await existing.value
            return
        }
        let identity = connectionIdentity
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.noteFlushTask = nil }
            self.noteSyncErrors.useScope(identity)
            guard self.notesSupported else {
                while let filter = self.noteSyncSchedule.takeNext() {
                    for note in self.outbox where filter.matches(note.id) {
                        self.noteSyncErrors[note.id] = "请先更新 Friday 主机以支持笔记。内容已保存在本机，更新后会继续同步。"
                    }
                }
                return
            }
            self.noteSyncState.useScope(identity)
            var shouldRetry = false
            var syncError: String?
            while self.connected, self.noteStorageReady, self.connectionIdentity == identity, !Task.isCancelled,
                  let filter = self.noteSyncSchedule.takeNext() {
                var pass = NoteSyncPass()
                while let draft = pass.next(in: self.outbox, filter: filter) {
                    guard self.connectionIdentity == identity, !Task.isCancelled else { return }
                    // Commit the request before sending it. Later edits must not replace
                    // its body/idempotency key until the host acknowledges this attempt.
                    let prepared = NoteSyncState.preparing(draft)
                    if prepared != draft {
                        var pending = self.outbox
                        if let index = pending.firstIndex(where: { $0.id == draft.id }) { pending[index] = prepared }
                        guard self.persistOutbox(pending) else { syncError = self.error; break }
                    }
                    guard let upload = prepared.pendingUpload else { break }
                    let idea = upload.note
                    do {
                        let knownImages = self.snapshotIdentity == self.connectionIdentity && !self.retryNoteImageUploads.contains(idea.id)
                            ? Set(self.ideas.flatMap { ($0.images ?? []).map(\.id) }) : []
                        for image in idea.images ?? [] {
                            if knownImages.contains(image.id) { continue }
                            // Content IDs make uploading cached images safe to retry.
                            if let data = IdeaImageCache.localData(image.id) {
                                _ = try await self.connection.data("/api/idea-images", method: "POST", body: ["id": image.id, "name": image.name, "data": data.base64EncodedString()])
                                guard self.connectionIdentity == identity, !Task.isCancelled else { return }
                            }
                        }
                        var body: [String: Any] = ["id": idea.id, "text": idea.text, "title": idea.title ?? "", "images": (idea.images ?? []).map { ["id": $0.id, "name": $0.name, "mediaType": $0.mediaType] }]
                        if !idea.createdAt.isEmpty { body["createdAt"] = idea.createdAt }
                        if let version = upload.expectedUpdatedAt { body["expectedUpdatedAt"] = version; body["editId"] = upload.editId }
                        let path = upload.expectedUpdatedAt == nil ? "/api/ideas" : "/api/ideas/\(idea.id)"
                        let saved = try await self.connection.decode(Idea.self, path, method: upload.expectedUpdatedAt == nil ? "POST" : "PUT", body: body)
                        guard self.connectionIdentity == identity, !Task.isCancelled else { return }
                        if let index = self.ideas.firstIndex(where: { $0.id == saved.id }) { self.ideas[index] = saved } else { self.ideas.insert(saved, at: 0) }
                        var pending = self.outbox
                        if let index = pending.firstIndex(where: { $0.id == idea.id }) {
                            if let remaining = NoteSyncState.remaining(pending[index], after: upload, saved: saved) { pending[index] = remaining }
                            else { pending.remove(at: index) }
                        }
                        guard self.persistOutbox(pending) else { syncError = self.error; break }
                        self.noteSyncState.acknowledge(upload, saved: saved)
                        self.noteSyncErrors[idea.id] = nil
                        self.retryNoteImageUploads.remove(idea.id)
                        self.noteRetryAttempt = 0
                    } catch {
                        // A legacy host may have lost an independent image file. The
                        // next retry re-uploads local originals even if metadata exists.
                        self.retryNoteImageUploads.insert(idea.id)
                        guard self.connectionIdentity == identity, !Task.isCancelled else { return }
                        let statusCode = (error as? ConnectionError)?.statusCode
                        let retryable = NoteSyncState.isRetryableError(statusCode: statusCode)
                        pass.fail(idea.id, message: error.localizedDescription, retryable: retryable)
                        self.noteSyncErrors[idea.id] = error.localizedDescription
                    }
                }
                if pass.hasRetryableFailure { shouldRetry = true }
                await self.refresh()
                guard self.connectionIdentity == identity else { return }
            }
            // Storage/connection errors remain global; individual upload failures
            // are shown by the note editor and its info panel only.
            if let syncError { self.error = syncError }
            if shouldRetry, !self.outbox.isEmpty, self.connected {
                self.scheduleNoteSyncRetry(for: identity)
            }
        }
        noteFlushTask = task
        await task.value
    }
    func deleteNote(_ idea: Idea) async -> Bool {
        if ideas.contains(where: { $0.id == idea.id }) {
            guard connected else { error = "连接主机后才能删除已同步的笔记。"; return false }
            guard await perform("/api/ideas/\(idea.id)", method: "DELETE") else { return false }
        }
        return persistOutbox(outbox.filter { $0.id != idea.id })
    }
    func imageData(_ id: String) async throws -> Data {
        if let data = IdeaImageCache.localData(id) { return data }
        let data = try await connection.data("/api/idea-images/\(id)")
        try IdeaImageCache.store(data, id: id)
        return data
    }
    func perform(_ path: String, method: String = "POST", body: [String: Any] = [:]) async -> Bool {
        do { _ = try await connection.data(path, method: method, body: method == "DELETE" ? nil : body); await refresh(); return true }
        catch { self.error = error.localizedDescription; return false }
    }
    func uploadTaskImages(_ images: [IdeaImage]) async throws {
        for image in images {
            guard let data = IdeaImageCache.localData(image.id) else {
                // Queued messages can be edited on another paired device.
                // Existing host attachments do not require a local re-upload.
                _ = try await imageData(image.id)
                continue
            }
            _ = try await connection.data("/api/idea-images", method: "POST", body: ["id": image.id, "name": image.name, "data": data.base64EncodedString()])
        }
    }
    func updateTask(_ id: String, changes: [String: Any]) async throws {
        _ = try await connection.data("/api/tasks/\(id)", method: "PATCH", body: changes)
        await refresh()
    }
    func searchTasks(_ query: String) async throws -> TaskSearchResponse {
        var parameters = URLComponents(); parameters.queryItems = [URLQueryItem(name: "query", value: query)]
        let (data, response) = try await URLSession.shared.data(for: connection.request("/api/tasks/search?" + (parameters.percentEncodedQuery ?? "")))
        if (response as? HTTPURLResponse)?.statusCode == 404 { throw ConnectionError.message("当前主机不支持消息搜索") }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw ConnectionError.message((try? JSONDecoder().decode(APIError.self, from: data).error) ?? "任务消息搜索暂时不可用，请稍后重试")
        }
        return try JSONDecoder().decode(TaskSearchResponse.self, from: data)
    }
    func taskChanges(_ id: String, scope: String) async throws -> TaskChangesSnapshot {
        try await connection.decode(TaskChangesSnapshot.self, "/api/tasks/\(id)/changes?scope=\(scope)")
    }
    func taskGitStatus(_ id: String, refresh: Bool = false) async throws -> TaskGitStatus {
        try await connection.decode(TaskGitStatus.self, "/api/tasks/\(id)/git/status\(refresh ? "?refresh=true" : "")")
    }
    func startTaskGitOperation(_ id: String, body: [String: Any]) async throws -> String {
        let result = try await connection.decode(IDResponse.self, "/api/tasks/\(id)/git/operations", method: "POST", body: body)
        await self.refresh(); return result.id
    }
    func taskPublishProviders(_ id: String) async throws -> [TaskPublishProvider] {
        try await connection.decode(TaskPublishProvidersResponse.self, "/api/tasks/\(id)/git/publish-providers").providers
    }
    func taskGitOperation(_ id: String, operationID: String) async throws -> TaskGitOperation {
        try await connection.decode(TaskGitOperation.self, "/api/tasks/\(id)/git/operations/\(operationID)")
    }
    func sourceControlSettings() async throws -> SourceControlCredentialSettings {
        try await connection.decode(SourceControlCredentialSettings.self, "/api/source-control/settings")
    }
    func saveSourceControlSettings(_ body: [String: Any]) async throws -> SourceControlCredentialSettings {
        try await connection.decode(SourceControlCredentialSettings.self, "/api/source-control/settings", method: "PATCH", body: body)
    }
    func sourceControlDiscovery() async throws -> SourceControlDiscovery {
        try await connection.decode(SourceControlDiscovery.self, "/api/source-control/discovery")
    }
    func taskDiff(_ id: String, path: String, scope: String, runID: String? = nil) async throws -> TaskFileDiff {
        var query = URLComponents()
        query.queryItems = [URLQueryItem(name: "path", value: path), URLQueryItem(name: "scope", value: scope)]
        let encoded = (query.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
        let route = runID.map { "/api/tasks/\(id)/runs/\($0)/diff" } ?? "/api/tasks/\(id)/diff"
        return try await connection.decode(TaskFileDiff.self, "\(route)?\(encoded)")
    }
    func taskRewindOptions(_ id: String, messageID: String) async throws -> TaskRewindOptions {
        var query = URLComponents(); query.queryItems = [URLQueryItem(name: "messageId", value: messageID)]
        let encoded = (query.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
        return try await connection.decode(TaskRewindOptions.self, "/api/tasks/\(id)/rewind/options?\(encoded)")
    }
    func taskHistory(_ id: String, epoch: String, range: TaskHistoryRange) async throws -> TaskHistoryPage {
        var query = URLComponents(); query.queryItems = [URLQueryItem(name: "epoch", value: epoch), URLQueryItem(name: "beforePosition", value: String(range.upper)), URLQueryItem(name: "limit", value: String(range.limit)), URLQueryItem(name: "compactItems", value: "1")]
        return try await connection.decode(TaskHistoryPage.self, "/api/tasks/\(id)/history?\(query.percentEncodedQuery ?? "")")
    }
    func taskConversationHistory(_ id: String, cursor: String, through: String? = nil) async throws -> TaskConversationPage {
        var query = URLComponents(); query.queryItems = [URLQueryItem(name: "before", value: cursor), URLQueryItem(name: "compactItems", value: "1")]
        if let through { query.queryItems?.append(URLQueryItem(name: "through", value: through)) }
        return try await connection.decode(TaskConversationPage.self, "/api/tasks/\(id)/conversation-history?\(query.percentEncodedQuery ?? "")")
    }
    func taskHistoryEvents(_ id: String, ids: [String]) async throws -> TaskEventPage {
        try await connection.decode(TaskEventPage.self, "/api/tasks/\(id)/history/events", method: "POST", body: ["ids": ids, "compactItems": true])
    }
    func forkTask(_ id: String, runID: String, requestID: String) async throws -> String {
        let response = try await connection.decode(IDResponse.self, "/api/tasks/\(id)/fork", method: "POST", body: ["requestId": requestID, "runId": runID, "lazy": true])
        await refresh(); return response.id
    }
    func resolveTaskFork(_ id: String, requestID: String, action: String) async throws {
        _ = try await connection.data("/api/tasks/\(id)/fork/resolve", method: "POST", body: ["requestId": requestID, "action": action])
        await refresh()
    }
    func rewindTask(_ id: String, requestID: String, options: TaskRewindOptions, restoreFiles: Bool, newSession: Bool = false) async throws {
        var body: [String: Any] = ["requestId": requestID, "messageId": options.messageId, "fingerprint": options.fingerprint, "restoreFiles": restoreFiles, "newSession": newSession]
        if let fingerprint = options.fileFingerprint { body["fileFingerprint"] = fingerprint }
        _ = try await connection.decode(IDResponse.self, "/api/tasks/\(id)/rewind", method: "POST", body: body)
        await refresh()
    }
    func resolveTaskRewind(_ id: String, operationID: String, requestID: String, action: String, fileFingerprint: String? = nil) async throws {
        var body: [String: Any] = ["requestId": requestID, "action": action]
        if let fileFingerprint { body["fileFingerprint"] = fileFingerprint }
        _ = try await connection.data("/api/tasks/\(id)/rewind/\(operationID)/resolve", method: "POST", body: body)
        await refresh()
    }
    func taskRewindFileReview(_ id: String, operationID: String) async throws -> TaskRewindFileStatus {
        try await connection.decode(TaskRewindFileStatus.self, "/api/tasks/\(id)/rewind/\(operationID)/files")
    }
    func markTaskRead(_ task: WorkItem) async {
        await acknowledgeTaskRead(task, includingOutput: true)
    }
    func acknowledgeTaskWake(_ task: WorkItem) async {
        await acknowledgeTaskRead(task, includingOutput: false)
    }
    private func acknowledgeTaskRead(_ task: WorkItem, includingOutput: Bool) async {
        guard let changes = TaskSnooze.readChange(task, includingOutput: includingOutput) else { return }
        let identity = connectionIdentity; let service = taskStreamSession; let transport = connection
        do {
            _ = try await transport.data("/api/tasks/\(task.id)", method: "PATCH", body: changes)
            guard identity == connectionIdentity, service == taskStreamSession else { return }
            await refresh()
        } catch { if identity == connectionIdentity, service == taskStreamSession { self.error = error.localizedDescription } }
    }
    func sendTaskMessage(taskId: String, text: String, requestId: String, images: [IdeaImage], model: String?, effort: String?, modelOptions: [ProviderOptionSelection]? = nil, dispatch: TaskComposerDispatch = .auto, contexts: [TaskContextReference] = [], compactThread: String? = nil) async throws {
        let identity = connectionIdentity
        let references = try await materializeTaskContexts(text: text, contexts: contexts, scope: TaskContextScope(taskID: taskId))
        try await uploadTaskImages(images)
        guard connectionIdentity == identity else { throw ConnectionError.message("主机连接已切换") }
        var body: [String: Any] = ["text": text, "requestId": requestId, "dispatchMode": dispatch.rawValue]
        if let compactThread { body["compactBeforeSend"] = true; body["threadId"] = compactThread }
        body["contextIds"] = references.map(\.id)
        if !images.isEmpty { body["images"] = images.map { ["id": $0.id, "name": $0.name, "mediaType": $0.mediaType] } }
        if let modelOptions { body["modelOptions"] = modelOptions.map(\.body) }
        if let model { body["model"] = model }; if let effort { body["reasoningEffort"] = effort }
        _ = try await connection.data("/api/tasks/\(taskId)/message", method: "POST", body: body)
        await refresh()
    }
    func editQueuedMessage(taskId: String, messageId: String, text: String, images: [IdeaImage], model: String?, effort: String?, modelOptions: [ProviderOptionSelection]? = nil, contexts: [TaskContextReference] = []) async throws {
        let identity = connectionIdentity
        let references = try await materializeTaskContexts(text: text, contexts: contexts, scope: TaskContextScope(taskID: taskId))
        try await uploadTaskImages(images)
        guard connectionIdentity == identity else { throw ConnectionError.message("主机连接已切换") }
        var body: [String: Any] = ["text": text, "images": images.map { ["id": $0.id, "name": $0.name, "mediaType": $0.mediaType] }]
        body["contextIds"] = references.map(\.id)
        if let modelOptions { body["modelOptions"] = modelOptions.map(\.body) }
        if let model { body["model"] = model }; if let effort { body["reasoningEffort"] = effort }
        _ = try await connection.data("/api/tasks/\(taskId)/queue/\(messageId)", method: "PATCH", body: body)
        await refresh()
    }
    func ensureScratchProject() async throws -> Project {
        let identity = connectionIdentity
        guard taskScratchWorkspaceSupported, scratchWorkspaceRoot != nil, connected, snapshotIdentity == identity else { throw ConnectionError.message("此主机暂不支持无项目任务") }
        let project = try await connection.decode(Project.self, "/api/projects/scratch", method: "POST", body: [:])
        guard connectionIdentity == identity else { throw ConnectionError.message("主机连接已切换") }
        await refresh()
        guard connectionIdentity == identity else { throw ConnectionError.message("主机连接已切换") }
        return projects.first { $0.id == project.id } ?? project
    }
    func registerProject(name: String, path: String) async throws -> Project {
        let identity = connectionIdentity
        guard connected, snapshotIdentity == identity else { throw ConnectionError.message("主机连接已切换") }
        if let project = projects.first(where: { $0.path == path }) { return project }
        let project = try await connection.decode(Project.self, "/api/projects", method: "POST", body: ["name": name, "path": path])
        guard identity == connectionIdentity else { throw ConnectionError.message("主机连接已切换") }
        await refresh()
        guard identity == connectionIdentity else { throw ConnectionError.message("主机连接已切换") }
        return project
    }
    func createNamedProject(name: String, requestID: String) async throws -> NamedProjectCreationResult {
        try await managedProjectRequest("/api/projects/managed", method: "POST", body: ["name": name, "requestId": requestID])
    }
    func namedProjectCreationStatus(_ requestID: String, cancel: Bool = false) async throws -> NamedProjectCreationResult {
        guard requestID.range(of: "^[a-zA-Z0-9_-]{1,128}$", options: .regularExpression) != nil else { throw ConnectionError.message("项目创建请求无效") }
        return try await managedProjectRequest("/api/projects/managed/" + requestID + (cancel ? "/cancel" : ""), method: cancel ? "POST" : "GET", body: cancel ? [:] : nil)
    }
    private func managedProjectRequest(_ path: String, method: String, body: [String: Any]?) async throws -> NamedProjectCreationResult {
        let identity = connectionIdentity
        guard connected, namedProjectCreationSupported, snapshotIdentity == identity else { throw ConnectionError.message("此主机暂不支持新建项目") }
        let result = try await connection.decode(NamedProjectCreationResult.self, path, method: method, body: body)
        guard identity == connectionIdentity else { throw ConnectionError.message("主机连接已切换") }
        if result.status == "created" {
            await refresh()
            guard identity == connectionIdentity else { throw ConnectionError.message("主机连接已切换") }
            guard let project = result.project, projects.contains(where: { $0.id == project.id }) else { throw ConnectionError.message("项目已创建，等待 Workspace 同步后再打开") }
        }
        return result
    }
    func loadProviderInstances() async {
        let identity = connectionIdentity
        do {
            let result = try await connection.decode(ProviderInstancesResponse.self, "/api/provider-instances")
            guard connectionIdentity == identity, !Task.isCancelled else { return }
            providerInstances = result.instances.filter { TaskProviderCatalog.order.contains($0.driver) }
        } catch { if connectionIdentity == identity { providerInstances = ProviderInstanceInfo.defaults } }
    }

    func createTask(prompt: String, ideaId: String? = nil, requestId: String, projectId: String? = nil, agent: String = "friday", providerInstanceId: String? = nil, model: String? = nil, reasoningEffort: String? = nil, modelOptions: [ProviderOptionSelection]? = nil, workspace: TaskWorkspaceSelection? = nil, images: [IdeaImage] = [], contexts: [TaskContextReference] = []) async throws -> String {
        let identity = connectionIdentity
        let references = try await materializeTaskContexts(text: prompt, contexts: contexts, scope: TaskContextScope(projectID: projectId, preparationID: workspace?.preparationId))
        try await uploadTaskImages(images)
        guard connectionIdentity == identity else { throw ConnectionError.message("主机连接已切换") }
        var body: [String: Any] = ["prompt": prompt, "requestId": requestId]
        body["contextIds"] = references.map(\.id)
        if !images.isEmpty { body["images"] = images.map { ["id": $0.id, "name": $0.name, "mediaType": $0.mediaType] } }
        body["agent"] = agent
        if let providerInstanceId { body["providerInstanceId"] = providerInstanceId }
        if agent == "codex" || agent == "claude" { body["mode"] = "code" }
        if let projectId { body["projectId"] = projectId }
        if let modelOptions { body["modelOptions"] = modelOptions.map(\.body) }
        if let model { body["model"] = model }; if let reasoningEffort { body["reasoningEffort"] = reasoningEffort }
        if let ideaId { body["ideaId"] = ideaId }
        if let workspace { body["workspace"] = workspace.body }
        let response = try await connection.decode(IDResponse.self, "/api/tasks", method: "POST", body: body)
        guard connectionIdentity == identity else { throw ConnectionError.message("主机连接已切换") }
        await refresh()
        guard connectionIdentity == identity else { throw ConnectionError.message("主机连接已切换") }
        return response.id
    }
    func delegate(_ idea: Idea) async -> String? {
        if let taskId = idea.taskId { return taskId }
        guard !delegatingIdeas.contains(idea.id) else { return nil }
        delegatingIdeas.insert(idea.id); defer { delegatingIdeas.remove(idea.id) }
        let content = [idea.title ?? "", idea.text].filter { !$0.isEmpty }.joined(separator: "\n\n")
        let prompt = content.utf16.count <= 12_000 && !content.isEmpty ? content : "请查看 workspace 中 ID 为 \(idea.id) 的笔记，并根据其中的内容帮我推进。"
        do { return try await createTask(prompt: prompt, ideaId: idea.id, requestId: "idea-" + idea.id) }
        catch { self.error = error.localizedDescription; return nil }
    }
    func pair(server: String, code: String, name: String) async throws {
        let oldServer = connection.server; let oldToken = connection.token
        streamTask?.cancel(); connected = false
        do {
            connection.server = server.trimmingCharacters(in: .whitespacesAndNewlines)
            let device = try await connection.decode(PairedDevice.self, "/pair", method: "POST", body: ["code": code, "name": name])
            try SecureToken.save(device.token, for: connection.server)
            connection.token = device.token; UserDefaults.standard.set(connection.server, forKey: "friday.server")
            await connect()
        } catch { connection.server = oldServer; connection.token = oldToken; await connect(); throw error }
    }
}
