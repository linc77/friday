import SwiftUI
#if os(macOS)
import AppKit
import UniformTypeIdentifiers
#endif

struct ConversationDetailView: View {
    @ReadingPreferences private var reading: ReadingStyle
    @Bindable var store: FridayStore
    let id: String
    var onDeleted: (() -> Void)? = nil

    @State private var message = ""
    @State private var images: [IdeaImage] = []
    @State private var requestId = UUID().uuidString
    @State private var sending = false
    @State private var sendError: String?
    @State private var followingEnd = true
    @State private var scrollRequest = 0
    @FocusState private var composerFocused: Bool
    #if os(iOS)
    @Environment(\.fridayMobileLayout) private var mobileLayout
    #endif

    private var task: WorkItem? { store.tasks.first { $0.id == id } }
    private var delegatedTasks: [WorkItem] { store.delegatedPiTasks(for: id) }
    private var linkedProject: Project? {
        guard let pid = task?.projectId else { return nil }
        return store.projects.first { $0.id == pid }
    }
    private var canSend: Bool {
        guard let task, store.connected, !sending, !task.active else { return false }
        return !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty
    }

    var body: some View {
        Group {
            if let task {
                conversationBody(task)
            } else {
                EmptyPanel(icon: FridaySymbols.chat, title: "对话不存在", subtitle: "请选择其他对话或开始新对话。")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(FridayTheme.conversationCanvas)
            }
        }
        .onChange(of: id) { _, _ in
            message = ""
            images = []
            requestId = UUID().uuidString
            sendError = nil
            followingEnd = true
        }
        .task(id: id) {
            if task?.unread == true {
                await store.updateTask(id, changes: ["read": true])
            }
        }
    }

    @ViewBuilder
    private func conversationBody(_ task: WorkItem) -> some View {
        #if os(macOS)
        VStack(spacing: 0) {
            header(task)
            Divider().opacity(0.45)
            transcriptArea(task)
            macComposer(task)
        }
        .background(FridayTheme.conversationCanvas)
        #else
        GeometryReader { geometry in
            let topInset = mobileLayout.usesTopSafeAreaFade ? geometry.safeAreaInsets.top : 0
            transcriptArea(task, topInset: topInset)
                .ignoresSafeArea(.container, edges: mobileLayout.usesTopSafeAreaFade ? .top : [])
                .modifier(FridayHiddenTopScrollEdge())
                .modifier(FridayMobileTopFade(inset: topInset))
        }
        .background(FridayTheme.conversationCanvas)
        .fridayMobileBottomBar {
            FridayMobileComposerDock(notice: sendError ?? store.error) {
                if task.active {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(fridayString: activityLabel(task))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(friday: "停止") { Task { await store.cancelTask(task.id) } }
                            .buttonStyle(FridayButtonStyle(compact: true))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                } else {
                    FridayMobileComposer(
                        message: $message,
                        placeholder: "继续告诉 Friday…",
                        sending: sending,
                        disabled: !canSend,
                        send: { send(task) }
                    )
                }
            }
        }
        #endif
    }

