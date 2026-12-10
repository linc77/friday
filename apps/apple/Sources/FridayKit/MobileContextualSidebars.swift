#if os(iOS)
import SwiftUI

enum MobileSettingsSection: String, CaseIterable, Identifiable, Hashable {
    case workspaces = "Workspace"
    case memories = "记忆"
    case providers = "Providers"
    case general = "通用"
    case appearance = "外观"
    case connection = "连接与设备"
    case health = "健康与主动分享"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .workspaces: "folder"
        case .memories: "sparkles"
        case .providers: "cpu"
        case .general: "slider.horizontal.3"
        case .appearance: "circle.lefthalf.filled"
        case .connection: "laptopcomputer.and.iphone"
        case .health: "heart.text.square"
        }
    }

    @MainActor @ViewBuilder
    func destination(store: FridayStore) -> some View {
        switch self {
        case .workspaces: ProjectsView(store: store)
        case .memories: MemoriesView(store: store)
        case .providers: ProvidersView(store: store)
        case .general: GeneralSettingsView(store: store)
        case .appearance: AppearanceSettingsView()
        case .connection: ConnectionView(store: store)
        case .health: HealthSettingsView(store: store)
        }
    }
}

struct MobileSettingsSidebar: View {
    @Bindable var store: FridayStore
    @Binding var selection: MobileSettingsSection

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text(friday: "我的 Friday").font(.title3.weight(.semibold))
                HStack(spacing: 8) {
                    FridaySymbolImage(systemName: store.connected ? "checkmark.circle" : "wifi.slash")
                        .foregroundStyle(store.connected ? FridayTheme.accent : .orange)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(fridayString: store.connected ? "主机已连接" : "等待连接主机").font(.caption.weight(.medium))
                        if !store.outbox.isEmpty {
                            Text(friday: "\(store.outbox.count) 条笔记待同步").font(.caption2).foregroundStyle(FridayTheme.secondaryText)
                        }
                    }
                }
                if let error = store.error {
                    Text(fridayString: error).font(.caption2).foregroundStyle(.orange).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 10)

            Divider().opacity(0.4)

            ScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(MobileSettingsSection.allCases) { item in
                        let isSelected = selection == item
                        Button { selection = item } label: {
                            HStack(spacing: 10) {
                                FridaySymbolImage(systemName: item.icon)
                                    .font(.system(size: 15))
                                    .foregroundStyle(isSelected ? FridayTheme.accent : .secondary)
                                    .frame(width: 22)
                                Text(fridayString: item.rawValue)
                                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(isSelected ? Color.primary.opacity(0.08) : .clear))
                            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
        }
        .background { FridayChatBackgroundView(fallback: Color(uiColor: .secondarySystemGroupedBackground)).ignoresSafeArea() }
    }
}
#endif
