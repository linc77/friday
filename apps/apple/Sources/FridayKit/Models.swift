import Foundation

struct IdeaImage: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let mediaType: String
}

struct Idea: Codable, Identifiable, Equatable {
    let id: String
    let text: String
    let createdAt: String
    let taskId: String?
    var title: String? = nil
    var updatedAt: String? = nil
    var images: [IdeaImage]? = nil

    var displayTitle: String {
        if let title, !title.isEmpty { return title }
        let line = text.components(separatedBy: .newlines).first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !$0.hasPrefix("![") }) ?? ""
        let clean = line.replacingOccurrences(of: "^#+\\s*", with: "", options: .regularExpression)
        return clean.isEmpty ? "未命名笔记" : String(clean.prefix(80))
    }

    var preview: String {
        text.replacingOccurrences(of: "!\\[[^\\]]*\\]\\(friday-image:[a-f0-9]+\\)", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\[([^\\]]+)\\]\\([^\\)]+\\)", with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "[#*`>]", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var editableText: String {
        (images ?? []).reduce(text) { result, image in
            result.replacingOccurrences(of: "!\\[[^\\]]*\\]\\(friday-image:\(image.id)\\)", with: "", options: .regularExpression)
        }.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct Project: Codable, Identifiable, Equatable {
    let id: String
    var name: String
    let path: String
    var context: String
    var icon: String? = nil
    var color: String? = nil
    var createdAt: String? = nil
    var updatedAt: String? = nil
}

struct MemoryItem: Codable, Identifiable, Equatable {
    let id: String
    let text: String
    let updatedAt: String
}

struct AgentInfo: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let installed: Bool
    let executable: String?
    let executableSupported: Bool
    let description: String
}

struct Device: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let createdAt: String
}

struct TaskEvent: Codable, Identifiable, Equatable {
    let id: String
    let kind: String
    let text: String
    let at: String
    var status: String? = nil
    var tool: String? = nil
    var command: String? = nil
    var exitCode: Int? = nil
}

struct QuestionOption: Codable, Equatable {
    let label: String
    let description: String
    var value: String? = nil
}

struct Question: Codable, Identifiable, Equatable {
    let id: String
    let header: String
    let question: String
    let options: [QuestionOption]
    var multiSelect: Bool? = nil
    var isOther: Bool? = nil
    var isSecret: Bool? = nil
}

struct Approval: Codable, Identifiable, Equatable {
    let id: String
    let method: String
    let title: String
    let detail: String
    let questions: [Question]
    let state: String
    var decision: String? = nil
    var answers: [String: [String]]? = nil
}

struct AssistantTool: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let status: String
    var output: String? = nil
}

struct AssistantActivity: Codable, Equatable {
    let phase: String
    let round: Int
    var tool: String? = nil
}

struct ChatSource: Codable, Identifiable, Equatable {
    let title: String
    let url: String
    let host: String
    var favicon: String? = nil

    var id: String { url }
}

struct ChatMessage: Codable, Identifiable, Equatable {
    let id: String
    let role: String
    let text: String
    var thinking: String? = nil
    var tools: [AssistantTool]? = nil
    var sources: [ChatSource]? = nil
    var streaming: Bool? = nil
    var at: String? = nil
    var images: [IdeaImage]? = nil
}

struct WorkItem: Codable, Identifiable, Equatable {
    let id: String
    var title: String
    let prompt: String
    let projectId: String?
    let cwd: String
    let agent: String
    let mode: String
    let status: String
    let createdAt: String
    let updatedAt: String
    let durableId: Int?
    let threadId: String?
    let turnId: String?
    let result: String
    let error: String?
    let events: [TaskEvent]
    let approvals: [Approval]
    var conversationId: Int? = nil
    var messages: [ChatMessage]? = nil
    var assistantActivity: AssistantActivity? = nil
    var personalTopic: String? = nil
    var healthContext: Bool? = nil
    var parentId: String? = nil
    var model: String? = nil
    var reasoningEffort: String? = nil
    var artifact: String? = nil
    var lastRequestId: String? = nil
    var workspaceRequest: String? = nil
    var pinnedAt: String? = nil
    var archivedAt: String? = nil
    var unread: Bool? = nil
    var readAt: String? = nil

