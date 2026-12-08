import Foundation

/// Only our acknowledged writes can advance an editor's stale base version.
/// A newer snapshot alone is never evidence that it is safe to overwrite it.
struct NoteSyncState {
    private struct Version: Hashable { let value: String? }
    private var scope = ""
    private var acknowledgements: [String: [Version: String]] = [:]

    mutating func useScope(_ scope: String) {
        guard self.scope != scope else { return }
        self.scope = scope
        acknowledgements = [:]
    }

    func version(for id: String, basedOn version: String?) -> String? {
        var current = version
        var visited = Set<Version>()
        while visited.insert(Version(value: current)).inserted,
              let next = acknowledgements[id]?[Version(value: current)] {
            current = next
        }
        return current
    }

    func enqueue(_ draft: OutboxIdea, replacing previous: OutboxIdea?) -> OutboxIdea {
        var draft = draft
        draft.expectedUpdatedAt = previous != nil ? previous?.expectedUpdatedAt
            : version(for: draft.id, basedOn: draft.expectedUpdatedAt)
        draft.pendingUpload = previous?.pendingUpload
        return draft
    }

    static func preparing(_ draft: OutboxIdea) -> OutboxIdea {
        var draft = draft
        if draft.pendingUpload == nil {
            draft.pendingUpload = NoteUpload(note: draft.note, editId: draft.editId ?? draft.id, expectedUpdatedAt: draft.expectedUpdatedAt)
        }
        return draft
    }

    static func imageIDs(in pending: [OutboxIdea]) -> Set<String> {
        Set(pending.flatMap { (($0.images ?? []) + ($0.pendingUpload?.note.images ?? [])).map(\.id) })
    }

    static func normalizedImages(_ images: [IdeaImage]?) -> [(id: String, name: String)] {
        var seen = Set<String>()
        var result: [(id: String, name: String)] = []
        for image in images ?? [] where seen.insert(image.id).inserted {
            result.append((image.id, image.name))
        }
        return result
    }

    static func sameContent(_ saved: Idea, _ submitted: Idea) -> Bool {
        let savedImages = normalizedImages(saved.images)
        let submittedImages = normalizedImages(submitted.images)
        return saved.text == submitted.text.trimmingCharacters(in: .whitespacesAndNewlines)
            && (saved.title ?? "") == (submitted.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            && savedImages.count == submittedImages.count
            && zip(savedImages, submittedImages).allSatisfy { $0.id == $1.id && $0.name == $1.name }
    }

    static func isRetryableError(statusCode: Int?) -> Bool {
        guard let statusCode else { return true }
        return statusCode == 408 || statusCode == 429 || statusCode >= 500
    }

    static func retryDelaySeconds(attempt: Int) -> Int {
        switch max(0, attempt) {
        case 0: return 2
        case 1: return 4
        case 2: return 8
        case 3: return 15
        default: return 30
        }
    }

    static func isNewerVersion(_ candidate: String, than baseline: String?) -> Bool {
        guard let baseline, !baseline.isEmpty else { return true }
        guard candidate != baseline else { return false }
        if let candidateDate = parseTimestamp(candidate), let baselineDate = parseTimestamp(baseline) {
            return candidateDate > baselineDate
        }
        return candidate > baseline
    }

    private static func parseTimestamp(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }

    enum RemoteUpdateAction: Equatable {
        case ignore
        case advanceMetadata
        case replaceContent
    }

    static func remoteUpdateAction(remote: Idea, localVersion: String?, localNote: Idea, hasLocalChanges: Bool, isPending: Bool) -> RemoteUpdateAction {
        guard !hasLocalChanges, !isPending else { return .ignore }
        let remoteVersion = remote.updatedAt ?? remote.createdAt
        let newer = isNewerVersion(remoteVersion, than: localVersion)
        if sameContent(remote, localNote) {
            if newer || remote.taskId != localNote.taskId { return .advanceMetadata }
            return .ignore
        }
        return newer ? .replaceContent : .ignore
    }

    mutating func acknowledge(_ upload: NoteUpload, saved: Idea) {
        guard saved.id == upload.note.id, Self.sameContent(saved, upload.note) else { return }
        acknowledgements[saved.id, default: [:]][Version(value: upload.expectedUpdatedAt)] = saved.updatedAt ?? saved.createdAt
    }

    static func remaining(_ current: OutboxIdea, after upload: NoteUpload, saved: Idea) -> OutboxIdea? {
        guard current.pendingUpload == upload else { return current }
        if (current.editId ?? current.id) == upload.editId && sameContent(saved, current.note) { return nil }
        var next = current
        next.expectedUpdatedAt = saved.updatedAt ?? saved.createdAt
        next.pendingUpload = nil
        return next
    }
}

enum NoteSyncFilter: Equatable {
    case all
    case ids(Set<String>)

    func matches(_ id: String) -> Bool {
        switch self {
        case .all: return true
        case .ids(let ids): return ids.contains(id)
        }
    }
}

/// Coalesces concurrent note sync requests without dropping other pending notes.
struct NoteSyncSchedule {
    private var syncAll = false
    private var noteIDs = Set<String>()

    var isEmpty: Bool { !syncAll && noteIDs.isEmpty }

    mutating func request(noteID: String? = nil) {
        if let noteID {
            if !syncAll { noteIDs.insert(noteID) }
        } else {
            syncAll = true
            noteIDs.removeAll()
        }
    }

    mutating func takeNext() -> NoteSyncFilter? {
        if syncAll {
            syncAll = false
            noteIDs.removeAll()
            return .all
        }
        guard !noteIDs.isEmpty else { return nil }
        let batch = noteIDs
        noteIDs.removeAll()
        return .ids(batch)
    }

    mutating func reset() {
        syncAll = false
        noteIDs.removeAll()
    }
}

/// Failed notes stay durable, but are attempted at most once in this pass.
struct NoteSyncPass {
    private var failed = Set<String>()
    private(set) var error: String?
    private(set) var hasRetryableFailure = false

    func next(in outbox: [OutboxIdea], noteID: String? = nil) -> OutboxIdea? {
        next(in: outbox, filter: noteID.map { .ids([$0]) } ?? .all)
    }
    func next(in outbox: [OutboxIdea], filter: NoteSyncFilter) -> OutboxIdea? {
        outbox.first { !failed.contains($0.id) && filter.matches($0.id) }
    }
    mutating func fail(_ id: String, message: String, retryable: Bool = true) {
        failed.insert(id)
        if retryable { hasRetryableFailure = true }
        if error == nil { error = message }
    }
}

/// Upload failures belong to the pending note, never to an unrelated chat.
struct NoteSyncErrors {
    private var scope = ""
    private var messages: [String: String] = [:]

    subscript(_ id: String) -> String? {
        get { messages[id] }
        set { messages[id] = newValue }
    }
    mutating func useScope(_ scope: String) {
        guard self.scope != scope else { return }
        self.scope = scope
        messages = [:]
    }
    mutating func retain(_ pending: [OutboxIdea]) {
        let ids = Set(pending.map(\.id))
        messages = messages.filter { ids.contains($0.key) }
    }
}
