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
    var projects: [Project] = []
    var tasks: [WorkItem] = []
    var memories: [MemoryItem] = []
    var agents: [AgentInfo] = []
    var devices: [Device] = []
    var deviceId = ""
    var serviceId: String?
    var revision = 0
    var connected = false
    var notesSupported = false
    var error: String?
    var outbox: [OutboxIdea] = []
    var noteSyncErrors = NoteSyncErrors()
    var delegatingIdeas: Set<String> = []
    let connection = Connection()

    private(set) var snapshotIdentity = ""
    var connectionIdentity: String { connection.server + "\n" + String(connection.token.hashValue) }

    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var streamIdentity: String?
    @ObservationIgnored private var streamGeneration = 0
    @ObservationIgnored private var streamConnecting = false
    @ObservationIgnored private var cachedETag: String?
    @ObservationIgnored private var cacheSaveTask: Task<Void, Never>?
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
    var mobileDelivery = MobileChatDelivery()
    @ObservationIgnored private var backgroundSyncTaskID: UIBackgroundTaskIdentifier = .invalid
    #endif

    static let mainConversationID = "friday-main"

    var conversations: [WorkItem] {
        tasks.filter { $0.agent == "friday" && $0.archivedAt == nil }
    }

    var mainConversation: WorkItem? {
        if let main = tasks.first(where: { $0.id == Self.mainConversationID }) { return main }
        return conversations.max(by: { $0.updatedAt < $1.updatedAt })
    }

    func delegatedPiTasks(for conversationID: String) -> [WorkItem] {
        tasks.filter { $0.parentId == conversationID && $0.agent == "pi" }
    }

    var mainDelegatedPiTasks: [WorkItem] {
        let targetID = mainConversation?.id ?? Self.mainConversationID
        return tasks.filter { $0.parentId == targetID && $0.agent == "pi" }
    }

    var activeMainCount: Int {
        let mainActive = mainConversation?.active == true ? 1 : 0
        let piActive = mainDelegatedPiTasks.filter(\.active).count
        return mainActive + piActive
    }

    var notes: [Idea] {
        let pendingIDs = Set(outbox.map(\.id))
        return (outbox.map(\.note) + ideas.filter { !pendingIDs.contains($0.id) })
            .sorted { ($0.updatedAt ?? $0.createdAt) > ($1.updatedAt ?? $1.createdAt) }
    }

    init(loadLocalState: Bool = true) {
        guard loadLocalState else { noteStorageReady = true; return }
        do {
            let database = try ClientNoteDatabase.shared.get()
            if let data = try database.outbox() {
                outbox = try JSONDecoder().decode([OutboxIdea].self, from: data)
                noteStorageReady = true
            } else if let data = UserDefaults.standard.data(forKey: "friday.outbox") {
                outbox = try JSONDecoder().decode([OutboxIdea].self, from: data)
                if persistOutbox(outbox) { UserDefaults.standard.removeObject(forKey: "friday.outbox") }
            } else {
                noteStorageReady = true
            }
        } catch {
            noteStorageLoadFailed = true
            self.error = error.localizedDescription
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
        #if os(iOS)
        if fromBackground && !needsConnect {
            await connect(force: true)
            return
        }
        #endif
        if needsConnect || !connected {
            if !needsConnect && streamConnecting { return }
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

    func apply(_ state: Snapshot) {
        let identity = connectionIdentity
        snapshotIdentity = identity
        ideas = state.ideas
        tasks = state.tasks
        #if os(iOS)
        reconcileMobileDelivery()
        #endif
        projects = state.projects
        memories = state.memories
        revision = state.revision
        if !noteStorageReady, !noteStorageLoadFailed, persistOutbox(outbox) {
            UserDefaults.standard.removeObject(forKey: "friday.outbox")
        }
        if let agents = state.agents { self.agents = agents }
        if let devices = state.devices { self.devices = devices }
        if let id = state.deviceId { deviceId = id }
        if let sid = state.serviceId { serviceId = sid }
        if let version = state.notesVersion { notesSupported = version >= 1 }
        else if state.deviceId != nil { notesSupported = false }
    }

    func applyPatch(_ patch: WorkspacePatch) {
        if let sid = patch.serviceId { serviceId = sid }
        if let removed = patch.removedTaskIds, !removed.isEmpty {
            let removeSet = Set(removed)
            tasks.removeAll { removeSet.contains($0.id) }
        }
        if let upserts = patch.upsertTasks, !upserts.isEmpty {
            for item in upserts {
                if let index = tasks.firstIndex(where: { $0.id == item.id }) {
                    tasks[index] = item
                } else {
                    tasks.append(item)
                }
            }
        }
        #if os(iOS)
        reconcileMobileDelivery()
        #endif
        if let ideas = patch.ideas { self.ideas = ideas }
        if let projects = patch.projects { self.projects = projects }
        if let memories = patch.memories { self.memories = memories }
        revision = patch.revision
        cachedETag = nil
        scheduleSnapshotCacheSave()
    }

    private func scheduleSnapshotCacheSave() {
        let server = connection.server
        let token = connection.token
        cacheSaveTask?.cancel()
        cacheSaveTask = Task {
            do { try await Task.sleep(for: .milliseconds(800)) } catch { return }
            guard !Task.isCancelled, self.connection.server == server, self.connection.token == token else { return }
            let snapshot = Snapshot(
                revision: self.revision,
                ideas: self.ideas,
                projects: self.projects,
                memories: self.memories,
                tasks: self.tasks,
                agents: self.agents.isEmpty ? nil : self.agents,
                devices: self.devices.isEmpty ? nil : self.devices,
                deviceId: self.deviceId.isEmpty ? nil : self.deviceId,
                serviceId: self.serviceId,
                notesVersion: self.notesSupported ? 1 : nil
            )
            if let data = try? JSONEncoder().encode(snapshot) {
                ClientSnapshotCache.shared.save(data, etag: self.cachedETag, server: server, token: token)
            }
        }
    }

    private func fetchState(identity: String) async throws {
        let startingRevision = revision
        var req = try connection.request("/api/state")
        if snapshotIdentity == identity, let etag = cachedETag {
            req.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw ConnectionError.message("服务暂时无法响应") }
        guard connectionIdentity == identity, !Task.isCancelled else { return }
        if http.statusCode == 304 {
            if let etag = http.value(forHTTPHeaderField: "ETag") { cachedETag = etag }
            return
        }
        guard (200..<300).contains(http.statusCode) else {
            let failure = try? JSONDecoder().decode(APIError.self, from: data)
            throw ConnectionError.http(failure?.error ?? "服务暂时无法响应", statusCode: http.statusCode)
        }
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
        // A slow fallback GET must not roll back a newer streamed reply.
        if revision != startingRevision, snapshot.revision < revision, snapshot.serviceId == serviceId { return }
        apply(snapshot)
        let etag = http.value(forHTTPHeaderField: "ETag")
        cachedETag = etag
        ClientSnapshotCache.shared.save(data, etag: etag, server: connection.server, token: connection.token)
    }

    func connect(force: Bool = false) async {
        guard force || streamTask == nil || streamTask?.isCancelled == true || streamIdentity != connectionIdentity else { return }
        streamTask?.cancel()
        streamGeneration &+= 1
        let generation = streamGeneration
        streamConnecting = true
        connected = false
        noteRetryTask?.cancel(); noteRetryTask = nil; noteRetryAttempt = 0
        if streamIdentity != connectionIdentity {
            #if os(iOS)
            mobileDelivery = MobileChatDelivery()
            #endif
            notesSupported = false
            cachedETag = nil
            noteSyncTask?.cancel(); noteSyncTask = nil
            noteSyncSchedule.reset()
        }
        noteSyncErrors.useScope(connectionIdentity)
        #if os(macOS)
        if connection.token.isEmpty {
            let fresh = Connection()
            if fresh.server == connection.server { connection.token = fresh.token }
        }
        #endif
        streamIdentity = connectionIdentity
        if snapshotIdentity != connectionIdentity,
           let cached = ClientSnapshotCache.shared.load(server: connection.server, token: connection.token),
           let state = try? JSONDecoder().decode(Snapshot.self, from: cached.data) {
            apply(state)
            cachedETag = cached.etag
        }
        streamTask = Task {
            defer { if generation == streamGeneration { streamConnecting = false } }
            while !Task.isCancelled && generation == streamGeneration {
                #if os(macOS)
                if connection.token.isEmpty {
                    let fresh = Connection()
                    if fresh.server == connection.server { connection.token = fresh.token }
                }
                #endif
                var retryDelay: Duration = .seconds(3)
                streamConnecting = true
                do {
                    let identity = connectionIdentity
                    try await fetchState(identity: identity)
                    if Task.isCancelled || generation != streamGeneration || connectionIdentity != identity { return }
                    streamConnecting = false
                    connected = true
                    error = nil
                    #if os(iOS)
                    Task { await HealthSync.shared.sync() }
                    #endif
                    noteRetryAttempt = 0
                    await flushOutbox()
                    guard !Task.isCancelled, generation == streamGeneration, connectionIdentity == identity else { return }
                    var request = try connection.request("/api/events?incremental=1&since=\(revision)")
                    request.timeoutInterval = 60
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    guard !Task.isCancelled, generation == streamGeneration, connectionIdentity == identity else { return }
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                        throw ConnectionError.message("连接授权已失效，请重新配对")
                    }
                    var eventName = ""
                    let decoder = JSONDecoder()
                    for try await line in bytes.sseLines {
                        if Task.isCancelled || generation != streamGeneration || connectionIdentity != identity { return }
                        if line.hasPrefix("event:") {
                            eventName = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                        } else if line.hasPrefix("data:") {
                            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                            guard let data = payload.data(using: .utf8) else { continue }
                            // A fallback GET can finish ahead of queued events on a slow stream.
                            if eventName == "patch", let patch = try? decoder.decode(WorkspacePatch.self, from: data) {
                                if patch.serviceId == serviceId && patch.revision < revision { continue }
                                applyPatch(patch)
                            } else if eventName == "snapshot", let state = try? decoder.decode(Snapshot.self, from: data) {
                                if state.serviceId == serviceId && state.revision < revision { continue }
                                apply(state)
                                cachedETag = nil
                                ClientSnapshotCache.shared.save(data, etag: nil, server: connection.server, token: connection.token)
                            }
                        }
                    }
                    if Task.isCancelled || generation != streamGeneration || connectionIdentity != identity { return }
                    connected = false
                } catch {
                    if Task.isCancelled || generation != streamGeneration { return }
                    streamConnecting = false
                    connected = false
                    if Connection.isCancellation(error) {
                        retryDelay = .milliseconds(500)
                    } else {
                        self.error = error.localizedDescription
                    }
                }
                if Task.isCancelled || generation != streamGeneration { return }
                try? await Task.sleep(for: retryDelay)
            }
        }
    }

    func refresh() async {
        let identity = connectionIdentity
        do {
            try await fetchState(identity: identity)
            if !Task.isCancelled && connectionIdentity == identity { error = nil }
        } catch {
            if Task.isCancelled || Connection.isCancellation(error) { return }
            if connectionIdentity == identity { self.error = error.localizedDescription }
        }
    }

    // MARK: - Notes / Ideas Sync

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
            outbox = pending
            noteStorageReady = true
            noteSyncErrors.retain(pending)
            return true
        } catch {
            if !Task.isCancelled && !Connection.isCancellation(error) {
                self.error = error.localizedDescription
            }
            return false
        }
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

    // MARK: - Conversations & Actions

    func perform(_ path: String, method: String = "POST", body: [String: Any] = [:]) async -> Bool {
        do {
            _ = try await connection.data(path, method: method, body: method == "DELETE" ? nil : body)
            await refresh()
            return true
        } catch {
            if !Task.isCancelled && !Connection.isCancellation(error) {
                self.error = error.localizedDescription
            }
            return false
        }
    }

    func uploadImages(_ images: [IdeaImage]) async throws {
        for image in images {
            guard let data = IdeaImageCache.localData(image.id) else {
                _ = try await imageData(image.id)
                continue
            }
            _ = try await connection.data("/api/idea-images", method: "POST", body: ["id": image.id, "name": image.name, "data": data.base64EncodedString()])
        }
    }

    func sendMainMessage(text: String, requestId: String, projectId: String? = nil, ideaId: String? = nil, images: [IdeaImage] = []) async throws -> String {
        let id = try await postMainMessage(text: text, requestId: requestId, projectId: projectId, ideaId: ideaId, images: images)
        await refresh()
        return id
    }

    #if os(iOS)
    private func reconcileMobileDelivery() {
        guard !mobileDelivery.entries.isEmpty, let main = mainConversation else { return }
        mobileDelivery.reconcile(with: main.messages ?? [], lastRequestId: main.lastRequestId)
    }

    func sendMobileMessage(_ message: ChatMessage) {
        let identity = connectionIdentity
        Task {
            guard identity == connectionIdentity else { return }
            do {
                _ = try await postMainMessage(text: message.text, requestId: message.id)
                guard identity == connectionIdentity else { return }
                mobileDelivery.finish(id: message.id)
            } catch {
                guard identity == connectionIdentity else { return }
                // An earlier stream acknowledgement wins over a late HTTP timeout.
                if mobileDelivery.finish(id: message.id, error: error.localizedDescription) { return }
            }
            // Check the receipt first, then recover a missed reply without repeating the POST.
            for (attempt, delay) in [400, 2000, 4000, 8000, 16000].enumerated() {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard identity == connectionIdentity else { return }
                if !mobileDelivery.needsRefresh(id: message.id, main: mainConversation, receiptOnly: attempt == 0) {
                    if attempt == 0 { continue }
                    return
                }
                await refresh()
                guard identity == connectionIdentity else { return }
                mobileDelivery.syncDelayed(id: message.id)
            }
        }
    }
    #endif

    private func postMainMessage(text: String, requestId: String, projectId: String? = nil, ideaId: String? = nil, images: [IdeaImage] = []) async throws -> String {
        let identity = connectionIdentity
        try await uploadImages(images)
        guard connectionIdentity == identity else { throw ConnectionError.message("主机连接已切换") }
        var body: [String: Any] = ["text": text, "requestId": requestId]
        if !images.isEmpty { body["images"] = images.map { ["id": $0.id, "name": $0.name, "mediaType": $0.mediaType] } }
        if let projectId { body["projectId"] = projectId }
        if let ideaId { body["ideaId"] = ideaId }
        let response = try await connection.decode(IDResponse.self, "/api/session/message", method: "POST", body: body)
        guard connectionIdentity == identity else { throw ConnectionError.message("主机连接已切换") }
        return response.id
    }

    func startNewTopic(label: String = "新话题") async -> Bool {
        await perform("/api/session/new-topic", method: "POST", body: ["label": label])
    }

    func setMainWorkspace(_ projectId: String?) async -> Bool {
        let body: [String: Any] = projectId.map { ["projectId": $0] } ?? ["projectId": NSNull()]
        return await perform("/api/session/workspace", method: "PUT", body: body)
    }

    func createTask(prompt: String, ideaId: String? = nil, requestId: String, projectId: String? = nil, images: [IdeaImage] = []) async throws -> String {
        try await sendMainMessage(text: prompt, requestId: requestId, projectId: projectId, ideaId: ideaId, images: images)
    }

    func sendMessage(taskId: String, text: String, requestId: String, images: [IdeaImage] = []) async throws {
        _ = try await sendMainMessage(text: text, requestId: requestId, images: images)
    }

    func answerApproval(taskId: String, approvalId: String, decision: String, answers: [String: [String]] = [:]) async -> Bool {
        await perform("/api/tasks/\(taskId)/approvals/\(approvalId)", body: ["decision": decision, "answers": answers])
    }

    func cancelTask(_ id: String) async {
        _ = await perform("/api/tasks/\(id)/cancel", body: [:])
    }

    func updateTask(_ id: String, changes: [String: Any]) async {
        _ = await perform("/api/tasks/\(id)", method: "PATCH", body: changes)
    }

    func deleteTask(_ id: String) async {
        _ = await perform("/api/tasks/\(id)", method: "DELETE")
    }

    func delegate(_ idea: Idea) async -> String? {
        if let taskId = idea.taskId { return taskId }
        guard !delegatingIdeas.contains(idea.id) else { return nil }
        delegatingIdeas.insert(idea.id)
        defer { delegatingIdeas.remove(idea.id) }
        let content = [idea.title ?? "", idea.text].filter { !$0.isEmpty }.joined(separator: "\n\n")
        let prompt = content.utf16.count <= 12_000 && !content.isEmpty ? content : "请查看 workspace 中 ID 为 \(idea.id) 的笔记，并根据其中的内容帮我推进。"
        do { return try await sendMainMessage(text: prompt, requestId: "idea-" + idea.id, ideaId: idea.id) }
        catch { self.error = error.localizedDescription; return nil }
    }

    func pair(server: String, code: String, name: String) async throws {
        let oldServer = connection.server
        let oldToken = connection.token
        streamTask?.cancel()
        connected = false
        do {
            connection.server = server.trimmingCharacters(in: .whitespacesAndNewlines)
            let device = try await connection.decode(PairedDevice.self, "/pair", method: "POST", body: ["code": code, "name": name])
            try SecureToken.save(device.token, for: connection.server)
            connection.token = device.token
            UserDefaults.standard.set(connection.server, forKey: "friday.server")
            await connect()
        } catch {
            connection.server = oldServer
            connection.token = oldToken
            await connect()
            throw error
        }
    }
}
