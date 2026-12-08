#if os(iOS)
import SwiftUI

/// Contextual sidebar for the Chat tab (persistent in unfolded landscape, presented as a sheet in single-column modes).
struct MobileConversationSidebar: View {
    @Bindable var store: FridayStore
    let selectedID: String?
    let startingNew: Bool
    let isSheet: Bool
    let select: (String) -> Void
    let createNew: () -> Void
    let dismiss: (() -> Void)?

    @State private var query = ""
    @Environment(\.locale) private var locale

    private var conversations: [WorkItem] {
        let items = store.tasks
            .filter { $0.agent == "friday" && $0.archivedAt == nil }
            .reversed()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Array(items) }
        return items.filter {
            $0.title.localizedStandardContains(trimmed)
                || $0.prompt.localizedStandardContains(trimmed)
                || ($0.messages?.last?.text.localizedStandardContains(trimmed) ?? false)
        }
    }

    private func conversationPreview(_ item: WorkItem) -> String? {
        let candidate = item.messages?.last?.text ?? (item.result.isEmpty ? item.prompt : item.result)
        let compact = candidate
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !compact.isEmpty, compact != item.title else { return nil }
        return compact
    }

    var body: some View {
        VStack(spacing: 0) {
            if !isSheet {
                HStack(spacing: 8) {
                    Text("Friday")
                        .font(.title3.weight(.semibold))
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
                        if query.isEmpty && !store.hasInitialSnapshot && store.error == nil && !store.connection.token.isEmpty {
                            VStack(spacing: 10) {
                                ProgressView()
                                Text(friday: "正在同步对话…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 48)
                        } else {
                            EmptyPanel(
                                icon: query.isEmpty ? FridaySymbols.chat : "magnifyingglass",
                                title: query.isEmpty ? "还没有对话" : "没有找到对话",
                                subtitle: query.isEmpty ? "开始一段新的对话，想到什么直接说。" : "试试其他关键词。"
                            )
                            .padding(.top, 24)
                        }
                    } else {
                        ForEach(conversations) { item in
                            let isSelected = !startingNew && selectedID == item.id
                            Button {
                                select(item.id)
                                dismiss?()
                            } label: {
                                HStack(alignment: .top, spacing: 10) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            if item.active {
                                                Circle()
                                                    .fill(FridayTheme.accent)
                                                    .frame(width: 6, height: 6)
                                            }
                                            Text(verbatim: item.title)
                                                .font(.subheadline.weight(isSelected ? .semibold : .medium))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Spacer(minLength: 4)
                                            Text(TaskRowPresentation.age(item, now: .now))
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(.tertiary)
                                        }
                                        if let preview = conversationPreview(item) {
                                            Text(verbatim: preview)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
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
                    FridaySymbolImage(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField(friday: "搜索对话", text: $query)
                        .font(.subheadline)
                        .textFieldStyle(.plain)
                        .submitLabel(.search)
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            FridaySymbolImage(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(friday: "清除搜索"))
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
                    .buttonStyle(FridaySymbolButtonStyle())
                    .accessibilityLabel(Text(friday: "新对话"))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
    }
}

/// Contextual sidebar for the Tasks tab in unfolded landscape split mode.
struct MobileTaskSidebar: View {
    @Bindable var store: FridayStore
    @Binding var scope: String?
    @Binding var selectedTask: String?
    let newTask: () -> Void
    let openTask: (String) -> Void

    @StateObject private var bulk = TaskBulkActions()

    private var ordinaryProjects: [Project] {
        store.projects.filter { $0.isScratch != true }
    }

    private var tasks: [WorkItem] {
        guard store.snapshotIdentity == store.connectionIdentity else { return [] }
        let active = store.tasks.filter {
            $0.localAgent && $0.subagentOrigin == nil && $0.delegationOrigin == nil && $0.archivedAt == nil
        }
        let filtered: [WorkItem]
        if let scope {
            filtered = active.filter { $0.projectId == scope }
        } else {
            filtered = active
        }
        return Array(filtered.reversed())
    }

    private var scopeTitle: String {
        if let scope, let project = store.projects.first(where: { $0.id == scope }) {
            return project.name
        }
        return "全部任务"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Menu {
                    Button {
                        scope = nil
                    } label: {
                        if scope == nil {
                            Label(friday: "全部任务", systemImage: "checkmark")
                        } else {
                            Text(friday: "全部任务")
                        }
                    }
                    if !ordinaryProjects.isEmpty {
                        Divider()
                        ForEach(ordinaryProjects) { project in
                            Button {
                                scope = project.id
                            } label: {
                                if scope == project.id {
                                    Label(project.name, systemImage: "checkmark")
                                } else {
                                    Text(verbatim: project.name)
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(fridayString: scopeTitle)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        FridaySymbolImage(systemName: "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                TaskSearchControl(store: store, scope: scope, openTask: openTask)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 8)

            TaskUndoNotice(store: store, state: store.taskUndo)
                .padding(.horizontal, 12)

            ScrollView {
                LazyVStack(spacing: 4) {
                    if tasks.isEmpty {
                        EmptyPanel(
                            icon: "checklist",
                            title: "交给 Friday 一件事",
                            subtitle: "从一个想法开始，或直接布置新任务。"
                        )
                        .padding(.top, 24)
                    } else {
                        ForEach(tasks) { task in
                            let isSelected = selectedTask == task.id
                            Button {
                                openTask(task.id)
                            } label: {
                                TaskRow(
                                    task: task,
                                    workspaceName: TaskWorkspaces.name(for: task, in: store.projects),
                                    workspace: TaskWorkspaces.project(for: task, in: store.projects),
                                    selected: isSelected,
                                    acknowledgeWake: { Task { await store.acknowledgeTaskWake(task) } }
                                )
                                .padding(.horizontal, 12)
                                .padding(.vertical, 4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(isSelected ? Color.primary.opacity(0.08) : .clear)
                                )
                                .foregroundStyle(FridayTheme.foreground)
                                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                            .taskActions(store: store, task: task, bulk: bulk.menu(store, row: task.id))
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
            .refreshable { await store.refresh() }

            Divider().opacity(0.4)

            Button(action: newTask) {
                HStack(spacing: 8) {
                    FridaySymbolImage(systemName: "plus")
                        .font(.subheadline.weight(.medium))
                    Text("Let's do it.")
                        .font(.subheadline.weight(.medium))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(selectedTask == nil ? FridayTheme.accent : .primary)
                .padding(.horizontal, 14)
                .frame(height: 40)
                .background(
                    Capsule().fill(selectedTask == nil ? FridayTheme.accent.opacity(0.12) : Color(uiColor: .tertiarySystemFill))
                )
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .taskBulkPresentation(store: store, actions: bulk)
    }
}

/// Unified settings section catalog for iOS single-column list and unfolded landscape split view.
enum MobileSettingsSection: String, CaseIterable, Identifiable, Hashable {
    case workspaces = "Workspace"
    case memories = "记忆"
    case providers = "Providers"
    case textGeneration = "文字生成"
    case sourceControl = "Source Control"
    case projectScripts = "项目脚本"
    case general = "通用"
    case appearance = "外观"
    case taskSidebar = "任务侧栏"
    case taskBehavior = "任务设置"
    case archived = "已归档任务"
    case connection = "连接与设备"
    case health = "健康与主动分享"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .workspaces: "folder"
        case .memories: "sparkles"
        case .providers: "cpu"
        case .textGeneration: "text.bubble"
        case .sourceControl: "arrow.triangle.branch"
        case .projectScripts: "play"
        case .general: "slider.horizontal.3"
        case .appearance: "circle.lefthalf.filled"
        case .taskSidebar: "sidebar.left"
        case .taskBehavior: "checklist"
        case .archived: "archivebox"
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
        case .textGeneration: TextGenerationSettingsView(store: store)
        case .sourceControl: SourceControlSettingsView(store: store)
        case .projectScripts: ProjectScriptsSettingsView(store: store)
        case .general: GeneralSettingsView(store: store)
        case .appearance: AppearanceSettingsView()
        case .taskSidebar: TaskSidebarSettingsView(store: store)
        case .taskBehavior: TaskBehaviorSettingsView(store: store)
        case .archived: TaskArchivedTasks(store: store)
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
                Text(friday: "我的 Friday")
                    .font(.title3.weight(.semibold))
                HStack(spacing: 8) {
                    FridaySymbolImage(systemName: store.connected ? "checkmark.circle" : "wifi.slash")
                        .foregroundStyle(store.connected ? FridayTheme.accent : .orange)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(fridayString: store.connected ? "主机已连接" : "等待连接主机")
                            .font(.caption.weight(.medium))
                        if !store.outbox.isEmpty {
                            Text(friday: "\(store.outbox.count) 条笔记待同步")
                                .font(.caption2)
                                .foregroundStyle(FridayTheme.secondaryText)
                        }
                    }
                }
                if let error = store.error {
                    Text(fridayString: error)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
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
                        Button {
                            selection = item
                        } label: {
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
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
        }
    }
}
#endif