    #if os(macOS)
    private func header(_ task: WorkItem) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: task.title)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                if let project = linkedProject {
                    HStack(spacing: 5) {
                        FridaySymbolImage(systemName: "folder").font(.system(size: 10))
                        Text(verbatim: project.name).font(.system(size: 11))
                    }
                    .foregroundStyle(FridayTheme.secondaryText)
                }
            }
            Spacer(minLength: 8)
            if task.active {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(fridayString: activityLabel(task))
                        .font(.caption)
                        .foregroundStyle(FridayTheme.secondaryText)
                }
            }
            Button {
                Task { await store.updateTask(task.id, changes: ["pinned": !task.isPinned]) }
            } label: {
                FridaySymbolImage(systemName: task.isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 12))
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(FridaySymbolButtonStyle())
            .help(Text(fridayString: task.isPinned ? "取消置顶" : "置顶"))

            Button(role: .destructive) {
                Task {
                    await store.deleteTask(task.id)
                    onDeleted?()
                }
            } label: {
                FridaySymbolImage(systemName: "trash")
                    .font(.system(size: 12))
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(FridaySymbolButtonStyle())
            .help(Text(friday: "删除对话"))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }
    #endif

    private func transcriptArea(_ task: WorkItem, topInset: CGFloat = 0) -> some View {
        let messages = displayMessages(task)
        let scrollSignature = "\(messages.count):\(messages.last?.text.count ?? 0):\(delegatedTasks.count):\(delegatedTasks.last?.events.count ?? 0):\(task.pendingApprovals.count):\(task.status)"
        return ScrollViewReader { proxy in
            ZStack(alignment: .bottom) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(messages) { item in
                            MessageBubbleView(store: store, message: item, workspacePath: task.cwd)
                        }

                        if !delegatedTasks.isEmpty {
                            ForEach(delegatedTasks) { child in
                                PiDelegationCard(store: store, task: child)
                            }
                        }

                        if task.status == "needs_project" {
                            WorkspaceChoice(store: store, task: task)
                        }

                        ForEach(task.pendingApprovals) { approval in
                            ApprovalCardView(store: store, taskId: task.id, approval: approval)
                        }

                        if task.active && task.pendingApprovals.isEmpty {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text(fridayString: activityLabel(task))
                                    .font(.callout)
                                    .foregroundStyle(FridayTheme.secondaryText)
                            }
                            .padding(.vertical, 4)
                        }

                        if let error = task.error, !error.isEmpty {
                            HStack(alignment: .top, spacing: 8) {
                                FridaySymbolImage(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                Text(verbatim: error)
                                    .font(.callout)
                                    .foregroundStyle(.orange)
                                    .textSelection(.enabled)
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                        }

                        Color.clear.frame(height: 1).id("conversation-bottom")
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, topInset + 20)
                    .padding(.bottom, 24)
                    .frame(maxWidth: reading.contentWidth)
                    .frame(maxWidth: .infinity)
                }
                #if os(iOS)
                .scrollDismissesKeyboard(.interactively)
                #endif
                .onChange(of: scrollSignature) { _, _ in
                    if followingEnd {
                        withAnimation(.easeOut(duration: 0.15)) {
                            proxy.scrollTo("conversation-bottom", anchor: .bottom)
                        }
                    }
                }
                .onChange(of: scrollRequest) { _, _ in
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo("conversation-bottom", anchor: .bottom)
                    }
                }
                .onAppear {
                    proxy.scrollTo("conversation-bottom", anchor: .bottom)
                }

                if !followingEnd {
                    Button {
                        followingEnd = true
                        scrollRequest += 1
                    } label: {
                        FridaySymbolLabel(friday: "回到底部", systemImage: "arrow.down")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.regularMaterial, in: Capsule())
                            .overlay(Capsule().strokeBorder(.primary.opacity(0.1)))
                    }
                    .buttonStyle(FridaySymbolButtonStyle())
                    .padding(.bottom, 12)
                }
            }
        }
    }

    #if os(macOS)
    private func macComposer(_ task: WorkItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let sendError {
                Text(fridayString: sendError)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 4)
            }
            VStack(alignment: .leading, spacing: 10) {
                if !images.isEmpty {
                    TaskImageRail(store: store, images: images, remove: { imageId in
                        images.removeAll { $0.id == imageId }
                    }, disabled: sending)
                }
                ZStack(alignment: .topLeading) {
                    if message.isEmpty {
                        Text(friday: "继续告诉 Friday…（Enter 发送，Shift+Enter 换行）")
                            .font(reading.bodyFont)
                            .foregroundStyle(.tertiary)
                            .padding(.leading, 5)
                            .padding(.top, 6)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $message)
                        .font(reading.bodyFont)
                        .frame(minHeight: 54, maxHeight: 160)
                        .fixedSize(horizontal: false, vertical: true)
                        .scrollContentBackground(.hidden)
                        .focused($composerFocused)
                        .onChatSubmit { send(task) }
                }
                HStack(spacing: 10) {
                    Button { pickImages() } label: {
                        FridaySymbolImage(systemName: "photo")
                            .font(.system(size: 13))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(FridaySymbolButtonStyle())
                    .disabled(sending || task.active)
                    .help(Text(friday: "添加图片"))

                    Spacer(minLength: 0)

                    if task.active {
                        Button {
                            Task { await store.cancelTask(task.id) }
                        } label: {
                            FridaySymbolLabel(friday: "停止", systemImage: "stop.fill")
                        }
                        .buttonStyle(FridayButtonStyle(compact: true))
                    } else {
                        if sending { ProgressView().controlSize(.small) }
                        Button {
                            send(task)
                        } label: {
                            FridaySymbolLabel(friday: "发送", systemImage: "arrow.up")
                        }
                        .buttonStyle(FridayButtonStyle(prominent: true, compact: true))
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(!canSend)
                    }
                }
            }
            .padding(14)
            .fridayCard(highlighted: composerFocused)
        }
        .frame(maxWidth: reading.contentWidth)
        .padding(.horizontal, 24)
        .padding(.top, 8)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity)
        .onChange(of: message) { _, _ in
            if !sending { requestId = UUID().uuidString; sendError = nil }
        }
    }

    private func pickImages() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task {
            for url in urls {
                do {
                    let input = try await Task.detached(priority: .userInitiated) { try TaskAttachmentImport.read(url) }.value
                    guard input.isImage else { continue }
                    let image = try IdeaImageCache.importImage(input.data, name: input.name)
                    if !images.contains(where: { $0.id == image.id }) { images.append(image) }
                } catch {
                    sendError = error.localizedDescription
                }
            }
        }
    }
    #endif

    private func send(_ task: WorkItem) {
        guard canSend else { return }
        let text = message
        let attached = images
        let reqId = requestId
        sending = true
        sendError = nil
        followingEnd = true
        Task {
            do {
                try await store.sendMessage(taskId: task.id, text: text, requestId: reqId, images: attached)
                if message == text { message = "" }
                images = []
                requestId = UUID().uuidString
                scrollRequest += 1
            } catch {
                sendError = error.localizedDescription
            }
            sending = false
        }
    }

    private func displayMessages(_ task: WorkItem) -> [ChatMessage] {
        if let messages = task.messages, !messages.isEmpty { return messages }
        var fallback: [ChatMessage] = []
        if !task.prompt.isEmpty {
            fallback.append(ChatMessage(id: "prompt-\(task.id)", role: "user", text: task.prompt, at: task.createdAt))
        }
        if !task.result.isEmpty {
            fallback.append(ChatMessage(id: "result-\(task.id)", role: "assistant", text: task.result, at: task.updatedAt))
        }
        return fallback
    }

    private func activityLabel(_ task: WorkItem) -> String {
        if task.status == "waiting" { return "等待你的确认…" }
        guard let activity = task.assistantActivity else { return task.status == "queued" ? "排队中…" : "Friday 正在处理…" }
        switch activity.phase {
        case "thinking": return "思考中…"
        case "responding": return "回复中…"
        case "tools":
            switch activity.tool {
            case "web_search": return "正在联网搜索…"
            case "web_extract": return "正在读取网页…"
            default: return activity.tool.map { "正在调用 \($0)…" } ?? "正在执行工具…"
            }
        case "preparingTool": return "准备调用工具…"
        case "compacting": return "整理上下文…"
        case "retrying": return "重试中…"
        default: return "处理中…"
        }
    }
}

