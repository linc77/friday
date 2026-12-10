#if os(iOS)
import SwiftUI

struct MobileConversationSidebar: View {
    @Bindable var store: FridayStore
    let selectedID: String?
    let startingNew: Bool
    let isSheet: Bool
    let select: (String) -> Void
    let createNew: () -> Void
    let dismiss: (() -> Void)?

    @State private var query = ""

    private var conversations: [WorkItem] {
        let items = store.conversations.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            return lhs.updatedAt > rhs.updatedAt
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return items }
        return items.filter {
            $0.title.localizedStandardContains(trimmed)
                || $0.prompt.localizedStandardContains(trimmed)
                || ($0.messages?.last?.text.localizedStandardContains(trimmed) ?? false)
        }
    }

    private func conversationPreview(_ item: WorkItem) -> String? {
        let candidate = item.messages?.last?.text ?? (item.result.isEmpty ? item.prompt : item.result)
        let compact = candidate.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !compact.isEmpty, compact != item.title else { return nil }
        return compact
    }

    var body: some View {
        VStack(spacing: 0) {
            if !isSheet {
                HStack(spacing: 8) {
                    Text("Friday").font(.title3.weight(.semibold))
                    Spacer(minLength: 0)
                    Button(action: createNew) {
                        FridaySymbolImage(systemName: "square.and.pencil")
                            .font(.system(size: 17, weight: .regular))
                            .frame(width: 36, height: 36)
                    }
                    .buttonStyle(FridaySymbolButtonStyle())
                    .accessibilityLabel(Text(friday: "新对话"))
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 8)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if conversations.isEmpty {
                        EmptyPanel(
                            icon: query.isEmpty ? FridaySymbols.chat : "magnifyingglass",
                            title: query.isEmpty ? "还没有对话" : "没有找到对话",
                            subtitle: query.isEmpty ? "开始一段新的对话，想到什么直接说。" : "试试其他关键词。"
                        )
                        .padding(.top, 24)
                    } else {
                        ForEach(conversations) { item in
                            let isSelected = !startingNew && selectedID == item.id
                            Button {
                                select(item.id)
                                dismiss?()
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        if item.active {
                                            Circle().fill(FridayTheme.accent).frame(width: 6, height: 6)
                                        }
                                        Text(verbatim: item.title)
                                            .font(.subheadline.weight(isSelected ? .semibold : .medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Spacer(minLength: 4)
                                    }
                                    if let preview = conversationPreview(item) {
                                        Text(verbatim: preview)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(isSelected ? Color.primary.opacity(0.08) : .clear)
                                )
                                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
            .scrollDismissesKeyboard(.interactively)

            Divider().opacity(0.4)

            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    FridaySymbolImage(systemName: "magnifyingglass").font(.caption).foregroundStyle(.secondary)
                    TextField(friday: "搜索对话", text: $query).font(.subheadline).textFieldStyle(.plain).submitLabel(.search)
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            FridaySymbolImage(systemName: "xmark.circle.fill").font(.caption).foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 36)
                .background(Color(uiColor: .tertiarySystemFill), in: Capsule())

                if isSheet {
                    Button {
                        createNew()
                        dismiss?()
                    } label: {
                        FridaySymbolImage(systemName: "square.and.pencil")
                            .font(.system(size: 16))
                            .frame(width: 36, height: 36)
                            .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(friday: "新对话"))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .background { FridayChatBackgroundView(fallback: Color(uiColor: .secondarySystemGroupedBackground)).ignoresSafeArea() }
    }
}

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