    // Older hosts mark a thinking-only, truncated turn as completed.
    var conversationError: String? {
        if let error, !error.isEmpty { return error }
        guard status == "completed", result == "已完成。", let messages,
              let last = messages.last, last.role == "assistant", last.thinking?.isEmpty == false,
              last.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              last.tools?.isEmpty != false,
              let user = messages.lastIndex(where: { $0.role == "user" }),
              messages[user...].dropFirst().allSatisfy({
                  $0.role == "assistant" && $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.tools?.isEmpty != false
              }) else { return nil }
        return "模型没有返回正文。请重试，或开启新话题。"
    }

    var active: Bool { status == "queued" || status == "running" || status == "waiting" }
    var isPinned: Bool { pinnedAt != nil }
    var isArchived: Bool { archivedAt != nil }
    var pendingApprovals: [Approval] { approvals.filter { $0.state == "pending" } }
    var statusText: String {
        switch status {
        case "queued": "排队中"
        case "running": "执行中"
        case "waiting": "等待确认"
        case "needs_project": "等待选择目录"
        case "completed": "已完成"
        case "failed": "失败"
        case "cancelled": "已取消"
        case "interrupted": "已中断"
        default: status
        }
    }
}

struct Snapshot: Codable {
    let revision: Int
    let ideas: [Idea]
    let projects: [Project]
    let memories: [MemoryItem]
    let tasks: [WorkItem]
    var agents: [AgentInfo]? = nil
    var devices: [Device]? = nil
    var deviceId: String? = nil
    var serviceId: String? = nil
    var notesVersion: Int? = nil
}

struct WorkspacePatch: Decodable {
    let revision: Int
    var serviceId: String? = nil
    var upsertTasks: [WorkItem]? = nil
    var removedTaskIds: [String]? = nil
    var ideas: [Idea]? = nil
    var projects: [Project]? = nil
    var memories: [MemoryItem]? = nil
}

struct APIModel: Decodable, Identifiable, Equatable {
    let id: String
    let name: String
}

struct ModelDiscoveryState: Decodable {
    let baseUrl: String
    let models: [APIModel]
}

struct ModelConnectionState: Decodable {
    let provider: String
    let model: String
    let connected: Bool
    var baseUrl: String? = nil
    var models: [APIModel]? = nil
}

struct WebSearchStatus: Decodable, Equatable {
    let provider: String
    let enabled: Bool
    let configured: Bool
    let connected: Bool
}

struct PiEnvEntry: Codable, Equatable, Identifiable {
    var id: String { name }
    var name: String
    var value: String?
    var hasValue: Bool? = nil
}

struct PiModel: Decodable, Identifiable, Equatable {
    let id: String
    let name: String
    let description: String
    let isDefault: Bool
    let reasoningEfforts: [String]
    let defaultReasoningEffort: String
}

struct PiSettingsPayload: Codable, Equatable {
    var enabled: Bool
    var binaryPath: String
    var homePath: String
    var model: String
    var reasoningEffort: String
    var launchArgs: String
    var environment: [PiEnvEntry]
}

struct PiStatus: Decodable {
    let provider: String
    let displayName: String
    let enabled: Bool
    let model: String
    let installed: Bool
    let connected: Bool
    let version: String?
    let error: String?
    let checkedAt: String
    let models: [PiModel]
    let settings: PiSettingsPayload?
}

struct OutboxIdea: Codable, Identifiable, Equatable {
    let id: String
    var text: String
    var title: String? = nil
    var createdAt: String? = nil
    var images: [IdeaImage]? = nil
    var expectedUpdatedAt: String? = nil
    var editId: String? = nil
    var taskId: String? = nil
    var pendingUpload: NoteUpload? = nil
    var note: Idea {
        Idea(id: id, text: text, createdAt: createdAt ?? "", taskId: taskId, title: title, updatedAt: expectedUpdatedAt, images: images)
    }
}

struct NoteUpload: Codable, Equatable {
    let note: Idea
    let editId: String
    let expectedUpdatedAt: String?
}

struct PairingCode: Decodable { let code: String; let expiresAt: String }
struct PairedDevice: Decodable { let id: String; let token: String }
struct IDResponse: Decodable { let id: String }
struct APIError: Decodable { let error: String; var reason: String? = nil; var retryAt: Double? = nil }
