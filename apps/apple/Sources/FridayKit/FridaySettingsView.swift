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
        case .appearance: "外观 主题 系统 浅色 深色 界面背景 壁纸 浅蓝线稿 字体 字号 正文 代码 布局 配色 高亮 Appearance Theme Wallpaper Light Blue Sketch"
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
    @Binding var selection: FridaySettingsSection?
    @State private var search = ""

    private var filteredSections: [FridaySettingsSection] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return FridaySettingsSection.allCases.filter {
            query.isEmpty || $0.searchTerms.localizedStandardContains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let section = selection {
                Button { selection = nil } label: {
                    FridaySymbolLabel(friday: "设置", systemImage: "chevron.left")
                }
                .buttonStyle(FridayButtonStyle(compact: true))
                .padding(.horizontal, 20)
                .padding(.top, 14)
                detail(section)
                    .id(section)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                categories
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .fridayPaneSurface()
        .padding([.horizontal, .bottom], FridayTheme.windowEdgeInset)
        .tint(FridayTheme.accent)
        .symbolRenderingMode(.monochrome)
    }

    @ViewBuilder private func detail(_ section: FridaySettingsSection) -> some View {
        switch section {
        case .general: GeneralSettingsView(store: store)
        case .appearance: AppearanceSettingsView()
        case .workspaces: ProjectsView(store: store)
        case .memories: MemoriesView(store: store)
        case .providers: ProvidersView(store: store)
        case .health: HealthSettingsView(store: store)
        case .devices: ConnectionView(store: store)
        }
    }

    private var categories: some View {
        VStack(alignment: .leading, spacing: 20) {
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
            .font(.system(size: 13))
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(.primary.opacity(0.045), in: Capsule())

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
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
                            FridaySymbolImage(systemName: "chevron.right")
                                .font(.caption).foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 38)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(SettingsNavigationStyle())
                }
            }
        }
    }
}

private struct SettingsNavigationStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SettingsNavigationBody(configuration: configuration)
    }
}

private struct SettingsNavigationBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    private var backgroundOpacity: Double {
        if isEnabled && configuration.isPressed { return 0.10 }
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
