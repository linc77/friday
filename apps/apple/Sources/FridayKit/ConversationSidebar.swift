#if os(macOS)
import SwiftUI

struct ConversationSidebar: View {
    @Bindable var store: FridayStore
    @Binding var selectedID: String?
    @Binding var startingNew: Bool
    let onNew: () -> Void

    @State private var query = ""
    @State private var renaming: WorkItem?
    @State private var renameText = ""

    private var filtered: [WorkItem] {
        let items = store.conversations
            .sorted { lhs, rhs in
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

    private var pinnedItems: [WorkItem] { filtered.filter(\.isPinned) }
    private var regularItems: [WorkItem] { filtered.filter { !$0.isPinned } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(friday: "对话")
                    .font(.system(size: 16, weight: .semibold))
                Spacer(minLength: 0)
                Button(action: onNew) {
                    FridaySymbolImage(systemName: "square.and.pencil")
                        .font(.system(size: 13))
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(FridaySymbolButtonStyle())
                .accessibilityLabel(Text(friday: "新对话"))
                .help(Text(friday: "新对话"))
            }
            .padding(.horizontal, 12)
            .padding(.top, 18)

            HStack(spacing: 6) {
                FridaySymbolImage(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(FridayTheme.secondaryText)
                TextField(friday: "搜索对话", text: $query)
                    .font(.system(size: 12))
                    .textFieldStyle(.plain)
                if !query.isEmpty {
                    Button { query = "" } label: {
                        FridaySymbolImage(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(FridayTheme.secondaryText)
                    }
                    .buttonStyle(FridaySymbolButtonStyle())
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 10)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if filtered.isEmpty {
                        Text(fridayString: query.isEmpty ? "还没有对话" : "没有找到匹配的对话")
                            .font(.caption)
                            .foregroundStyle(FridayTheme.secondaryText)
                            .padding(.horizontal, 14)
                            .padding(.top, 16)
                    } else {
                        if !pinnedItems.isEmpty {
                            sectionHeader("置顶")
                            ForEach(pinnedItems) { row($0) }
                        }
                        if !regularItems.isEmpty {
                            if !pinnedItems.isEmpty { sectionHeader("最近") }
                            ForEach(regularItems) { row($0) }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
            .scrollIndicators(.hidden)
        }
        .frame(width: 240)
        .frame(maxHeight: .infinity, alignment: .top)
        .background { FridayChatBackgroundView(fallback: FridayTheme.canvas).ignoresSafeArea() }
        .sheet(item: $renaming) { item in
            VStack(alignment: .leading, spacing: 14) {
                Text(friday: "重命名对话").font(.headline)
                TextField(friday: "对话标题", text: $renameText).textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button(friday: "取消") { renaming = nil }
                    Button(friday: "保存") {
                        let title = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                        renaming = nil
                        if !title.isEmpty {
                            Task { await store.updateTask(item.id, changes: ["title": title]) }
                        }
                    }
                    .buttonStyle(FridayButtonStyle(prominent: true, compact: true))
                    .disabled(renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(20)
            .frame(width: 340)
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(fridayString: title)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(FridayTheme.secondaryText)
            .padding(.horizontal, 8)
            .padding(.top, 10)
            .padding(.bottom, 4)
    }

    private func row(_ item: WorkItem) -> some View {
        let isSelected = !startingNew && selectedID == item.id
        let preview = previewText(item)
        return Button {
            startingNew = false
            selectedID = item.id
            if item.unread == true {
                Task { await store.updateTask(item.id, changes: ["read": true]) }
            }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if item.active {
                        Circle()
                            .fill(FridayTheme.accent)
                            .frame(width: 6, height: 6)
                    } else if item.unread == true && !isSelected {
                        Circle()
                            .fill(FridayTheme.accent.opacity(0.6))
                            .frame(width: 6, height: 6)
                    }
                    if item.personalTopic == "health" {
                        FridaySymbolImage(systemName: "heart.text.square")
                            .font(.system(size: 11))
                            .foregroundStyle(FridayTheme.secondaryText)
                    }
                    Text(verbatim: item.title)
                        .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(FridayTheme.foreground)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if item.isPinned {
                        FridaySymbolImage(systemName: "pin.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.tertiary)
                    }
                }
                if let preview {
                    Text(verbatim: preview)
                        .font(.system(size: 11))
                        .foregroundStyle(FridayTheme.secondaryText)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(ConversationRowButtonStyle(selected: isSelected))
        .contextMenu {
            Button {
                Task { await store.updateTask(item.id, changes: ["pinned": !item.isPinned]) }
            } label: {
                Text(fridayString: item.isPinned ? "取消置顶" : "置顶")
            }
            Button(friday: "重命名…") {
                renameText = item.title
                renaming = item
            }
            Divider()
            Button(friday: "删除", role: .destructive) {
                if selectedID == item.id { selectedID = nil }
                Task { await store.deleteTask(item.id) }
            }
        }
    }

    private func previewText(_ item: WorkItem) -> String? {
        let raw = item.messages?.last?.text ?? (item.result.isEmpty ? item.prompt : item.result)
        let compact = raw.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !compact.isEmpty, compact != item.title else { return nil }
        return compact
    }
}

private struct ConversationRowButtonStyle: ButtonStyle {
    let selected: Bool
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(.primary.opacity(selected ? 0.075 : (configuration.isPressed ? 0.09 : (hovering ? 0.04 : 0))))
            )
            .onHover { hovering = $0 }
            .fridayInteractiveCursor()
    }
}
#endif
