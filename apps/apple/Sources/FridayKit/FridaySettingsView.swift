#if os(macOS)
import SwiftUI

enum FridaySettingsSection: String, CaseIterable, Identifiable {
    case general = "通用"
    case appearance = "外观"
    case workspaces = "Workspace"
    case memories = "记忆"
    case providers = "Providers"
    case health = "健康与主动分享"
    case devices = "设备管理"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .general: "slider.horizontal.3"
        case .appearance: "circle.lefthalf.filled"
        case .workspaces: "folder"
        case .memories: "sparkles"
        case .providers: "cpu"
        case .health: "heart.text.square"
        case .devices: "laptopcomputer.and.iphone"
        }
    }

    var searchTerms: String {
        switch self {
        case .general: "通用 Friday Workspace 默认 工作目录 文件 路径 语言 中文 英文 General Language"
        case .appearance: "外观 主题 系统 浅色 深色 字体 字号 正文 代码 布局 配色 高亮 Appearance Theme"
        case .workspaces: "Workspace 项目 目录 工作区 背景 约定 Projects Directory"
        case .memories: "记忆 长期记忆 偏好 习惯 背景 Memory Memories Preferences"
        case .providers: "Providers 模型服务 供应商 Base URL API 密钥 Friday DeepSeek Pi 编码 模型 推理 网页搜索 联网 搜索 Tavily Web Search"
        case .health: "健康 主动 分享 睡眠 步数 心率 推送 通知 APNs Health Proactive Notifications"
        case .devices: "设备管理 iPhone Mac 主机 连接 配对码 访问 撤销 重新连接 Devices Connection"
        }
    }
}

struct FridaySettingsView: View {
    @Bindable var store: FridayStore
    @Binding var selection: FridaySettingsSection
    @State private var search = ""

    private var filteredSections: [FridaySettingsSection] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return FridaySettingsSection.allCases.filter {
            query.isEmpty || $0.searchTerms.localizedStandardContains(query)
        }
    }

    var body: some View {
        HStack(spacing: FridayTheme.paneSpacing) {
            sidebar.fridayPaneSurface()
            Group {
                switch selection {
                case .general: GeneralSettingsView(store: store)
                case .appearance: AppearanceSettingsView()
                case .workspaces: ProjectsView(store: store)
                case .memories: MemoriesView(store: store)
                case .providers: ProvidersView(store: store)
                case .health: HealthSettingsView(store: store)
                case .devices: ConnectionView(store: store)
                }
            }
            .id(selection)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .fridayPaneSurface()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tint(FridayTheme.accent)
        .symbolRenderingMode(.monochrome)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(friday: "设置")
                .font(.system(size: 17, weight: .semibold))
                .padding(.horizontal, 8)
            HStack(spacing: 7) {
                FridaySymbolImage(systemName: "magnifyingglass").foregroundStyle(FridayTheme.secondaryText)
                TextField(friday: "搜索设置", text: $search)
                    .textFieldStyle(.plain)
                    .accessibilityLabel(Text(friday: "搜索设置"))
                if !search.isEmpty {
                    Button { search = "" } label: {
                        FridaySymbolImage(systemName: "xmark.circle.fill").foregroundStyle(FridayTheme.secondaryText)
                    }
                    .buttonStyle(FridaySymbolButtonStyle())
                    .accessibilityLabel(Text(friday: "清除搜索"))
                }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))

            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    navigationGroup("通用", sections: [.general, .appearance])
                    navigationGroup("Friday", sections: [.workspaces, .memories, .providers, .health])
                    navigationGroup("连接与同步", sections: [.devices])
                    if filteredSections.isEmpty {
                        Text(friday: "没有匹配的设置")
                            .font(.caption).foregroundStyle(FridayTheme.secondaryText)
                            .padding(.horizontal, 8)
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
        .padding(.horizontal, 12)
        .padding(.top, 22)
        .padding(.bottom, 16)
        .frame(width: 220)
        .frame(maxHeight: .infinity, alignment: .top)
        .background { FridayChatBackgroundView(fallback: FridayTheme.canvas).ignoresSafeArea() }
    }

    @ViewBuilder private func navigationGroup(_ title: String, sections: [FridaySettingsSection]) -> some View {
        let visible = sections.filter { filteredSections.contains($0) }
        if !visible.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(fridayString: title)
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(FridayTheme.secondaryText)
                    .padding(.horizontal, 8).padding(.bottom, 4)
                ForEach(visible) { section in
                    Button { selection = section } label: {
                        HStack(spacing: 9) {
                            FridaySymbolImage(systemName: section.icon)
                                .font(.system(size: 13, weight: .regular))
                                .frame(width: 16)
                            Text(fridayString: section.rawValue).font(FridayTheme.interfaceFont)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 30)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(SettingsNavigationStyle(selected: selection == section))
                    .accessibilityAddTraits(selection == section ? .isSelected : [])
                }
            }
        }
    }
}

private struct SettingsNavigationStyle: ButtonStyle {
    let selected: Bool
    func makeBody(configuration: Configuration) -> some View {
        SettingsNavigationBody(configuration: configuration, selected: selected)
    }
}

private struct SettingsNavigationBody: View {
    let configuration: ButtonStyleConfiguration
    let selected: Bool
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    private var backgroundOpacity: Double {
        if isEnabled && configuration.isPressed { return 0.10 }
        if selected { return 0.065 }
        return isEnabled && hovering ? 0.045 : 0
    }

    var body: some View {
        configuration.label
            .foregroundStyle(FridayTheme.foreground)
            .background(.primary.opacity(backgroundOpacity), in: RoundedRectangle(cornerRadius: 7))
            .onHover { hovering = $0 }
            .fridayInteractiveCursor()
    }
}
#endif
