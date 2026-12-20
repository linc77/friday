import Foundation

/// Local rows are never written into the server snapshot. A stream update can
/// confirm a request before the HTTP response (including a timeout) arrives.
struct MobileChatDelivery {
    enum Status: Equatable {
        case sending
        case accepted
        case waitingForSync
        case failed(String)
    }

    struct Entry {
        let message: ChatMessage
        var status: Status
    }

    private(set) var entries: [Entry] = []

    // Keep one progress bubble and the same composer controls until the stream
    // takes over. The HTTP receipt alone does not include the new task state.
    var progressLabel: String? {
        if entries.contains(where: { $0.status == .sending }) { return "发送中" }
        if entries.contains(where: { $0.status == .accepted }) { return "努力工作中" }
        return nil
    }

    var isSending: Bool { progressLabel != nil }

    // A user bubble can be confirmed well before the final assistant patch.
    func needsRefresh(id: String, main: WorkItem?, receiptOnly: Bool) -> Bool {
        if let entry = entries.first(where: { $0.message.id == id }) {
            return entry.status == .accepted || entry.status == .waitingForSync
        }
        guard !receiptOnly, let main, main.lastRequestId == id else { return false }
        return main.status == "queued" || main.status == "running"
    }

    mutating func begin(text: String) -> ChatMessage? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isSending, !trimmed.isEmpty else { return nil }
        let message = ChatMessage(id: UUID().uuidString, role: "user", text: trimmed, at: Date().ISO8601Format())
        entries.append(Entry(message: message, status: .sending))
        return message
    }

    mutating func retry(id: String) -> ChatMessage? {
        guard !isSending, let index = entries.firstIndex(where: { $0.message.id == id }),
              case .failed = entries[index].status else { return nil }
        entries[index].status = .sending
        return entries[index].message
    }

    mutating func dismissFailure(id: String) {
        entries.removeAll { entry in
            guard case .failed = entry.status else { return false }
            return entry.message.id == id
        }
    }

    @discardableResult
    mutating func finish(id: String, error: String? = nil) -> Bool {
        guard let index = entries.firstIndex(where: { $0.message.id == id && $0.status == .sending }) else { return false }
        entries[index].status = error.map(Status.failed) ?? .accepted
        return true
    }

    mutating func syncDelayed(id: String) {
        guard let index = entries.firstIndex(where: { $0.message.id == id && $0.status == .accepted }) else { return }
        entries[index].status = .waitingForSync
    }

    mutating func reconcile(with messages: [ChatMessage], lastRequestId: String? = nil) {
        guard !entries.isEmpty else { return }
        let confirmed = Set(messages.lazy.filter { $0.role == "user" }.map(\.id))
        // Durable replaces the initial request ID with its own transcript entry ID.
        // The task still carries the original lastRequestId if the first patch was skipped.
        entries.removeAll { $0.message.id == lastRequestId || confirmed.contains($0.message.id) }
    }
}