private struct MessageBubbleView: View {
    @ReadingPreferences private var reading: ReadingStyle
    @Bindable var store: FridayStore
    let message: ChatMessage
    let workspacePath: String
    @State private var showThinking = false
    @State private var showTools = false

    var body: some View {
        if message.role == "user" {
            VStack(alignment: .trailing, spacing: 8) {
                if let imgs = message.images, !imgs.isEmpty {
                    TaskImageRail(store: store, images: imgs, wraps: true)
                }
                if !message.text.isEmpty {
                    Text(verbatim: message.text)
                        .font(reading.bodyFont)
                        .textSelection(.enabled)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(FridayTheme.accent.opacity(0.11), in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                if let thinking = message.thinking, !thinking.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Button { showThinking.toggle() } label: {
                            HStack(spacing: 6) {
                                FridaySymbolImage(systemName: showThinking ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 10))
                                Text(friday: "思考过程")
                                    .font(.caption.weight(.medium))
                            }
                            .foregroundStyle(FridayTheme.secondaryText)
                        }
                        .buttonStyle(FridaySymbolButtonStyle())
                        if showThinking {
                            Text(verbatim: thinking)
                                .font(.caption)
                                .foregroundStyle(FridayTheme.secondaryText)
                                .textSelection(.enabled)
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }

                if let tools = message.tools, !tools.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Button { showTools.toggle() } label: {
                            HStack(spacing: 6) {
                                FridaySymbolImage(systemName: showTools ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 10))
                                Text(friday: "工具调用（\(tools.count)）")
                                    .font(.caption.weight(.medium))
                            }
                            .foregroundStyle(FridayTheme.secondaryText)
                        }
                        .buttonStyle(FridaySymbolButtonStyle())

                        if showTools {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(tools) { tool in
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 6) {
                                            Circle()
                                                .fill(tool.status == "failed" ? Color.orange : (tool.status == "completed" ? FridayTheme.accent : Color.secondary))
                                                .frame(width: 6, height: 6)
                                            Text(verbatim: tool.name)
                                                .font(.caption.monospaced().weight(.medium))
                                            Spacer()
                                            Text(verbatim: tool.status)
                                                .font(.caption2)
                                                .foregroundStyle(.tertiary)
                                        }
                                        if let output = tool.output, !output.isEmpty {
                                            Text(verbatim: String(output.prefix(600)))
                                                .font(.caption2.monospaced())
                                                .foregroundStyle(FridayTheme.secondaryText)
                                                .lineLimit(6)
                                                .textSelection(.enabled)
                                        }
                                    }
                                    .padding(8)
                                    .background(.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
                                }
                            }
                        }
                    }
                }

                if !message.text.isEmpty {
                    AgentMarkdown(
                        text: message.text,
                        canOpenLocalFiles: true,
                        workspacePath: workspacePath,
                        isStreaming: message.streaming == true
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct PiDelegationCard: View {
    @Bindable var store: FridayStore
    let task: WorkItem
    @State private var expanded = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button { expanded.toggle() } label: {
                    HStack(spacing: 7) {
                        FridaySymbolImage(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10))
                        FridaySymbolImage(systemName: "terminal")
                            .font(.system(size: 12))
                        Text(friday: "Pi 执行")
                            .font(.caption.weight(.semibold))
                        Text(verbatim: statusText)
                            .font(.caption2)
                            .foregroundStyle(task.status == "failed" ? .orange : FridayTheme.secondaryText)
                    }
                }
                .buttonStyle(FridaySymbolButtonStyle())

                Spacer()

                if task.active {
                    ProgressView().controlSize(.mini)
                    Button(friday: "停止") {
                        Task { await store.cancelTask(task.id) }
                    }
                    .buttonStyle(FridayButtonStyle(compact: true))
                }
            }

            if expanded {
                Text(verbatim: task.cwd)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if !task.events.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(task.events.suffix(12)) { event in
                            HStack(alignment: .top, spacing: 6) {
                                Circle()
                                    .fill(event.status == "failed" ? Color.orange : (event.status == "completed" ? FridayTheme.accent : Color.secondary))
                                    .frame(width: 5, height: 5)
                                    .padding(.top, 5)
                                Text(verbatim: event.text)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(FridayTheme.secondaryText)
                                    .lineLimit(3)
                            }
                        }
                    }
                }

                if !task.result.isEmpty {
                    AgentMarkdown(text: task.result, compact: true, workspacePath: task.cwd, isStreaming: task.active)
                }

                if let error = task.error, !error.isEmpty {
                    Text(verbatim: error)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                ForEach(task.pendingApprovals) { approval in
                    ApprovalCardView(store: store, taskId: task.id, approval: approval)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.08)))
    }

    private var statusText: String {
        switch task.status {
        case "queued": "排队中"
        case "running": "执行中"
        case "waiting": "等待确认"
        case "completed": "已完成"
        case "failed": "失败"
        case "cancelled": "已取消"
        case "interrupted": "已中断"
        default: task.status
        }
    }
}

