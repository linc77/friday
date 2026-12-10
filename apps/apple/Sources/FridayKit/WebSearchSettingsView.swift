import SwiftUI

struct WebSearchSettingsView: View {
    @Bindable var store: FridayStore
    @State private var status: WebSearchStatus?
    @State private var enabled = false
    @State private var apiKey = ""
    @State private var busy = false
    @State private var error: String?
    @State private var notice: String?

    private var editable: Bool { store.deviceId == "owner" && store.connected && status != nil && !busy }
    private var trimmedKey: String { apiKey.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool {
        guard editable else { return false }
        if !trimmedKey.isEmpty { return true }
        if enabled { return status?.configured == true }
        return status?.enabled == true
    }

    private var statusText: String {
        guard let status else { return store.connected ? "正在读取…" : "等待主机连接" }
        if status.connected { return "已启用" }
        return status.configured ? "已停用" : "未配置"
    }

    private var statusIcon: String {
        guard let status else { return "globe" }
        if status.connected { return "checkmark.circle" }
        return status.configured ? "circle.dashed" : "key"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsGroup("网页搜索") {
                SettingsRow("搜索引擎", detail: "通过 Tavily 实时搜索互联网信息、新闻与活动，并读取网页正文。") {
                    if status != nil {
                        FridaySymbolLabel(friday: statusText, systemImage: statusIcon)
                            .font(.system(size: 12))
                            .foregroundStyle(status?.connected == true ? FridayTheme.accent : .secondary)
                            .fixedSize()
                    } else {
                        Text(fridayString: statusText)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
                if status != nil, store.deviceId == "owner" {
                    SettingsDivider()
                    SettingsRow("启用网页搜索", detail: "开启后，Friday 遇到需要实时信息的提问时会自动联网搜索。") {
                        FridayToggle(isOn: $enabled) { Text(friday: "启用网页搜索") }
                            .labelsHidden()
                            .disabled(!editable)
                    }
                    SettingsDivider()
                    SettingsRow("Tavily API Key", detail: "密钥仅保存在主机上。留空可沿用已保存密钥。") {
                        SecureField(
                            friday: status?.configured == true ? "留空沿用，输入新密钥以替换" : "输入 Tavily API Key",
                            text: $apiKey
                        )
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Tavily API Key")
                        .frame(maxWidth: 280)
                        .disabled(!editable)
                    }
                    SettingsDivider()
                    SettingsRow("保存网页搜索", detail: "填写新密钥或开启搜索时会先验证 Tavily 连通性。") {
                        Button(friday: "验证并保存") { save() }
                            .buttonStyle(FridayButtonStyle(compact: true))
                            .disabled(!canSave)
                    }
                    if status?.configured == true {
                        SettingsDivider()
                        SettingsRow("移除搜索密钥", detail: "清除主机保存的 Tavily API Key 并关闭网页搜索。") {
                            Button(friday: "移除 API Key", role: .destructive) { removeKey() }
                                .buttonStyle(FridayButtonStyle(compact: true))
                                .disabled(!editable)
                        }
                    }
                }
            }
            if status != nil, store.deviceId != "owner" {
                Text(friday: "请在主机上配置网页搜索，所有已连接设备会共用。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            if busy { Text(friday: "正在验证网页搜索…").font(.caption).foregroundStyle(.secondary) }
            if let notice { Text(fridayString: notice).font(.caption).foregroundStyle(.secondary) }
            if let error { Text(fridayString: error).font(.caption).foregroundStyle(.orange).textSelection(.enabled) }
        }
        .task(id: store.connected) { if store.connected { await refresh() } }
        .onDisappear { apiKey = "" }
    }

    private func apply(_ value: WebSearchStatus) {
        status = value
        enabled = value.enabled
        apiKey = ""
    }

    private func save() {
        let identity = store.connectionIdentity
        let nextEnabled = enabled || (!trimmedKey.isEmpty && status?.configured != true)
        var body: [String: Any] = ["enabled": nextEnabled]
        if !trimmedKey.isEmpty { body["apiKey"] = trimmedKey }
        busy = true
        error = nil
        notice = nil
        Task {
            defer { if identity == store.connectionIdentity { busy = false } }
            do {
                let value = try await store.connection.decode(WebSearchStatus.self, "/api/web-search", method: "PUT", body: body, timeout: 30)
                guard identity == store.connectionIdentity else { return }
                apply(value)
                notice = value.connected ? "网页搜索已启用。" : "网页搜索配置已保存。"
            } catch {
                if identity == store.connectionIdentity { self.error = error.localizedDescription }
            }
        }
    }

    private func removeKey() {
        let identity = store.connectionIdentity
        busy = true
        error = nil
        notice = nil
        Task {
            defer { if identity == store.connectionIdentity { busy = false } }
            do {
                let value = try await store.connection.decode(WebSearchStatus.self, "/api/web-search/key", method: "DELETE")
                guard identity == store.connectionIdentity else { return }
                apply(value)
                notice = "Tavily API Key 已移除。"
            } catch {
                if identity == store.connectionIdentity { self.error = error.localizedDescription }
            }
        }
    }

    private func refresh() async {
        let identity = store.connectionIdentity
        do {
            let value = try await store.connection.decode(WebSearchStatus.self, "/api/web-search")
            guard identity == store.connectionIdentity, !Task.isCancelled else { return }
            apply(value)
            error = nil
        } catch {
            if identity == store.connectionIdentity, !Task.isCancelled, !Connection.isCancellation(error) {
                self.error = error.localizedDescription
            }
        }
    }
}
