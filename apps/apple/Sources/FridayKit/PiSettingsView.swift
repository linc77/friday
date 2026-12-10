import SwiftUI

struct PiSettingsView: View {
    @Bindable var store: FridayStore
    @State private var status: PiStatus?
    @State private var enabled = false
    @State private var binaryPath = "pi"
    @State private var homePath = ""
    @State private var model = "default"
    @State private var reasoningEffort = ""
    @State private var launchArgs = ""
    @State private var busy = false
    @State private var error: String?
    @State private var notice: String?

    private var editable: Bool { store.deviceId == "owner" && store.connected && !busy }
    private var selectedModel: PiModel? { status?.models.first { $0.id == model } }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 6) {
                FridaySymbolLabel("Pi", systemImage: "terminal")
                    .font(.system(size: 14, weight: .medium))
                Text(friday: "本地执行引擎 · 负责 Friday 委派的编码与工程任务").font(.system(size: 12)).foregroundStyle(.secondary)
            }

            SettingsGroup("运行状态") {
                SettingsRow("连接状态", detail: status?.error ?? "由本机 pi CLI 通过原生 RPC 执行任务。") {
                    if let status {
                        FridaySymbolLabel(
                            friday: status.connected ? "已就绪" : (status.enabled ? "未就绪" : "已停用"),
                            systemImage: status.connected ? "checkmark.circle" : "circle.dashed"
                        )
                        .font(.system(size: 12))
                        .foregroundStyle(status.connected ? FridayTheme.accent : .secondary)
                    } else {
                        Text(fridayString: store.connected ? "正在检查…" : "等待主机连接")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                if let version = status?.version {
                    SettingsDivider()
                    SettingsRow("版本") {
                        Text(version).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
                    }
                }
                if store.deviceId == "owner" {
                    SettingsDivider()
                    SettingsRow("重新检测", detail: "刷新本机 Pi 可执行文件与模型列表。") {
                        Button(friday: "重新检测") { check() }
                            .buttonStyle(FridayButtonStyle(compact: true))
                            .disabled(!editable)
                    }
                }
            }

            if store.deviceId == "owner" {
                SettingsGroup("基础配置") {
                    SettingsRow("启用 Pi", detail: "允许 Friday 在你批准后将编码和复杂任务交给 Pi 执行。") {
                        FridayToggle(isOn: $enabled) { Text(friday: "启用 Pi") }
                            .labelsHidden()
                            .fridayInteractiveCursor()
                            .disabled(!editable)
                    }
                    SettingsDivider()
                    SettingsRow("可执行文件", detail: "默认使用 PATH 中的 pi，也可填写绝对路径。") {
                        TextField("pi", text: $binaryPath)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 260)
                    }
                    SettingsDivider()
                    SettingsRow("配置目录", detail: "留空默认使用 ~/.pi/agent（PI_CODING_AGENT_DIR）。") {
                        TextField("~/.pi/agent", text: $homePath)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 260)
                    }
                    if let models = status?.models, !models.isEmpty {
                        SettingsDivider()
                        SettingsRow("默认模型") {
                            Picker("", selection: $model) {
                                ForEach(models) { item in
                                    Text(item.name).tag(item.id)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 260)
                            .fridayInteractiveCursor()
                        }
                    }
                    if let efforts = selectedModel?.reasoningEfforts, !efforts.isEmpty {
                        SettingsDivider()
                        SettingsRow("推理强度") {
                            Picker("", selection: $reasoningEffort) {
                                Text(friday: "默认").tag("")
                                ForEach(efforts, id: \.self) { level in
                                    Text(level).tag(level)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 160)
                            .fridayInteractiveCursor()
                        }
                    }
                    SettingsDivider()
                    SettingsRow("附加启动参数", detail: "可选，传递给 pi --mode rpc 的额外参数。") {
                        TextField("", text: $launchArgs)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 260)
                    }
                }
                .disabled(!editable)

                HStack(spacing: 12) {
                    Button(friday: "保存配置") { save() }
                        .buttonStyle(FridayButtonStyle(prominent: true, compact: true))
                        .disabled(!editable)
                    if busy { ProgressView().controlSize(.small) }
                }
            } else {
                Text(friday: "请在主机上配置 Pi，配对设备会自动使用主机上的 Pi 执行任务。")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }

            if let notice { Text(fridayString: notice).font(.caption).foregroundStyle(.secondary) }
            if let error { Text(fridayString: error).font(.caption).foregroundStyle(.orange).textSelection(.enabled) }
        }
        .task(id: store.connected) { if store.connected { await load() } }
    }

    private func apply(_ value: PiStatus) {
        status = value
        if let settings = value.settings {
            enabled = settings.enabled
            binaryPath = settings.binaryPath
            homePath = settings.homePath
            model = settings.model
            reasoningEffort = settings.reasoningEffort
            launchArgs = settings.launchArgs
        } else {
            enabled = value.enabled
            model = value.model
        }
    }

    private func load() async {
        do {
            let value = try await store.connection.decode(PiStatus.self, "/api/agents/pi")
            apply(value)
            error = nil
        } catch {
            if !Task.isCancelled && !Connection.isCancellation(error) { self.error = error.localizedDescription }
        }
    }

    private func check() {
        busy = true; error = nil; notice = nil
        Task {
            defer { busy = false }
            do {
                let value = try await store.connection.decode(PiStatus.self, "/api/agents/pi/check", method: "POST", body: [:], timeout: 30)
                apply(value)
                notice = value.connected ? "Pi 检测正常。" : nil
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func save() {
        busy = true; error = nil; notice = nil
        Task {
            defer { busy = false }
            do {
                let body: [String: Any] = [
                    "enabled": enabled,
                    "binaryPath": binaryPath,
                    "homePath": homePath,
                    "model": model,
                    "reasoningEffort": reasoningEffort,
                    "launchArgs": launchArgs,
                ]
                let value = try await store.connection.decode(PiStatus.self, "/api/agents/pi/settings", method: "PUT", body: body, timeout: 30)
                apply(value)
                notice = "Pi 配置已保存。"
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