private struct ApprovalCardView: View {
    @Bindable var store: FridayStore
    let taskId: String
    let approval: Approval
    @State private var answers: [String: String] = [:]
    @State private var busy = false

    private var isQuestion: Bool { !approval.questions.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                FridaySymbolImage(systemName: isQuestion ? "questionmark.circle" : "checkmark.shield")
                    .foregroundStyle(FridayTheme.accent)
                Text(verbatim: approval.title)
                    .font(.headline)
            }

            if !approval.detail.isEmpty {
                ScrollView {
                    Text(verbatim: approval.detail)
                        .font(.callout.monospaced())
                        .foregroundStyle(FridayTheme.secondaryText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220)
                .padding(10)
                .background(.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
            }

            if isQuestion {
                ForEach(approval.questions) { q in
                    VStack(alignment: .leading, spacing: 6) {
                        if !q.question.isEmpty && q.question != approval.detail {
                            Text(verbatim: q.question).font(.callout)
                        }
                        if !q.options.isEmpty {
                            HStack(spacing: 8) {
                                ForEach(q.options, id: \.label) { opt in
                                    let selected = answers[q.id] == opt.label
                                    Button(opt.label) { answers[q.id] = opt.label }
                                        .buttonStyle(FridayButtonStyle(prominent: selected, compact: true))
                                }
                            }
                        }
                        TextField(friday: "输入你的回复…", text: Binding(
                            get: { answers[q.id] ?? "" },
                            set: { answers[q.id] = $0 }
                        ))
                        .textFieldStyle(.roundedBorder)
                    }
                }
            }

            HStack(spacing: 10) {
                Spacer()
                Button(friday: "拒绝") {
                    submit(decision: "decline")
                }
                .buttonStyle(FridayButtonStyle(compact: true))
                .disabled(busy || !store.connected)

                Button {
                    submit(decision: "accept")
                } label: {
                    Text(fridayString: isQuestion ? "提交回答" : "批准")
                }
                .buttonStyle(FridayButtonStyle(prominent: true, compact: true))
                .disabled(busy || !store.connected || (isQuestion && approval.questions.allSatisfy { (answers[$0.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }))
            }
        }
        .padding(16)
        .fridayCard(highlighted: true)
    }

    private func submit(decision: String) {
        busy = true
        let payload = answers.mapValues { [$0] }
        Task {
            _ = await store.answerApproval(taskId: taskId, approvalId: approval.id, decision: decision, answers: payload)
            busy = false
        }
    }
}
